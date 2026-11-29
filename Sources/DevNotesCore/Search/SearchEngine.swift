import Foundation

/// Search options surfaced above the file list: regex, whole-word, case-sensitivity.
public struct SearchOptions: Equatable, Sendable {
    public var isRegex: Bool
    public var wholeWord: Bool
    public var caseSensitive: Bool

    public init(isRegex: Bool = false, wholeWord: Bool = false, caseSensitive: Bool = false) {
        self.isRegex = isRegex
        self.wholeWord = wholeWord
        self.caseSensitive = caseSensitive
    }
}

/// Pure search: `(query, options) -> filter/matches/ranges` over the note index. Implements
/// regex + whole-word + case-sensitivity as pure logic. Zero AppKit / UIKit / SwiftUI /
/// CloudKit; no I/O. Ranges are returned as `TextSelection` (UTF-16) for highlighting.
public enum SearchEngine {
    /// Compiles `query`/`options` into an `NSRegularExpression`, or `nil` if the query is empty
    /// or (in regex mode) syntactically invalid.
    public static func makeRegex(query: String, options: SearchOptions) -> NSRegularExpression? {
        guard query.isEmpty == false else { return nil }
        var pattern = options.isRegex ? query : NSRegularExpression.escapedPattern(for: query)
        if options.wholeWord {
            pattern = "\\b(?:\(pattern))\\b"
        }
        var regexOptions: NSRegularExpression.Options = []
        if options.caseSensitive == false {
            regexOptions.insert(.caseInsensitive)
        }
        return try? NSRegularExpression(pattern: pattern, options: regexOptions)
    }

    /// Whether `text` matches. An empty query matches everything; an invalid regex matches
    /// nothing (so a half-typed pattern simply yields no results rather than throwing).
    public static func matches(_ text: String, query: String, options: SearchOptions) -> Bool {
        guard query.isEmpty == false else { return true }
        guard let regex = makeRegex(query: query, options: options) else { return false }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    /// UTF-16 ranges of every match in `text`, for highlighting. Empty for empty/invalid query.
    public static func matchRanges(_ text: String, query: String, options: SearchOptions) -> [TextSelection] {
        guard query.isEmpty == false, let regex = makeRegex(query: query, options: options) else { return [] }
        let full = NSRange(location: 0, length: (text as NSString).length)
        var ranges: [TextSelection] = []
        regex.enumerateMatches(in: text, options: [], range: full) { match, _, _ in
            guard let match, match.range.location != NSNotFound else { return }
            ranges.append(TextSelection(location: match.range.location, length: match.range.length))
        }
        return ranges
    }

    /// Replaces the single match at `index` (0-based over the ordered matches `matchRanges`
    /// produces) in `text`. In regex mode `replacement` is an ICU template (`$1`, `$2` reference
    /// capture groups); in literal mode it is inserted verbatim. Returns the rewritten text and the
    /// UTF-16 range the inserted replacement now occupies, or `nil` for an out-of-range index or an
    /// empty/invalid query.
    public static func replaceMatch(
        at index: Int,
        in text: String,
        query: String,
        options: SearchOptions,
        replacement: String
    ) -> (text: String, replacedRange: TextSelection)? {
        guard let regex = makeRegex(query: query, options: options) else { return nil }
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        var matches: [NSTextCheckingResult] = []
        regex.enumerateMatches(in: text, options: [], range: full) { match, _, _ in
            if let match, match.range.location != NSNotFound { matches.append(match) }
        }
        guard index >= 0, index < matches.count else { return nil }
        let match = matches[index]
        let template = options.isRegex ? replacement : NSRegularExpression.escapedTemplate(for: replacement)
        let expanded = regex.replacementString(for: match, in: text, offset: 0, template: template)
        let newText = ns.replacingCharacters(in: match.range, with: expanded)
        let replacedRange = TextSelection(location: match.range.location, length: (expanded as NSString).length)
        return (newText, replacedRange)
    }

    /// Replaces every match of `query` in `text`. In regex mode `replacement` is an ICU template
    /// (`$1`, `$2` reference capture groups); in literal mode it is inserted verbatim. Returns the
    /// text unchanged for an empty/invalid query.
    public static func replaceAll(
        in text: String,
        query: String,
        options: SearchOptions,
        replacement: String
    ) -> String {
        guard let regex = makeRegex(query: query, options: options) else { return text }
        let full = NSRange(location: 0, length: (text as NSString).length)
        let template = options.isRegex ? replacement : NSRegularExpression.escapedTemplate(for: replacement)
        return regex.stringByReplacingMatches(in: text, options: [], range: full, withTemplate: template)
    }

    /// Filters note summaries to those whose title or body matches. Order is preserved, so a
    /// pre-sorted (modified-date) list stays sorted. The query is compiled once for the whole list
    /// (it used to be compiled twice per note, on every sidebar redraw).
    public static func filter(_ summaries: [NoteSummary], query: String, options: SearchOptions) -> [NoteSummary] {
        guard query.isEmpty == false else { return summaries }
        guard let compiled = CompiledQuery(query: query, options: options) else { return [] }
        return summaries.filter { compiled.matches($0.title) || compiled.matches($0.body) }
    }

    /// `occurrences` with an already-compiled query, so a list of results compiles it once.
    public static func occurrences(
        in body: String,
        compiled: CompiledQuery,
        snippetRadius: Int = 40
    ) -> [SearchOccurrence] {
        occurrences(in: body, ranges: compiled.ranges(in: body), snippetRadius: snippetRadius)
    }

    /// Every match of `query` in `body`, in document order, with the 1-based line it falls on and a
    /// snippet of the surrounding text — for listing individual occurrences under a file name in
    /// cross-file search results (as opposed to `filter`, which only says whether a note matches).
    public static func occurrences(
        in body: String,
        query: String,
        options: SearchOptions,
        snippetRadius: Int = 40
    ) -> [SearchOccurrence] {
        occurrences(in: body, ranges: matchRanges(body, query: query, options: options), snippetRadius: snippetRadius)
    }

    private static func occurrences(in body: String, ranges: [TextSelection], snippetRadius: Int) -> [SearchOccurrence] {
        guard ranges.isEmpty == false else { return [] }
        let model = TextModel(body)
        let ns = body as NSString
        return ranges.map { range in
            let lineIndex = model.lineIndex(ofOffset: range.location)
            let lineStart = model.lineStart(lineIndex)
            let rest = NSRange(location: lineStart, length: ns.length - lineStart)
            let newline = ns.range(of: "\n", options: [], range: rest)
            let lineEnd = newline.location == NSNotFound ? ns.length : newline.location
            let lineText = ns.substring(with: NSRange(location: lineStart, length: lineEnd - lineStart))
            let snippet = makeSnippet(
                line: lineText,
                matchOffsetInLine: range.location - lineStart,
                matchLength: range.length,
                radius: snippetRadius
            )
            return SearchOccurrence(lineNumber: lineIndex + 1, snippet: snippet, selection: range)
        }
    }

    /// A window of `line` centered on the match, trimmed with an ellipsis on either truncated edge —
    /// full short lines pass through untouched.
    private static func makeSnippet(line: String, matchOffsetInLine: Int, matchLength: Int, radius: Int) -> String {
        let ns = line as NSString
        let start = max(0, matchOffsetInLine - radius)
        let end = min(ns.length, matchOffsetInLine + matchLength + radius)
        var snippet = ns.substring(with: NSRange(location: start, length: end - start))
            .trimmingCharacters(in: .whitespaces)
        if start > 0 { snippet = "…" + snippet }
        if end < ns.length { snippet += "…" }
        return snippet
    }
}

/// A query compiled once into its regular expression, for running the same search over many
/// notes. `nil` from the initializer means the query is empty or an invalid regex.
public struct CompiledQuery: @unchecked Sendable {
    // NSRegularExpression is immutable and documented thread-safe, hence `@unchecked Sendable`.
    private let regex: NSRegularExpression
    public let query: String
    public let options: SearchOptions

    public init?(query: String, options: SearchOptions) {
        guard let regex = SearchEngine.makeRegex(query: query, options: options) else { return nil }
        self.regex = regex
        self.query = query
        self.options = options
    }

    public func matches(_ text: String) -> Bool {
        regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    public func ranges(in text: String) -> [TextSelection] {
        var ranges: [TextSelection] = []
        let full = NSRange(location: 0, length: (text as NSString).length)
        regex.enumerateMatches(in: text, options: [], range: full) { match, _, _ in
            guard let match, match.range.location != NSNotFound else { return }
            ranges.append(TextSelection(location: match.range.location, length: match.range.length))
        }
        return ranges
    }
}

/// A single match of the search query within a note's body, for the per-occurrence search results
/// list (each note's matches are listed under its bolded title).
public struct SearchOccurrence: Identifiable, Equatable, Sendable {
    public let lineNumber: Int
    public let snippet: String
    public let selection: TextSelection
    public var id: Int { selection.location }
}
