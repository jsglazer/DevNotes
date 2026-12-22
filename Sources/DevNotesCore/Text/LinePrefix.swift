import Foundation

/// Pure parsing of a single line's leading whitespace and list marker. No regex engine,
/// no state — deterministic character scanning so the outline transforms stay trivial.
enum LinePrefix {
    /// Splits a line into its leading whitespace (spaces/tabs) and the remainder.
    static func splitIndent(_ line: String) -> (indent: String, rest: String) {
        var indentEnd = line.startIndex
        while indentEnd < line.endIndex, line[indentEnd] == " " || line[indentEnd] == "\t" {
            indentEnd = line.index(after: indentEnd)
        }
        return (String(line[line.startIndex ..< indentEnd]), String(line[indentEnd...]))
    }

    /// Depth of a line's leading indentation, counted in whitespace characters (each tab or space
    /// counts as one). Used to decide which following lines are a bullet's nested descendants.
    static func indentDepth(_ line: String) -> Int {
        splitIndent(line).indent.count
    }

    /// Length (in Characters) of a bullet marker at the start of `rest` — a `-`, `*` or `+`
    /// followed by exactly one space (e.g. `"- "`). `nil` if `rest` is not a bullet item.
    static func bulletMarkerLength(_ rest: String) -> Int? {
        guard let first = rest.first, first == "-" || first == "*" || first == "+" else { return nil }
        let afterMarker = rest.index(after: rest.startIndex)
        guard afterMarker < rest.endIndex, rest[afterMarker] == " " else { return nil }
        return 2
    }

    /// Length (in Characters) of a task marker at the start of `rest`: a bullet followed by a
    /// one-character checkbox (`"- [ ] "`, `"- [x] "`). `nil` if `rest` is not a task item.
    static func taskMarkerLength(_ rest: String) -> Int? {
        guard let bulletLength = bulletMarkerLength(rest) else { return nil }
        let box = Array(rest.dropFirst(bulletLength).prefix(4))
        guard box.count == 4, box[0] == "[", box[2] == "]", box[3] == " " else { return nil }
        return bulletLength + box.count
    }

    /// A numbered-list marker: plain (`12. `) or legal (`1.2 `, `1.2.3. `).
    struct NumberMarker: Equatable {
        /// The dot-separated numbers; a plain marker has exactly one.
        var components: [Int]
        /// Whether a dot follows the last number. Always true for a plain marker.
        var hasTrailingDot: Bool

        var isLegal: Bool { components.count > 1 }
        /// The item's own number: the last component.
        var number: Int { components.last ?? 1 }
        /// The marker as written, including its trailing space.
        var text: String { components.map(String.init).joined(separator: ".") + (hasTrailingDot ? ". " : " ") }
        /// Length of `text`. It is all ASCII, so Characters and UTF-16 units agree.
        var markerLength: Int { text.count }

        /// The marker for the following item at the same level.
        var next: NumberMarker {
            NumberMarker(components: components.dropLast() + [number + 1], hasTrailingDot: hasTrailingDot)
        }
    }

    /// Parses a numbered marker (`"12. "`, `"1.2 "`) at the start of `rest`; `nil` if there is none.
    ///
    /// Legal components must be 1–999 with no leading zero, which keeps decimals (`0.5`), `x.0`
    /// versions and dotted dates (`12.21.2026`) at the start of a line from reading as list items.
    static func numberMarker(_ rest: String) -> NumberMarker? {
        guard let space = rest.firstIndex(of: " ") else { return nil }
        var parts = rest[..<space].split(separator: ".", omittingEmptySubsequences: false)
        let hasTrailingDot = parts.count > 1 && parts.last?.isEmpty == true
        if hasTrailingDot { parts.removeLast() }
        let isLegal = parts.count > 1
        guard isLegal || hasTrailingDot else { return nil }

        var components: [Int] = []
        for part in parts {
            // Nine digits is CommonMark's limit, and leaves room to count up without overflowing.
            guard !part.isEmpty, part.count <= (isLegal ? 3 : 9),
                  part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(part) else { return nil }
            // Leading zeros would not survive a rewrite, so `01.` is only accepted as text.
            guard String(value) == part, !isLegal || value > 0 else { return nil }
            components.append(value)
        }
        return NumberMarker(components: components, hasTrailingDot: hasTrailingDot)
    }

    /// Whether `line` carries a bullet marker after its indentation.
    static func isBulleted(_ line: String) -> Bool {
        bulletMarkerLength(splitIndent(line).rest) != nil
    }

    /// Whether `line` carries a numbered marker after its indentation.
    static func isNumbered(_ line: String) -> Bool {
        numberMarker(splitIndent(line).rest) != nil
    }
}
