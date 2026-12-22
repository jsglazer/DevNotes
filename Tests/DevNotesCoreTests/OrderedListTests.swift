import Testing
@testable import DevNotesCore

/// Ordered-list numbering across indent, outdent, Return and moves, for plain (`1.`) and legal
/// (`1.1`) markers, plus task-item continuation.
@Suite("Ordered lists and tasks")
struct OrderedListTests {
    let engine = OutlineEngine()

    /// Caret at the end of zero-based `line`.
    private func end(of line: Int, in text: String) -> TextSelection {
        let lines = text.components(separatedBy: "\n")
        return .caret(lines[0 ... line].reduce(0) { $0 + $1.utf16.count + 1 } - 1)
    }

    private func indent(_ text: String, line: Int) -> String {
        engine.indent(text: text, selection: end(of: line, in: text)).text
    }

    private func outdent(_ text: String, line: Int) -> String {
        engine.outdent(text: text, selection: end(of: line, in: text)).text
    }

    private func enter(_ text: String, line: Int) -> String {
        engine.insertNewline(text: text, selection: end(of: line, in: text)).text
    }

    // MARK: Tasks

    @Test("Return on a task starts a new unticked task", arguments: ["- [ ] a", "- [x] a", "* [ ] a", "\t- [ ] a"])
    func taskContinues(_ line: String) {
        let result = engine.insertNewline(text: line, selection: .caret(line.count))
        let indent = line.hasPrefix("\t") ? "\t" : ""
        #expect(result.text == line + "\n" + indent + "- [ ] ")
        #expect(result.selection == .caret(result.text.count))
    }

    @Test("Return on an empty task exits the list")
    func emptyTaskExits() {
        #expect(enter("- [ ] a\n- [ ] ", line: 1) == "- [ ] a\n")
    }

    @Test("Return in front of an item's text pushes it down without a second marker")
    func returnBeforeMarker() {
        #expect(engine.insertNewline(text: "- [ ] a", selection: .caret(0)).text == "\n- [ ] a")
        #expect(engine.insertNewline(text: "1. a", selection: .caret(0)).text == "\n1. a")
    }

    // MARK: Plain indent / outdent

    @Test("Indenting numbered items restarts the nested list and closes the gap (Update029)")
    func indentRange() {
        let text = "1. a\n2. b\n3. c\n4. d\n5. e\n6. f"
        let result = engine.indent(text: text, selection: TextSelection(location: 10, length: 9))
        #expect(result.text == "1. a\n2. b\n\t1. c\n\t2. d\n3. e\n4. f")
        #expect(result.selection == TextSelection(location: 10, length: 11))
    }

    @Test("Typing the Update029 example with Tab and Shift-Tab numbers correctly")
    func typedSequence() {
        var edit = TextEdit(text: "1. a\n2. b\n3. ", selection: .caret(13))
        func type(_ string: String) {
            edit = TextEdit(text: edit.text + string, selection: .caret(edit.text.count + string.count))
        }
        edit = engine.indent(text: edit.text, selection: edit.selection)
        #expect(edit == TextEdit(text: "1. a\n2. b\n\t1. ", selection: .caret(14)))
        type("c")
        edit = engine.insertNewline(text: edit.text, selection: edit.selection)
        type("d")
        edit = engine.insertNewline(text: edit.text, selection: edit.selection)
        edit = engine.outdent(text: edit.text, selection: edit.selection)
        type("e")
        #expect(edit.text == "1. a\n2. b\n\t1. c\n\t2. d\n3. e")
    }

    @Test("Indenting joins an existing nested list")
    func indentJoins() {
        #expect(indent("1. a\n\t1. b\n2. c\n3. d", line: 2) == "1. a\n\t1. b\n\t2. c\n2. d")
    }

    @Test("Outdenting renumbers the outer list and restarts what follows")
    func outdentSplits() {
        #expect(outdent("1. a\n\t1. x\n\t2. y\n\t3. z\n2. b", line: 2) == "1. a\n\t1. x\n2. y\n\t1. z\n3. b")
    }

    @Test("A list's start value and the lazy style survive indenting")
    func indentKeepsStartAndLazyStyle() {
        #expect(indent("5. a\n6. b\n7. c", line: 1) == "5. a\n\t1. b\n6. c")
        #expect(indent("1. a\n1. b\n1. c", line: 1) == "1. a\n\t1. b\n1. c")
    }

    @Test("Indenting a parent keeps its nested list's numbering")
    func indentCarriesChildren() {
        #expect(indent("1. a\n2. b\n\t1. x\n\t2. y\n3. c", line: 1) == "1. a\n\t1. b\n\t\t1. x\n\t\t2. y\n2. c")
    }

    @Test("The caret follows its text when the marker shrinks")
    func caretFollowsText() {
        let text = (1 ... 10).map { "\($0). x" }.joined(separator: "\n")
        let result = engine.indent(text: text, selection: end(of: 9, in: text))
        #expect(result.text.hasSuffix("9. x\n\t1. x"))
        #expect(result.selection == .caret(result.text.count))
    }

    @Test("Outdenting a line with no indent changes nothing")
    func outdentNoOp() {
        #expect(outdent("1. a\n5. b", line: 1) == "1. a\n5. b")
    }

    // MARK: Return

    @Test("Return in the middle of a list moves later numbers along")
    func enterRenumbers() {
        #expect(enter("1. a\n2. b\n3. c", line: 0) == "1. a\n2. \n3. b\n4. c")
        #expect(enter("1. a\n1. b\n1. c", line: 0) == "1. a\n1. \n1. b\n1. c")
    }

    @Test("Return at the end of a list leaves earlier markers alone")
    func enterAtEnd() {
        #expect(enter("1. a\n7. b", line: 1) == "1. a\n7. b\n8. ")
    }

    // MARK: Legal numbering

    @Test("Return continues a legal marker in its own style", arguments: [
        ("1.1 a", "1.2 "), ("1.1. a", "1.2. "), ("1.1.9 a", "1.1.10 ")
    ])
    func legalContinues(_ line: String, _ next: String) {
        #expect(enter(line, line: 0) == line + "\n" + next)
    }

    @Test("Tab and Shift-Tab add and drop a level")
    func legalLevels() {
        let text = "1. a\n\t1.1 b\n\t1.2 c\n\t1.3 d"
        let nested = "1. a\n\t1.1 b\n\t\t1.1.1 c\n\t1.2 d"
        #expect(indent(text, line: 2) == nested)
        #expect(outdent(nested, line: 2) == text)
        #expect(outdent(text, line: 3) == "1. a\n\t1.1 b\n\t1.2 c\n2. d")
    }

    @Test("Once a list is legal, new nested items are legal too")
    func legalIsInherited() {
        #expect(indent("1. a\n\t1.1 b\n2. c\n3. d", line: 3) == "1. a\n\t1.1 b\n2. c\n\t2.1 d")
    }

    @Test("Unindented legal numbers nest by their own level")
    func legalFlat() {
        #expect(indent("1. a\n1.1 b\n1.2 c\n1.3 d\n2. e", line: 2) == "1. a\n1.1 b\n\t1.1.1 c\n1.2 d\n2. e")
        #expect(enter("1. a\n1.1 b\n1.2 c\n2. d", line: 1) == "1. a\n1.1 b\n1.2 \n1.3 c\n2. d")
    }

    @Test("Indenting a whole unindented legal list keeps its levels")
    func legalFlatBlock() {
        let text = "1. a\n1.1 b\n1.2 c\n2. d"
        let result = engine.indent(text: text, selection: TextSelection(location: 0, length: text.count))
        #expect(result.text == "\t1. a\n\t1.1 b\n\t1.2 c\n\t2. d")
    }

    @Test("Moving an item re-prefixes the legal items under it")
    func legalMove() {
        let text = "1. a\n\t1.1 b\n\t1.2 c\n2. d"
        #expect(engine.moveLineDown(text: text, selection: end(of: 2, in: text)).text == "1. a\n\t1.1 b\n2. d\n\t2.1 c")
    }

    @Test("Legal lists with different prefixes and no parent stay separate")
    func legalSeparatePrefixes() {
        #expect(enter("1.1 a\n1.2 b\n2.1 c", line: 0) == "1.1 a\n1.2 \n1.3 b\n2.1 c")
    }

    @Test("Numbers that are not list markers start no list", arguments: ["0.5 cups", "2.0 release", "12.21.2026 note", "1.1", "3 items", "1..2 x"])
    func notMarkers(_ line: String) {
        #expect(enter(line, line: 0) == line + "\n")
    }
}
