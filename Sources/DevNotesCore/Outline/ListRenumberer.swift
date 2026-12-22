import Foundation

/// Re-sequences ordered-list markers after lines have been re-ordered, re-indented or inserted.
///
/// Pure line-array in, line-array out — no view state, no I/O — so the renumbering rules are
/// headless-testable the same way the rest of `OutlineEngine` is.
///
/// Rules, chosen so an edit never rewrites more of the buffer than it has to:
/// - Only **runs** (maximal blocks of consecutive list lines, broken by any non-list line) that
///   intersect the touched lines are rewritten.
/// - Within a run, each level carries its own sublist, and a sublist restarts whenever the text
///   steps back out to a shallower level — so nested lists number independently. A level is the
///   indent depth plus the number of components in the marker, so `1.` / `1.1` / `1.1.1` nest even
///   when they are not indented.
/// - A sublist keeps its **lowest** existing number as its start value, then counts up from there.
///   A line that arrives by indenting or outdenting takes the numbering of the list it lands in; if
///   it starts a new nested list, that list starts at 1.
/// - A sublist whose numbers are all identical (the lazy `1. 1. 1.` Markdown style) stays that way.
/// - Legal lists (`1.1`, `1.2`) take their prefix from the item they are nested under. A nested list
///   created inside a run that already uses legal numbers is legal too; otherwise it is plain.
enum ListRenumberer {
    /// A marker rewrite on one line, enough to carry a caret across the edit.
    struct Change {
        /// UTF-16 offset, within the line, of the first body character before the rewrite
        /// (indentation + old marker). A caret at or past this column moves with `delta`.
        let bodyStart: Int
        /// Signed UTF-16 change in the marker's length.
        let delta: Int
    }

    /// Renumbers every ordered-list run that intersects `touched`.
    ///
    /// `original` is the buffer before a re-indent (same line count): lines that differ from it are
    /// the ones that changed level. Pass `nil` when no line changed level (a move or an insertion).
    /// Returns the rewritten lines plus the per-line marker changes (only for lines that changed).
    static func renumber(
        lines: [String],
        touching touched: ClosedRange<Int>,
        original: [String]? = nil
    ) -> (lines: [String], changes: [Int: Change]) {
        guard !lines.isEmpty else { return (lines, [:]) }
        let lower = max(0, touched.lowerBound)
        let upper = min(lines.count - 1, touched.upperBound)
        guard lower <= upper else { return (lines, [:]) }

        // Widen to whole runs so a move into the middle of a list renumbers the entire list.
        var start = lower
        while start > 0, isListItem(lines[start - 1]) { start -= 1 }
        var end = upper
        while end < lines.count - 1, isListItem(lines[end + 1]) { end += 1 }

        var result = lines
        var changes: [Int: Change] = [:]
        var index = start
        while index <= end {
            guard isListItem(lines[index]) else {
                index += 1
                continue
            }
            var last = index
            while last + 1 <= end, isListItem(lines[last + 1]) { last += 1 }
            for (line, marker) in newMarkers(for: index ... last, lines: lines, original: original ?? lines) {
                rewrite(line: line, to: marker, lines: &result, changes: &changes)
            }
            index = last + 1
        }
        return (result, changes)
    }

    /// Whether the numbered item on `line` belongs to a lazy list (two or more identical numbers),
    /// whose next item repeats the number instead of counting up.
    static func isLazyItem(lines: [String], line: Int) -> Bool {
        var start = line
        while start > 0, isListItem(lines[start - 1]) { start -= 1 }
        var end = line
        while end < lines.count - 1, isListItem(lines[end + 1]) { end += 1 }
        let layout = Layout(run: start ... end, lines: lines)
        return layout.sublist(ofLine: line)?.isLazy ?? false
    }

    /// Whether a line is a bullet or numbered list item.
    static func isListItem(_ line: String) -> Bool {
        let rest = LinePrefix.splitIndent(line).rest
        return LinePrefix.bulletMarkerLength(rest) != nil || LinePrefix.numberMarker(rest) != nil
    }

    /// The marker every numbered line of `run` should carry, given how the run looked before.
    private static func newMarkers(
        for run: ClosedRange<Int>,
        lines: [String],
        original: [String]
    ) -> [Int: LinePrefix.NumberMarker] {
        let before = Layout(run: run, lines: original)
        let shifted = Set(run.filter { lines[$0] != original[$0] })
        let after = shifted.isEmpty ? before : Layout(run: run, lines: lines, shifted: shifted, before: before)

        var result: [Int: LinePrefix.NumberMarker] = [:]
        // Sublists are created in line order, so a parent is always numbered before its children.
        for sublist in after.sublists {
            guard let first = sublist.items.first else { continue }
            // The first item that stayed put defines the list's style and start. Only when every
            // item arrived from another level does the list count as new.
            let settled = sublist.items.first { !shifted.contains($0.line) }
            let reference = settled ?? first
            guard let source = before.sublist(ofLine: reference.line) else { continue }
            let parent = sublist.parentLine.flatMap { result[$0]?.components }
            let keepsStart = settled != nil || source.items.first?.line == reference.line

            let isLegal = settled == nil ? parent != nil && before.usesLegal : reference.marker.isLegal
            var prefix: [Int] = []
            if isLegal {
                let own = Array(reference.marker.components.dropLast())
                // A settled `1.1.1` directly under `1.` skips a level on purpose; leave its prefix.
                prefix = parent.flatMap { settled == nil || $0.count == own.count ? $0 : nil } ?? own
            }
            let start = !keepsStart || (isLegal && parent == prefix) ? 1 : source.start
            for (offset, item) in sublist.items.enumerated() {
                let number = source.isLazy ? start : start + offset
                result[item.line] = LinePrefix.NumberMarker(
                    components: prefix + [number],
                    hasTrailingDot: isLegal && reference.marker.isLegal ? reference.marker.hasTrailingDot : !isLegal
                )
            }
        }
        return result
    }

    /// Replaces the numbered marker on `line`, recording the caret-carrying change.
    private static func rewrite(
        line: Int,
        to newMarker: LinePrefix.NumberMarker,
        lines: inout [String],
        changes: inout [Int: Change]
    ) {
        let (indent, rest) = LinePrefix.splitIndent(lines[line])
        guard let marker = LinePrefix.numberMarker(rest), marker != newMarker else { return }
        lines[line] = indent + newMarker.text + String(rest.dropFirst(marker.markerLength))
        changes[line] = Change(
            bodyStart: TextModel.utf16Length(indent) + marker.markerLength,
            delta: newMarker.markerLength - marker.markerLength
        )
    }
}

/// One run of list lines split into sublists.
private struct Layout {
    struct Item {
        let line: Int
        let marker: LinePrefix.NumberMarker
    }

    struct Sublist {
        /// The numbered line this list is nested under, if any.
        let parentLine: Int?
        var items: [Item] = []

        /// The lowest number in the list, which is where it starts counting. The minimum, not the
        /// first line's value, is what makes a reorder come back as `1. 2. 3.`.
        var start: Int { items.map(\.marker.number).min() ?? 1 }

        var isLazy: Bool {
            guard let first = items.first, items.count > 1, !first.marker.isLegal else { return false }
            return items.allSatisfy { $0.marker.number == first.marker.number }
        }
    }

    /// A sublist that later lines can still join.
    private struct Open {
        let id: Int
        let depth: Int
        /// Marker components at this level; `nil` until a line that kept its level settles it.
        var level: Int?
        /// Marker components of the line that opened the list, as written.
        let openingLevel: Int
        var lastLine: Int
        /// The legal prefix, for a list with no parent to take one from (`1.5` then `2.5` are
        /// separate lists, not neighbours).
        let ownPrefix: [Int]?
    }

    private(set) var sublists: [Sublist] = []
    private(set) var usesLegal = false
    private var sublistOfLine: [Int: Int] = [:]
    private var open: [Open] = []

    /// `shifted` are the lines whose indent changed; their markers still show the old level, so they
    /// are placed by indent depth, using `before` to keep unindented legal children under their parent.
    init(run: ClosedRange<Int>, lines: [String], shifted: Set<Int> = [], before: Layout? = nil) {
        for line in run {
            let (indent, rest) = LinePrefix.splitIndent(lines[line])
            let depth = indent.count
            guard let marker = LinePrefix.numberMarker(rest) else {
                // A bullet interrupts any ordered list open at its own depth or deeper.
                open.removeAll { $0.depth >= depth }
                continue
            }
            usesLegal = usesLegal || marker.isLegal
            let item = Item(line: line, marker: marker)
            if shifted.contains(line) {
                // Only a parent that shifted too can still be this line's parent at the same depth.
                let oldParent = before?.sublist(ofLine: line)?.parentLine
                placeShifted(item, depth: depth, oldParent: oldParent.flatMap { shifted.contains($0) ? $0 : nil })
            } else {
                placeSettled(item, depth: depth)
            }
        }
    }

    func sublist(ofLine line: Int) -> Sublist? {
        sublistOfLine[line].map { sublists[$0] }
    }

    private mutating func placeSettled(_ item: Item, depth: Int) {
        let level = item.marker.components.count
        while let top = open.last, top.depth > depth || (top.depth == depth && (top.level ?? 0) > level) {
            open.removeLast()
        }
        if let top = open.last, top.depth == depth, top.level == nil || top.level == level {
            let prefix = Array(item.marker.components.dropLast())
            if top.level == nil || top.ownPrefix == nil || top.ownPrefix == prefix {
                open[open.count - 1].level = level
                return append(item)
            }
            open.removeLast()
        }
        start(item, depth: depth, level: level)
    }

    private mutating func placeShifted(_ item: Item, depth: Int, oldParent: Int?) {
        while let top = open.last, top.depth > depth { open.removeLast() }
        let level = item.marker.components.count
        if let oldParent, let sibling = open.lastIndex(where: { $0.depth == depth && sublists[$0.id].parentLine == oldParent }) {
            open.removeSubrange((sibling + 1)...)
            return append(item)
        }
        if let oldParent, let parent = open.lastIndex(where: { $0.depth == depth && $0.lastLine == oldParent }) {
            // An unindented legal child that shifted together with its parent stays its child.
            open.removeSubrange((parent + 1)...)
            return start(item, depth: depth, level: level)
        }
        if let match = open.lastIndex(where: { $0.depth == depth && ($0.level ?? $0.openingLevel) == level }) {
            open.removeSubrange((match + 1)...)
            return append(item)
        }
        if open.last?.depth == depth { return append(item) }
        start(item, depth: depth, level: nil)
    }

    /// Adds `item` to the innermost open list.
    private mutating func append(_ item: Item) {
        let index = open.count - 1
        open[index].lastLine = item.line
        sublists[open[index].id].items.append(item)
        sublistOfLine[item.line] = open[index].id
    }

    /// Opens a new list for `item`, nested under the innermost open one.
    private mutating func start(_ item: Item, depth: Int, level: Int?) {
        let parentLine = open.last?.lastLine
        let ownPrefix = parentLine == nil && item.marker.isLegal ? Array(item.marker.components.dropLast()) : nil
        open.append(Open(
            id: sublists.count,
            depth: depth,
            level: level,
            openingLevel: item.marker.components.count,
            lastLine: item.line,
            ownPrefix: ownPrefix
        ))
        sublists.append(Sublist(parentLine: parentLine))
        append(item)
    }
}
