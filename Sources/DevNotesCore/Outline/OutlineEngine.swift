import Foundation

/// Pure outline transforms: `(text, selection) -> (text, selection)`.
///
/// Every operation RETURNS the new selection rather than mutating a text view — that is what
/// makes cursor/selection behaviour headless-testable instead of manual-QA-only. This type
/// imports only `Foundation`: **zero AppKit / UIKit / SwiftUI / CloudKit**, and it performs no
/// file or network I/O.
///
/// Selection semantics (documented so tests are legible):
/// - A **range** selection over a block op (bullet, number, indent, outdent) returns a selection
///   that covers the same whole lines after the edit ("operate on these lines, keep them selected").
/// - A **caret** shifts by the change to its line's leading marker/indentation, clamped so it
///   never lands left of its line start.
public struct OutlineEngine: Sendable {
    /// One indentation level inserted by `indent`. Default is a tab.
    public let indentUnit: String
    /// How many leading spaces `outdent` will strip when a line is space-indented.
    public let indentWidth: Int

    public init(indentUnit: String = "\t", indentWidth: Int = 4) {
        self.indentUnit = indentUnit
        self.indentWidth = indentWidth
    }

    // MARK: - Bullet list

    /// Toggles a `- ` bullet on every line the selection touches. If all touched lines are
    /// already bulleted they are un-bulleted; otherwise a bullet is added to each (numbered
    /// lines are converted to bullets).
    public func toggleBullet(text: String, selection: TextSelection) -> TextEdit {
        let model = TextModel(text)
        let range = model.lineRange(for: selection)
        let allBulleted = range.allSatisfy { LinePrefix.isBulleted(model.lines[$0]) }
        return applyPrefixOp(text: text, selection: selection) { _, line in
            let (indent, rest) = LinePrefix.splitIndent(line)
            if allBulleted {
                guard let markerLen = LinePrefix.bulletMarkerLength(rest) else { return (line, 0) }
                let marker = String(rest.prefix(markerLen))
                let newLine = indent + String(rest.dropFirst(markerLen))
                return (newLine, -TextModel.utf16Length(marker))
            }
            if LinePrefix.bulletMarkerLength(rest) != nil { return (line, 0) }
            if let number = LinePrefix.numberMarker(rest) {
                let oldMarker = String(rest.prefix(number.markerLength))
                let newLine = indent + "- " + String(rest.dropFirst(number.markerLength))
                return (newLine, TextModel.utf16Length("- ") - TextModel.utf16Length(oldMarker))
            }
            return (indent + "- " + rest, TextModel.utf16Length("- "))
        }
    }

    // MARK: - Numbered list

    /// Toggles a numbered list on the touched lines. When numbering, lines are assigned
    /// sequential values `1.`, `2.`, `3.` … from the top of the selection (renumbering as it
    /// goes); when all touched lines are already numbered they are un-numbered.
    public func toggleNumber(text: String, selection: TextSelection) -> TextEdit {
        let model = TextModel(text)
        let range = model.lineRange(for: selection)
        let first = range.lowerBound
        let allNumbered = range.allSatisfy { LinePrefix.isNumbered(model.lines[$0]) }
        return applyPrefixOp(text: text, selection: selection) { index, line in
            let (indent, rest) = LinePrefix.splitIndent(line)
            if allNumbered {
                guard let number = LinePrefix.numberMarker(rest) else { return (line, 0) }
                let marker = String(rest.prefix(number.markerLength))
                let newLine = indent + String(rest.dropFirst(number.markerLength))
                return (newLine, -TextModel.utf16Length(marker))
            }
            // Strip any existing bullet/number marker, then apply the sequential number.
            var stripped = rest
            var oldMarker = ""
            if let bulletLen = LinePrefix.bulletMarkerLength(rest) {
                oldMarker = String(rest.prefix(bulletLen))
                stripped = String(rest.dropFirst(bulletLen))
            } else if let number = LinePrefix.numberMarker(rest) {
                oldMarker = String(rest.prefix(number.markerLength))
                stripped = String(rest.dropFirst(number.markerLength))
            }
            let newMarker = "\(index - first + 1). "
            let newLine = indent + newMarker + stripped
            return (newLine, TextModel.utf16Length(newMarker) - TextModel.utf16Length(oldMarker))
        }
    }

    // MARK: - Indent / outdent

    /// Inserts one indentation level at the start of each touched line. Empty lines are left
    /// untouched for range selections (so a block indent leaves no trailing-whitespace lines),
    /// but a caret on an empty line still indents so the user can indent-then-type.
    ///
    /// A **caret** indent also carries the line's nested descendants: the immediately following
    /// lines that are indented deeper than the caret's line move with it, so indenting a bullet
    /// shifts its whole sub-list rather than orphaning the children a level to the left.
    ///
    /// Ordered lists are re-sequenced around the shifted lines (see `ListRenumberer`): a newly
    /// nested item starts its own numbering, and the list it left closes the gap.
    public func indent(text: String, selection: TextSelection) -> TextEdit {
        guard selection.isCaret else {
            let edit = applyPrefixOp(text: text, selection: selection) { _, line in
                if line.isEmpty { return (line, 0) }
                return (indentUnit + line, TextModel.utf16Length(indentUnit))
            }
            return renumberShiftedLines(edit, original: text, selection: selection)
        }
        return indentSubtree(text: text, selection: selection)
    }

    /// Indents the caret's line plus its nested descendants (the run of following lines indented
    /// deeper than it, stopping at the first blank line or line at/above its indent depth). The
    /// caret shifts by the indent inserted on its own line.
    private func indentSubtree(text: String, selection: TextSelection) -> TextEdit {
        let model = TextModel(text)
        let caretLine = model.lineIndex(ofOffset: selection.location)
        let parentDepth = LinePrefix.indentDepth(model.lines[caretLine])
        var last = caretLine
        var index = caretLine + 1
        while index < model.lines.count {
            let line = model.lines[index]
            if line.isEmpty || LinePrefix.indentDepth(line) <= parentDepth { break }
            last = index
            index += 1
        }
        var newLines = model.lines
        for i in caretLine ... last {
            newLines[i] = indentUnit + newLines[i]
        }
        let newModel = TextModel(lines: newLines)
        let column = selection.location - model.lineStart(caretLine)
        let newLocation = newModel.lineStart(caretLine) + column + TextModel.utf16Length(indentUnit)
        let edit = TextEdit(text: newModel.text, selection: .caret(newLocation))
        return renumberShiftedLines(edit, original: text, selection: selection)
    }

    /// Re-sequences the ordered lists around lines that were just indented or outdented. `selection`
    /// is the one the command was given; the edit's own selection is carried across the rewrite.
    private func renumberShiftedLines(_ edit: TextEdit, original: String, selection: TextSelection) -> TextEdit {
        guard edit.text != original else { return edit }
        let before = TextModel(original)
        let shifted = TextModel(edit.text)
        let touched = before.lineRange(for: selection)
        let (lines, changes) = ListRenumberer.renumber(lines: shifted.lines, touching: touched, original: before.lines)
        guard !changes.isEmpty else { return edit }
        let model = TextModel(lines: lines)
        guard selection.isCaret else {
            return TextEdit(text: model.text, selection: model.selectionCovering(touched))
        }
        let line = touched.lowerBound
        let column = edit.selection.location - shifted.lineStart(line)
        return TextEdit(text: model.text, selection: .caret(model.lineStart(line) + mapColumn(column, across: changes[line])))
    }

    /// Carries a caret column across a marker rewrite. A caret inside the old marker stays put
    /// unless the marker shrank past it.
    private func mapColumn(_ column: Int, across change: ListRenumberer.Change?) -> Int {
        guard let change else { return column }
        if column >= change.bodyStart { return column + change.delta }
        return min(column, change.bodyStart + change.delta)
    }

    /// Removes one indentation level from the start of each touched line: a leading tab, or up
    /// to `indentWidth` leading spaces. Lines with no leading whitespace are unchanged.
    /// Ordered lists are re-sequenced around the shifted lines, as for `indent`.
    public func outdent(text: String, selection: TextSelection) -> TextEdit {
        let edit = applyPrefixOp(text: text, selection: selection) { _, line in
            guard let first = line.first else { return (line, 0) }
            if first == "\t" {
                return (String(line.dropFirst()), -TextModel.utf16Length("\t"))
            }
            if first == " " {
                var removed = 0
                var idx = line.startIndex
                while idx < line.endIndex, line[idx] == " ", removed < indentWidth {
                    removed += 1
                    idx = line.index(after: idx)
                }
                return (String(line[idx...]), -removed)
            }
            return (line, 0)
        }
        return renumberShiftedLines(edit, original: text, selection: selection)
    }

    // MARK: - Move line up / down

    /// Moves the block of touched lines up by one line. No-op (unchanged input) at the top.
    ///
    /// Any ordered list the move disturbs is re-sequenced afterwards (see `ListRenumberer`), so
    /// shuffling `2.` above `1.` leaves the markers reading `1. 2.` rather than out of order.
    public func moveLineUp(text: String, selection: TextSelection) -> TextEdit {
        let model = TextModel(text)
        let range = model.lineRange(for: selection)
        let first = range.lowerBound
        let last = range.upperBound
        guard first > 0 else { return TextEdit(text: text, selection: selection) }
        var lines = model.lines
        let block = Array(lines[first ... last])
        let above = lines[first - 1]
        lines.replaceSubrange((first - 1) ... last, with: block + [above])
        return completeMove(original: model, movedLines: lines, selection: selection, touched: (first - 1) ... last) { line in
            if line == first - 1 { return last }
            if (first ... last).contains(line) { return line - 1 }
            return line
        }
    }

    /// Moves the block of touched lines down by one line. No-op (unchanged input) at the bottom.
    ///
    /// Any ordered list the move disturbs is re-sequenced afterwards, as for `moveLineUp`.
    public func moveLineDown(text: String, selection: TextSelection) -> TextEdit {
        let model = TextModel(text)
        let range = model.lineRange(for: selection)
        let first = range.lowerBound
        let last = range.upperBound
        guard last < model.lines.count - 1 else { return TextEdit(text: text, selection: selection) }
        var lines = model.lines
        let block = Array(lines[first ... last])
        let below = lines[last + 1]
        lines.replaceSubrange(first ... (last + 1), with: [below] + block)
        return completeMove(original: model, movedLines: lines, selection: selection, touched: first ... (last + 1)) { line in
            if line == last + 1 { return first }
            if (first ... last).contains(line) { return line + 1 }
            return line
        }
    }

    /// Finishes a line move: renumbers the ordered lists that `touched` disturbed, then carries the
    /// selection across using `mapLine` (old line index -> new line index).
    ///
    /// The selection is remapped endpoint-by-endpoint rather than by a single offset shift, because
    /// renumbering can change a line's length (`9. ` -> `10. `) on either side of the caret.
    private func completeMove(
        original: TextModel,
        movedLines: [String],
        selection: TextSelection,
        touched: ClosedRange<Int>,
        mapLine: (Int) -> Int
    ) -> TextEdit {
        let (lines, changes) = ListRenumberer.renumber(lines: movedLines, touching: touched)
        let newModel = TextModel(lines: lines)

        /// `anchor` is the offset used to decide which line `offset` belongs to — they differ only
        /// for a selection end sitting on a newline, which belongs to the line it terminates.
        func mapOffset(_ offset: Int, anchor: Int) -> Int {
            let oldLine = original.lineIndex(ofOffset: anchor)
            let oldLength = TextModel.utf16Length(original.lines[oldLine])
            let column = offset - original.lineStart(oldLine)
            let newLine = mapLine(oldLine)
            var newColumn = column
            if let change = changes[newLine], column >= change.bodyStart {
                newColumn += change.delta
            }
            // `+ 1` keeps a selection that swallowed the trailing newline still swallowing it.
            let maxColumn = TextModel.utf16Length(lines[newLine]) + (column > oldLength ? 1 : 0)
            newColumn = max(0, min(newColumn, maxColumn))
            let mapped = newModel.lineStart(newLine) + newColumn
            return min(mapped, TextModel.utf16Length(newModel.text))
        }

        if selection.isCaret {
            let caret = mapOffset(selection.location, anchor: selection.location)
            return TextEdit(text: newModel.text, selection: .caret(caret))
        }
        let start = mapOffset(selection.location, anchor: selection.location)
        let end = mapOffset(selection.end, anchor: max(selection.location, selection.end - 1))
        return TextEdit(
            text: newModel.text,
            selection: TextSelection(location: start, length: max(0, end - start))
        )
    }

    // MARK: - Heading level

    /// Sets the Markdown heading level (`1...6`) on each touched line, replacing any existing
    /// heading marker. `level == 0` clears the heading, returning the line to a paragraph.
    public func setHeading(level: Int, text: String, selection: TextSelection) -> TextEdit {
        let clamped = max(0, min(6, level))
        return applyPrefixOp(text: text, selection: selection) { _, line in
            let (indent, rest) = LinePrefix.splitIndent(line)
            var body = Substring(rest)
            var oldMarkerLength = 0
            while body.first == "#" {
                body = body.dropFirst()
                oldMarkerLength += 1
            }
            if oldMarkerLength > 0, body.first == " " {
                body = body.dropFirst()
                oldMarkerLength += 1
            }
            let newMarker = clamped == 0 ? "" : String(repeating: "#", count: clamped) + " "
            let newLine = indent + newMarker + String(body)
            return (newLine, TextModel.utf16Length(newMarker) - oldMarkerLength)
        }
    }

    // MARK: - List continuation on Enter

    /// Inserts a newline, continuing a list marker when the caret's line is a list item. A task
    /// (`- [ ] ` or `- [x] `) continues as a new unticked task, and an ordered item takes the next
    /// number, moving any items after it along.
    /// On an **empty** list item (marker with no text) a caret Enter exits the list, clearing
    /// the marker instead of adding another. Any selected range is replaced by the newline.
    public func insertNewline(text: String, selection: TextSelection) -> TextEdit {
        let ns = text as NSString
        let model = TextModel(text)
        let lineIndex = model.lineIndex(ofOffset: selection.location)
        let line = model.lines[lineIndex]
        let (indent, rest) = LinePrefix.splitIndent(line)

        var newMarker = ""
        var markerLength = 0
        var isOrdered = false
        if let taskLength = LinePrefix.taskMarkerLength(rest) {
            markerLength = taskLength
            newMarker = indent + "- [ ] "
        } else if let bulletLength = LinePrefix.bulletMarkerLength(rest) {
            markerLength = bulletLength
            newMarker = indent + "- "
        } else if let number = LinePrefix.numberMarker(rest) {
            markerLength = number.markerLength
            isOrdered = true
            let isLazy = ListRenumberer.isLazyItem(lines: model.lines, line: lineIndex)
            newMarker = indent + (isLazy ? number : number.next).text
        }
        let emptyListItem = markerLength > 0 && rest.count == markerLength

        // Empty list item + caret Enter => exit the list by clearing the current line.
        if emptyListItem, selection.isCaret {
            let lineStart = model.lineStart(lineIndex)
            let lineEnd = lineStart + TextModel.utf16Length(line)
            let newText = ns.substring(to: lineStart) + ns.substring(from: lineEnd)
            return TextEdit(text: newText, selection: .caret(lineStart))
        }

        // A caret in front of the item's text pushes the item down without adding another marker.
        let bodyStart = TextModel.utf16Length(indent) + markerLength
        if markerLength > 0, selection.location - model.lineStart(lineIndex) < bodyStart {
            newMarker = ""
            isOrdered = false
        }

        let insertion = "\n" + newMarker
        let newText = ns.substring(to: selection.location) + insertion + ns.substring(from: selection.end)
        let caret = selection.location + TextModel.utf16Length(insertion)
        let edit = TextEdit(text: newText, selection: .caret(caret))
        return isOrdered ? renumberAfterInsertion(edit, newLine: lineIndex + 1) : edit
    }

    /// Re-sequences an ordered list after Return added an item at `newLine`. Adding to the end of a
    /// list disturbs nothing, so it leaves the existing markers alone.
    private func renumberAfterInsertion(_ edit: TextEdit, newLine: Int) -> TextEdit {
        let model = TextModel(edit.text)
        guard newLine + 1 < model.lines.count, ListRenumberer.isListItem(model.lines[newLine + 1]) else { return edit }
        let (lines, changes) = ListRenumberer.renumber(lines: model.lines, touching: newLine ... newLine)
        let newModel = TextModel(lines: lines)
        let column = edit.selection.location - model.lineStart(newLine)
        let caret = newModel.lineStart(newLine) + mapColumn(column, across: changes[newLine])
        return TextEdit(text: newModel.text, selection: .caret(caret))
    }

    // MARK: - Shared prefix-edit driver

    /// Applies a per-line prefix `transform` to every touched line. `transform` returns the new
    /// line and the signed UTF-16 delta applied to that line's leading prefix (used to shift a
    /// caret). Range selections come back covering the same whole lines.
    private func applyPrefixOp(
        text: String,
        selection: TextSelection,
        transform: (_ lineIndex: Int, _ line: String) -> (line: String, prefixDelta: Int)
    ) -> TextEdit {
        let model = TextModel(text)
        let range = model.lineRange(for: selection)
        var newLines = model.lines
        var caretLineDelta = 0
        for i in range {
            let result = transform(i, model.lines[i])
            newLines[i] = result.line
            if i == range.lowerBound { caretLineDelta = result.prefixDelta }
        }
        let newModel = TextModel(lines: newLines)
        if selection.isCaret {
            let line = range.lowerBound
            let column = selection.location - model.lineStart(line)
            let newLocation = model.lineStart(line) + max(0, column + caretLineDelta)
            return TextEdit(text: newModel.text, selection: .caret(newLocation))
        }
        return TextEdit(text: newModel.text, selection: newModel.selectionCovering(range))
    }
}
