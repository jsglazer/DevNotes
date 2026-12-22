#if os(iOS)
import UIKit
import DevNotesCore
import DevNotesSession
import SwiftUI

final class EditorContainerView: UIView {
    let textView: UITextView
    let gutter: IOSLineNumberGutter
    /// Non-interactive overlay that draws a real horizontal line over every `---` thematic break.
    let ruleOverlay: IOSThematicBreakOverlay
    /// Underlay (behind the clear-backed text view) that fills the caret's line with a band.
    let currentLineView: IOSCurrentLineOverlay
    /// Underlay that highlights the bracket pair touching the caret.
    let bracketView: IOSMatchingBracketOverlay
    private let gutterWidth: CGFloat = 40
    /// Called after each layout pass so the coordinator can re-measure the keyboard overlap
    /// against the view's LIVE frame (SwiftUI may resize the editor after the keyboard shows).
    var onLayout: (() -> Void)?

    var showLineNumbers = false {
        didSet {
            gutter.isHidden = !showLineNumbers
            var inset = textView.textContainerInset
            inset.left = showLineNumbers ? gutterWidth + 4 : 8
            textView.textContainerInset = inset
            gutter.setNeedsDisplay()
        }
    }

    /// The DevStyle profile's editor colours: caret (`tintColor`), gutter and thematic-break rule.
    var palette: EditorPalette = .builtin(dark: false) {
        didSet {
            guard palette != oldValue else { return }
            textView.tintColor = palette[.cursor]
            gutter.palette = palette
            ruleOverlay.ruleColor = palette[.rule]
            bracketView.color = palette[.matchingBracket]
            refreshOverlays()
        }
    }

    /// Band colour for the caret's line, or nil to hide it.
    var currentLineHighlight: UIColor? {
        didSet {
            guard currentLineHighlight != oldValue else { return }
            currentLineView.color = currentLineHighlight
            currentLineView.isHidden = currentLineHighlight == nil
            currentLineView.setNeedsDisplay()
        }
    }

    init(textView: UITextView) {
        self.textView = textView
        self.gutter = IOSLineNumberGutter(textView: textView)
        self.ruleOverlay = IOSThematicBreakOverlay(textView: textView)
        self.currentLineView = IOSCurrentLineOverlay(textView: textView)
        self.bracketView = IOSMatchingBracketOverlay(textView: textView)
        bracketView.color = palette[.matchingBracket]
        super.init(frame: .zero)
        // Order matters: the current-line band and bracket highlight sit UNDER the (clear) text
        // view; the rule + gutter sit over it.
        addSubview(currentLineView)
        addSubview(bracketView)
        addSubview(textView)
        addSubview(ruleOverlay)
        addSubview(gutter)
        gutter.isHidden = true
        currentLineView.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Redraws the overlays that track the text view's live layout/scroll (band, rules, line numbers).
    func refreshOverlays() {
        gutter.setNeedsDisplay()
        ruleOverlay.setNeedsDisplay()
        currentLineView.setNeedsDisplay()
        bracketView.setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        textView.frame = bounds
        ruleOverlay.frame = bounds
        currentLineView.frame = bounds
        bracketView.frame = bounds
        gutter.frame = CGRect(x: 0, y: 0, width: gutterWidth, height: bounds.height)
        refreshOverlays()
        onLayout?()
    }
}

/// Fills the caret's line with a background band, tracking the text view's layout + scroll offset.
/// A non-interactive underlay drawn beneath the clear-backed `UITextView`, so the band appears
/// behind the text rather than over it.
final class IOSCurrentLineOverlay: UIView {
    private weak var textView: UITextView?
    var color: UIColor?

    init(textView: UITextView) {
        self.textView = textView
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let color, let textView,
              let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let viewport = layoutManager.textViewportLayoutController.viewportRange else { return }
        let ns = textView.text as NSString
        let caret = min(textView.selectedRange.location, ns.length)
        let lineRange = ns.lineRange(for: NSRange(location: caret, length: 0))
        let insetTop = textView.textContainerInset.top
        let offsetY = textView.contentOffset.y
        let documentStart = contentManager.documentRange.location

        color.setFill()
        // Walk only the fragments the viewport has ALREADY laid out. Enumerating from the document
        // start with `.ensuresLayout` forced a full-document layout on every redraw — and this
        // overlay redraws on every keystroke, caret move, and scroll tick, which is what kept the
        // scroll position churning.
        layoutManager.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            guard fragment.rangeInElement.location.compare(viewport.endLocation) == .orderedAscending else {
                return false
            }
            let offset = contentManager.offset(from: documentStart, to: fragment.rangeInElement.location)
            guard offset <= ns.length else { return true }
            let fragmentLine = ns.lineRange(for: NSRange(location: min(offset, ns.length), length: 0))
            guard NSEqualRanges(fragmentLine, lineRange) else {
                return offset <= lineRange.location
            }
            let frame = fragment.layoutFragmentFrame
            let bandRect = CGRect(x: 0, y: frame.minY + insetTop - offsetY, width: bounds.width, height: frame.height)
            UIRectFill(bandRect)
            return true
        }
    }
}

/// Highlights the bracket pair touching the caret, tracking the text view's layout + scroll offset.
/// A non-interactive underlay like `IOSCurrentLineOverlay`.
final class IOSMatchingBracketOverlay: UIView {
    private weak var textView: UITextView?
    /// The DevStyle profile's `matching-bracket` colour.
    var color: UIColor = .clear

    init(textView: UITextView) {
        self.textView = textView
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let textView, let layoutManager = textView.textLayoutManager else { return }
        let dx = textView.textContainerInset.left - textView.contentOffset.x
        let dy = textView.textContainerInset.top - textView.contentOffset.y
        color.setFill()
        let rects = BracketHighlight.rects(
            text: textView.text,
            selection: textView.selectedRange,
            layoutManager: layoutManager
        )
        for rect in rects {
            UIBezierPath(roundedRect: rect.offsetBy(dx: dx, dy: dy), cornerRadius: 2).fill()
        }
    }
}

/// Draws a real full-width horizontal line across each Markdown thematic-break line (`---`, `***`,
/// `___`) except the caret's, tracking the text view's layout + scroll offset like the line-number
/// gutter does. `MarkdownHighlighter` hides the dashes wherever the line is drawn.
final class IOSThematicBreakOverlay: UIView {
    private weak var textView: UITextView?
    /// The DevStyle profile's `muted` colour.
    var ruleColor: UIColor = .secondaryLabel

    init(textView: UITextView) {
        self.textView = textView
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let textView,
              let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let viewport = layoutManager.textViewportLayoutController.viewportRange
        else { return }

        let ns = textView.text as NSString
        guard ns.length > 0 else { return }
        let insetTop = textView.textContainerInset.top
        let offsetY = textView.contentOffset.y
        let leftInset = textView.textContainerInset.left
        let rightInset = textView.textContainerInset.right
        let caretLine = DevNotesCore.Markdown.lineRange(at: textView.selectedRange.location, in: ns)
        let documentStart = contentManager.documentRange.location

        // A 1-pt `.separator` hairline was effectively invisible, so `---` looked like it produced no
        // rule. Draw a clearly visible mid-grey line instead, snapped to the device pixel grid.
        // Enumeration is viewport-scoped and never forces layout: the old whole-document
        // `.ensuresLayout` walk destabilised fragment frames mid-draw, which is why a freshly typed
        // `---` rule could appear and immediately vanish.
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        ruleColor.setStroke()
        layoutManager.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            guard fragment.rangeInElement.location.compare(viewport.endLocation) == .orderedAscending else {
                return false
            }
            let frame = fragment.layoutFragmentFrame
            let y = frame.midY + insetTop - offsetY
            guard y >= rect.minY - 1, y <= rect.maxY + 1 else { return true }

            let offset = contentManager.offset(from: documentStart, to: fragment.rangeInElement.location)
            guard offset <= ns.length else { return true }
            let lineRange = ns.lineRange(for: NSRange(location: offset, length: 0))
            let line = ns.substring(with: lineRange).trimmingCharacters(in: .whitespacesAndNewlines)
            guard lineRange != caretLine, DevNotesCore.Markdown.isThematicBreak(line) else { return true }

            let path = UIBezierPath()
            path.lineWidth = 1.5
            let pixelY = (y * scale).rounded() / scale
            path.move(to: CGPoint(x: leftInset, y: pixelY))
            path.addLine(to: CGPoint(x: bounds.width - rightInset, y: pixelY))
            path.stroke()
            return true
        }
    }
}

/// The iOS counterpart to `LineNumberRulerView`: numbers logical lines by enumerating the layout
/// fragments and counting preceding newlines, offset by the text view's scroll position.
final class IOSLineNumberGutter: UIView {
    private weak var textView: UITextView?
    /// The DevStyle profile's gutter colours (`gutter-bg`, `gutter-fg`, `border`).
    var palette: EditorPalette = .builtin(dark: false)

    init(textView: UITextView) {
        self.textView = textView
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let textView,
              let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager
        else { return }

        palette[.gutterBackground].setFill()
        UIRectFill(rect)
        let separator = UIBezierPath()
        separator.move(to: CGPoint(x: bounds.maxX - 0.5, y: rect.minY))
        separator.addLine(to: CGPoint(x: bounds.maxX - 0.5, y: rect.maxY))
        palette[.gutterBorder].setStroke()
        separator.stroke()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: palette[.gutterText]
        ]

        // Number only the fragments the viewport has ALREADY laid out — the old enumeration from
        // the document start with `.ensuresLayout` forced a full-document layout on every redraw
        // (each keystroke and scroll tick while the gutter was on). Advance the line count from
        // one fragment to the next instead of rescanning the whole prefix per fragment.
        guard let viewport = layoutManager.textViewportLayoutController.viewportRange else { return }

        let string = textView.text as NSString
        let insetTop = textView.textContainerInset.top
        let offsetY = textView.contentOffset.y
        let documentStart = contentManager.documentRange.location

        var lineNumber = 1
        var countedTo = 0
        layoutManager.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            // Use `!= .orderedDescending` (not `== .orderedAscending`) so a fragment whose location
            // lands exactly on `viewport.endLocation` — e.g. the empty trailing line created by a
            // final newline, once the whole document fits in the viewport — still gets numbered.
            // The caret has no such boundary check, so excluding that fragment left the gutter one
            // line short of where the caret actually renders.
            guard fragment.rangeInElement.location.compare(viewport.endLocation) != .orderedDescending else {
                return false
            }
            let offset = min(contentManager.offset(from: documentStart, to: fragment.rangeInElement.location), string.length)
            lineNumber += string.newlineCount(in: NSRange(location: countedTo, length: max(0, offset - countedTo)))
            countedTo = max(countedTo, offset)

            let fragmentFrame = fragment.layoutFragmentFrame
            let y = fragmentFrame.minY + insetTop - offsetY
            if y + fragmentFrame.height >= rect.minY, y <= rect.maxY {
                let label = "\(lineNumber)" as NSString
                let size = label.size(withAttributes: attributes)
                label.draw(
                    at: CGPoint(x: bounds.maxX - size.width - 6, y: y),
                    withAttributes: attributes
                )
            }

            // TextKit 2 doesn't give a trailing blank line (the empty line after a final newline)
            // its own top-level fragment — it folds it in as a second, zero-length internal
            // `textLineFragment` on the document's LAST fragment. The caret still renders there
            // (caret placement works at line-fragment granularity, not just top-level fragments),
            // so without this the gutter's last number sits one full line above where the caret
            // actually sits. Only the true final fragment can carry this phantom line — a wrapped
            // continuation row always has a non-zero `characterRange`, so this never fires there.
            if fragment.rangeInElement.endLocation.compare(contentManager.documentRange.endLocation) == .orderedSame,
               fragment.textLineFragments.count > 1,
               let phantom = fragment.textLineFragments.last,
               phantom.characterRange.length == 0 {
                let phantomY = fragmentFrame.minY + phantom.typographicBounds.minY + insetTop - offsetY
                if phantomY + phantom.typographicBounds.height >= rect.minY, phantomY <= rect.maxY {
                    let label = "\(lineNumber + 1)" as NSString
                    let size = label.size(withAttributes: attributes)
                    label.draw(
                        at: CGPoint(x: bounds.maxX - size.width - 6, y: phantomY),
                        withAttributes: attributes
                    )
                }
            }
            return true
        }
    }
}
#endif
