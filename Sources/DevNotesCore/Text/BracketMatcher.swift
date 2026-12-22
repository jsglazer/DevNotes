import Foundation

/// Pairs `( )`, `[ ]` and `{ }` within a single line (paragraph) of a note. All offsets are UTF-16,
/// into the whole text. Confining pairs to one line means a forgotten bracket can't affect the rest
/// of the note, and an edit only ever changes the brackets of its own line.
public enum BracketMatcher {
    /// The offsets of a matched opening and closing bracket.
    public struct Pair: Equatable, Sendable {
        public let open: Int
        public let close: Int

        public init(open: Int, close: Int) {
            self.open = open
            self.close = close
        }
    }

    /// What one line's brackets amount to.
    public struct Scan: Equatable, Sendable {
        public var pairs: [Pair] = []
        /// Opening brackets with no partner, in ascending order.
        public var unclosed: [Int] = []
    }

    /// Closing bracket for each opening one.
    private static let closers: [unichar: unichar] = [0x28: 0x29, 0x5B: 0x5D, 0x7B: 0x7D]
    private static let closing = Set(closers.values)

    /// Scans `line`, which must lie within a single line of `text`. A closer pairs with the nearest
    /// opener of its own kind, leaving any openers in between unclosed (`(a [b)` leaves the `[`).
    /// A closer with no opener (`1)`, `:)`) is ordinary text.
    public static func scan(_ text: NSString, line: NSRange) -> Scan {
        var result = Scan()
        var stack: [(offset: Int, closer: unichar)] = []
        for offset in line.location ..< NSMaxRange(line) {
            let character = text.character(at: offset)
            if let closer = closers[character] {
                stack.append((offset, closer))
            } else if closing.contains(character),
                      let index = stack.lastIndex(where: { $0.closer == character }) {
                result.pairs.append(Pair(open: stack[index].offset, close: offset))
                result.unclosed += stack[(index + 1)...].map(\.offset)
                stack.removeSubrange(index...)
            }
        }
        result.unclosed += stack.map(\.offset)
        result.unclosed.sort()
        return result
    }

    /// Every unclosed opening bracket in `range`, which must cover whole lines.
    public static func unclosed(in text: NSString, range: NSRange) -> [Int] {
        var offsets: [Int] = []
        var location = range.location
        while location < NSMaxRange(range) {
            let line = text.lineRange(for: NSRange(location: location, length: 0))
            offsets += scan(text, line: line).unclosed
            location = NSMaxRange(line)
        }
        return offsets
    }

    /// The matched pair with a bracket touching the caret, or nil. When brackets on both sides of
    /// the caret are matched, the one before it wins. A selection (non-zero length) has no pair.
    public static func pair(touching selection: NSRange, in text: NSString) -> Pair? {
        guard selection.length == 0, selection.location >= 0, selection.location <= text.length else { return nil }
        let caret = selection.location
        let pairs = scan(text, line: Markdown.lineRange(at: caret, in: text)).pairs
        return pairs.first { $0.open == caret - 1 || $0.close == caret - 1 }
            ?? pairs.first { $0.open == caret || $0.close == caret }
    }
}
