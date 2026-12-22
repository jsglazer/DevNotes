import Foundation
import Testing
@testable import DevNotesCore

@Suite("BracketMatcher")
struct BracketMatcherTests {
    private func pair(_ text: String, caret: Int, length: Int = 0) -> BracketMatcher.Pair? {
        BracketMatcher.pair(touching: NSRange(location: caret, length: length), in: text as NSString)
    }

    private func unclosed(_ text: String) -> [Int] {
        let ns = text as NSString
        return BracketMatcher.unclosed(in: ns, range: NSRange(location: 0, length: ns.length))
    }

    @Test("The caret on either side of either bracket finds the pair", arguments: [1, 2, 4, 5])
    func caretTouching(_ caret: Int) {
        #expect(pair("a(bc)d", caret: caret) == .init(open: 1, close: 4))
    }

    @Test("No pair away from a bracket, or with a selection")
    func noPair() {
        #expect(pair("a(bc)d", caret: 3) == nil)
        #expect(pair("a(bc)d", caret: 0) == nil)
        #expect(pair("a(bc)d", caret: 1, length: 1) == nil)
        #expect(pair("", caret: 0) == nil)
        #expect(pair("()", caret: 9) == nil)
    }

    @Test("Nested and mixed brackets pair by kind")
    func nesting() {
        #expect(pair("([{}])", caret: 0) == .init(open: 0, close: 5))
        #expect(pair("([{}])", caret: 3) == .init(open: 2, close: 3))
        #expect(pair("([{}])", caret: 6) == .init(open: 0, close: 5))
    }

    @Test("The bracket before the caret wins; an unmatched one yields to its neighbour")
    func precedence() {
        #expect(pair("(a)(b)", caret: 3) == .init(open: 0, close: 2))
        #expect(pair("[(b)", caret: 1) == .init(open: 1, close: 3))
    }

    @Test("Pairs never span lines")
    func singleLine() {
        #expect(pair("(a\nb)", caret: 0) == nil)
        #expect(unclosed("(a\nb)") == [0])
        #expect(unclosed("ok (x)\nfoo [\r\n{y}\n(") == [11, 18])
    }

    @Test("Unclosed openers are reported, stray closers are not")
    func unclosedOpeners() {
        #expect(unclosed("- [ ] task (done) {x}") == [])
        #expect(unclosed("1) item :)") == [])
        #expect(unclosed("(a [b)") == [3])
        #expect(unclosed("((a)") == [0])
        #expect(unclosed("(]") == [0])
        #expect(unclosed("") == [])
    }

    @Test("Offsets are UTF-16")
    func utf16() {
        #expect(unclosed("😀(") == [2])
        #expect(pair("😀(é)", caret: 2) == .init(open: 2, close: 4))
    }
}
