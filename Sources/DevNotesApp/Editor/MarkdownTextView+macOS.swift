#if os(macOS)
import AppKit
import DevNotesCore
import DevNotesSession
import SwiftUI

// The AppKit (NSTextView) side of `MarkdownTextView`. Split out of the 1,480-line file it shared
// with the iOS side; change tracking common to both lives in `EditorUpdateTracker`.

struct MarkdownTextViewRepresentable: NSViewRepresentable {
    @Binding var text: String
    @Binding var selection: DevNotesCore.TextSelection
    var style: StyleSheet
    var palette: EditorPalette
    var wrapText: Bool
    var showLineNumbers: Bool
    var spellCheck: Bool
    var zoom: Double
    var currentLineHighlight: PlatformColor?
    var bottomPadding: Double
    var searchMatches: [DevNotesCore.TextSelection]
    var currentMatch: DevNotesCore.TextSelection?
    var similarMatches: [DevNotesCore.TextSelection]
    var similarHighlightColor: PlatformColor?
    var focusRequest: Int
    var undoRequest: Int
    var scrollRequest: Int
    var loadGeneration: Int
    var openLinksOnLongPress: Bool
    var onKeyChord: (@MainActor (DevNotesCore.KeyChord) -> Bool)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        // `usingTextLayoutManager: true` selects the TextKit 2 stack. `EditorTextView` overrides
        // `keyDown` so the user's keymap (indent/outdent/select-to-edge) is honoured before the
        // field editor's default handling.
        let textView = EditorTextView(usingTextLayoutManager: true)
        textView.onKeyChord = onKeyChord
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isVerticallyResizable = true
        // Basic spell checking only: continuous red-squiggle checking, but never grammar checks or
        // automatic text/spelling substitutions (those rewrite code and identifiers unbidden).
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isGrammarCheckingEnabled = false
        // Smart-dash / smart-quote substitution rewrites the very characters Markdown depends on:
        // typing `--` becomes an em-dash, so `---` never forms a thematic break ("the second dash
        // collapses into a single dash"), and straight quotes turn curly inside code. These are
        // SEPARATE from text replacement above, so they must be disabled explicitly — otherwise a
        // typed rule fails while a pasted one (substitution never runs on paste) renders fine.
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        // The text view must NOT paint its own (opaque) background: it draws right over the
        // current-line band `draw(_:)` lays down first, which was why the highlight never appeared.
        // The scroll view supplies the editor background instead, so the band shows behind the text.
        textView.drawsBackground = false
        // Click-and-hold-to-open-URL, the Mac counterpart of the iOS long press (the text view is
        // editable, so links are never clickable any other way). `delaysPrimaryMouseButtonEvents =
        // false` is essential: the text view must keep receiving mouse-downs immediately, so a plain
        // click still places the caret and a drag still selects while the recogniser waits out the
        // hold.
        let press = NSPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        press.minimumPressDuration = 0.5
        press.delaysPrimaryMouseButtonEvents = false
        textView.addGestureRecognizer(press)
        context.coordinator.textView = textView

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        // Draw a solid editor background across the whole scroll area (text + ruler strip + corner),
        // so turning the line-number gutter on can't let a translucent/grey control background bleed
        // through and make the editor look dimmed.
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        // A bottom content inset is scroll-past-end room: the caret on the last line no longer sits
        // flush against the window edge, and the final lines can scroll up into view.
        scrollView.automaticallyAdjustsContentInsets = false

        // Line-number gutter: a FIXED overlay floated over a left text inset (visibility toggled in
        // updateNSView), NOT an NSRulerView — toggling `rulersVisible` on a TextKit 2 view retiled
        // the scroll view and blanked the viewport (see `MacLineNumberGutter`). As a floating
        // subview it stays put while the text scrolls beneath it.
        let gutter = MacLineNumberGutter(textView: textView, scrollView: scrollView)
        gutter.frame = NSRect(x: 0, y: 0, width: MacLineNumberGutter.width, height: scrollView.bounds.height)
        gutter.isHidden = true
        scrollView.addFloatingSubview(gutter, for: .vertical)
        context.coordinator.gutter = gutter

        // Redraw the gutter (and resize it to the visible height) as the user scrolls or the view
        // resizes.
        scrollView.contentView.postsBoundsChangedNotifications = true
        context.coordinator.observeBoundsChanges(of: scrollView.contentView)

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? EditorTextView else { return }
        context.coordinator.parent = self
        textView.onKeyChord = onKeyChord

        // Current-line band: hand the colour to the view and force a redraw when it changes (toggled
        // on/off, theme switched, or a new colour picked in Settings).
        if context.coordinator.currentLineHighlightChanged(currentLineHighlight) {
            textView.currentLineHighlight = currentLineHighlight
            textView.needsDisplay = true
        }
        // A zoom change must re-run the (font-sizing) syntax pass over the whole note.
        if context.coordinator.tracker.zoomChanged(zoom) {
            context.coordinator.tracker.invalidateHighlight()
        }
        // A new DevStyle profile (or a light/dark switch) re-colours the note and the editor chrome
        // in place: the text, selection, caret, scroll position and undo stack are untouched.
        if context.coordinator.paletteChanged(palette) {
            context.coordinator.tracker.invalidateHighlight()
            textView.insertionPointColor = palette[.cursor]
            textView.selectedTextAttributes = [.backgroundColor: palette[.selection]]
            textView.ruleColor = palette[.rule]
            textView.matchingBracketColor = palette[.matchingBracket]
            context.coordinator.gutter?.palette = palette
            textView.needsDisplay = true
        }
        let background = StyleApplier(palette: palette, zoom: CGFloat(zoom)).editorBackground(from: style)
        if scrollView.backgroundColor != background {
            scrollView.backgroundColor = background
        }

        let bottomInset = CGFloat(max(0, bottomPadding))
        if scrollView.contentInsets.bottom != bottomInset {
            scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
            // The scrollable extent just changed under the viewport — re-lay it before it can paint
            // a stale (partly empty) frame.
            context.coordinator.relayoutViewport(of: scrollView)
        }

        // Show/hide the gutter by toggling its overlay and the text view's LEFT inset (so the text
        // clears the numbers) — never `rulersVisible`, which retiled the scroll view and blanked the
        // TextKit 2 viewport. Changing `textContainerInset` is a routine relayout the text view
        // handles in place (iOS toggles the same way and never blanks), so the text stays visible.
        if context.coordinator.showLineNumbersChanged(showLineNumbers) {
            context.coordinator.gutter?.isHidden = !showLineNumbers
            var inset = textView.textContainerInset
            inset.width = showLineNumbers ? MacLineNumberGutter.width : 8
            textView.textContainerInset = inset
            context.coordinator.gutter?.needsDisplay = true
            textView.needsDisplay = true
        }
        // Keep the floating gutter sized to the visible height and repainted this pass.
        if let gutter = context.coordinator.gutter {
            gutter.frame = NSRect(x: 0, y: 0, width: MacLineNumberGutter.width,
                                  height: scrollView.contentView.bounds.height)
        }

        // Consumed every pass (not just when the string differs) so a load that happens to leave
        // the text unchanged doesn't leave this flag pending and misattribute a later, genuine
        // edit as a note switch.
        let isNoteLoad = context.coordinator.tracker.loadGenerationChanged(loadGeneration)
        if textView.string != text {
            // A model-driven text change reassigns the whole string, which snaps the scroll to the
            // top and wipes attribute runs. Pin the scroll offset across the swap so a toolbar
            // action can't fling the view — the "toolbar causes massive jumping / text disappears"
            // report.
            context.coordinator.preservingScroll(of: scrollView) {
                if isNoteLoad {
                    // Opening/switching notes: a hard reset is correct here, but it must also drop
                    // any undo history from the note that was just closed — otherwise Cmd-Z in the
                    // newly-opened note could replay edits from a completely different file.
                    textView.string = text
                    textView.undoManager?.removeAllActions()
                } else {
                    // A same-note model edit (outline command, find/replace, insert date/time) must
                    // go through shouldChangeText/didChangeText — the pairing AppKit's own undo
                    // manager relies on — instead of a raw `.string =` reset, which registered no
                    // undo action for the edit AND desynced the undo manager's notion of the text
                    // storage generation, breaking Cmd-Z for everything after it (the "Undo doesn't
                    // work" report).
                    context.coordinator.applyModelTextChange(to: textView, newText: text)
                }
            }
            context.coordinator.tracker.invalidateHighlight()
        }
        applyWrapping(to: textView, in: scrollView, coordinator: context.coordinator)

        if textView.isContinuousSpellCheckingEnabled != spellCheck {
            textView.isContinuousSpellCheckingEnabled = spellCheck
        }

        textView.typingAttributes = StyleApplier(palette: palette, zoom: CGFloat(zoom)).bodyAttributes(from: style)
        // Re-highlight only when the text or style actually changed. The delegate callbacks
        // already highlight after each edit, and this update pass runs right behind them — without
        // this guard every keystroke paid for the full syntax pass twice.
        if context.coordinator.tracker.needsHighlight(text: textView.string, style: style),
           let storage = textView.textStorage {
            // Re-colouring re-lays the TextKit 2 viewport, which can shake the scroll position;
            // pin it so a background re-highlight never makes the screen jump under the reader.
            context.coordinator.preservingScroll(of: scrollView) {
                context.coordinator.highlighter(for: textView).apply(to: storage)
            }
            context.coordinator.tracker.didHighlight(text: textView.string, style: style)
        }
        context.coordinator.applyHighlights(
            searchMatches: searchMatches,
            currentMatch: currentMatch,
            similarMatches: similarMatches,
            similarColor: similarHighlightColor
        )
        // Only a selection the view didn't itself report is applied (see
        // `EditorUpdateTracker.selectionToApply`): SwiftUI update passes lag the delegate callbacks,
        // and re-applying a fast typist's stale caret snapped it — and the scroll — backwards.
        if let desired = context.coordinator.tracker.selectionToApply(
            model: selection,
            view: textView.selectedRange(),
            textLength: (textView.string as NSString).length
        ) {
            textView.setSelectedRange(desired)
            // Keep the caret on-screen after a command-driven selection change (move line,
            // select-to-edge, open-at-last-line) — the view no longer scrolls it off the bottom.
            textView.scrollRangeToVisible(desired)
            context.coordinator.relayoutViewport(of: scrollView)
        }

        // A bumped focus token asks the editor to take first responder (new/opened note) so the
        // caret is live without a click. Deferred so it runs after this layout pass settles.
        if context.coordinator.tracker.focusRequestChanged(focusRequest) {
            DispatchQueue.main.async { [weak textView] in
                guard let textView, let window = textView.window else { return }
                window.makeFirstResponder(textView)
            }
        }
        // A bumped undo token performs one undo step (parity with the iOS toolbar button).
        if context.coordinator.tracker.undoRequestChanged(undoRequest) {
            textView.undoManager?.undo()
        }
        // A bumped scroll token re-scrolls to the (possibly unchanged) selection — covers clicking
        // the same search/outline result twice, which the selection-diff check above would skip.
        if context.coordinator.tracker.scrollRequestChanged(scrollRequest) {
            textView.scrollRangeToVisible(textView.selectedRange())
        }

        context.coordinator.gutter?.needsDisplay = true
    }

    /// Configures soft-wrap vs. horizontal-scroll on the text container. Idempotent: skips the work
    /// when the mode and width already match what was last applied — re-setting the container size
    /// every observable update (each keystroke, each autosave refresh) forced a relayout that
    /// jostled the scroll position.
    private func applyWrapping(to textView: NSTextView, in scrollView: NSScrollView, coordinator: Coordinator) {
        guard let container = textView.textContainer else { return }
        let width = scrollView.contentSize.width
        if coordinator.wrappingUnchanged(wrapText: wrapText, width: width) { return }
        if wrapText {
            container.widthTracksTextView = true
            container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            textView.maxSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            scrollView.hasHorizontalScroller = false
        } else {
            container.widthTracksTextView = false
            container.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            textView.isHorizontallyResizable = true
            textView.autoresizingMask = [.width, .height]
            textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            scrollView.hasHorizontalScroller = true
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownTextViewRepresentable
        weak var textView: NSTextView?
        /// Highlight cache, request counters, zoom and the stale-selection guard, shared with the
        /// iOS coordinator (`EditorUpdateTracker`, in DevNotesSession, tested).
        var tracker = EditorUpdateTracker()
        weak var gutter: MacLineNumberGutter?
        private let engine = OutlineEngine()

        /// Last-seen gutter state, so a line-number toggle can force a re-colour.
        private var lastShowLineNumbers: Bool?
        /// True while find-match or "Highlight Similar" backgrounds are painted, so we only pay to
        /// clear them when something was actually applied (never on the ordinary typing path with
        /// both features off).
        private var hasHighlight = false

        /// The character range an in-progress edit will land on (from `shouldChangeText`), so the
        /// following `textDidChange` re-colours only the edited paragraph(s) instead of the whole
        /// note. `nil` means "range unknown" → fall back to a full re-colour.
        private var pendingEditRange: NSRange?

        /// Last wrap mode + width applied to the container, so `applyWrapping` can skip redundant
        /// (relayout-inducing) reconfiguration on every observable update.
        private var appliedWrapText: Bool?
        private var appliedWrapWidth: CGFloat?

        /// Last current-line colour + zoom pushed to the view, so an unchanged value doesn't force a
        /// wasteful full redraw / re-highlight on every keystroke.
        private var lastCurrentLineHighlight: PlatformColor?
        private var didApplyCurrentLineHighlight = false

        /// True when the current-line colour changed since the last update (records the new value).
        func currentLineHighlightChanged(_ color: PlatformColor?) -> Bool {
            defer { lastCurrentLineHighlight = color; didApplyCurrentLineHighlight = true }
            guard didApplyCurrentLineHighlight else { return true }
            return lastCurrentLineHighlight != color
        }

        /// Last DevStyle palette applied, so a profile or light/dark change re-colours the note once.
        private var lastPalette: EditorPalette?

        /// True when the palette changed since the last update (records the new value).
        func paletteChanged(_ value: EditorPalette) -> Bool {
            defer { lastPalette = value }
            return lastPalette != value
        }

        /// True when the wrap mode + width already match the last-applied configuration (and records
        /// the requested values so the first call for a given mode/width always applies).
        func wrappingUnchanged(wrapText: Bool, width: CGFloat) -> Bool {
            let unchanged = appliedWrapText == wrapText && appliedWrapWidth == width
            appliedWrapText = wrapText
            appliedWrapWidth = width
            return unchanged
        }

        /// Runs `work` (which re-applies attributes and can shake the TextKit 2 viewport) while
        /// pinning the clip view's scroll origin, so a re-colour never makes the screen jump.
        @MainActor
        func preservingScroll(of scrollView: NSScrollView, _ work: () -> Void) {
            let origin = scrollView.contentView.bounds.origin
            work()
            if scrollView.contentView.bounds.origin != origin {
                scrollView.contentView.setBoundsOrigin(origin)
                scrollView.reflectScrolledClipView(scrollView.contentView)
                relayoutViewport(of: scrollView)
            }
        }

        /// Re-lays the TextKit 2 viewport for wherever the clip view now sits, then repaints.
        ///
        /// TextKit 2 only builds layout fragments for the current viewport, and both the text and the
        /// line-number gutter draw *only* those fragments. Moving the clip view programmatically —
        /// pinning an origin back after a re-colour, following the caret with `scrollRangeToVisible`,
        /// changing the scroll-past-end inset — can leave the newly exposed band with no fragments at
        /// all, so it renders as bare background (with no line numbers beside it) until the next real
        /// scroll happens to re-trigger layout. That is the "blank area at the top of the text panel"
        /// on notes past roughly a screenful, where TextKit 2 stops laying the whole document out
        /// eagerly. Asking the viewport controller to lay out now closes the gap in the same pass.
        @MainActor
        func relayoutViewport(of scrollView: NSScrollView) {
            guard let textView = scrollView.documentView as? NSTextView else { return }
            textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
            textView.needsDisplay = true
            gutter?.needsDisplay = true
        }

        // MARK: - Click-and-hold → open URL

        /// Opens the URL under the press point, if the Settings toggle is on and the press landed
        /// inside a detected link (bare URLs and the address part of `[text](url)` alike).
        @MainActor @objc func handleLongPress(_ gesture: NSPressGestureRecognizer) {
            guard gesture.state == .began, parent.openLinksOnLongPress, let textView else { return }
            let offset = textView.characterIndexForInsertion(at: gesture.location(in: textView))
            guard let url = DevNotesCore.LinkDetector.url(in: textView.string, at: offset) else { return }
            NSWorkspace.shared.open(url)
        }

        /// Applies a model-driven, same-note text change (outline command, toolbar action,
        /// find/replace, insert date/time) as the smallest possible `shouldChangeText`/
        /// `didChangeText` edit — the pairing AppKit's own edits use to register undo — instead of
        /// a raw `textView.string =` reset, so it lands on the undo stack like a normal keystroke.
        @MainActor
        func applyModelTextChange(to textView: NSTextView, newText: String) {
            guard let change = TextDiff.minimalEdit(from: textView.string, to: newText) else { return }
            if textView.shouldChangeText(in: change.range, replacementString: change.replacement) {
                textView.textStorage?.replaceCharacters(in: change.range, with: change.replacement)
                textView.didChangeText()
            }
        }

        /// Paints a faint background over every Find match, a stronger one over the current match,
        /// and `similarColor` over every "Highlight Similar" match. Cleared and repainted each pass
        /// so a changed query/cursor/selection stays in sync; skipped entirely when there's nothing
        /// to show and nothing was shown last time.
        @MainActor
        func applyHighlights(
            searchMatches: [DevNotesCore.TextSelection],
            currentMatch: DevNotesCore.TextSelection?,
            similarMatches: [DevNotesCore.TextSelection],
            similarColor: PlatformColor?
        ) {
            guard let storage = textView?.textStorage else { return }
            guard searchMatches.isEmpty == false || similarMatches.isEmpty == false || hasHighlight else { return }
            let full = NSRange(location: 0, length: storage.length)
            storage.removeAttribute(.backgroundColor, range: full)
            let all = parent.palette[.searchMatch]
            let focused = parent.palette[.searchCurrent]
            for match in searchMatches {
                let range = NSRange(location: match.location, length: match.length)
                guard NSMaxRange(range) <= storage.length else { continue }
                let color = (match == currentMatch) ? focused : all
                storage.addAttribute(.backgroundColor, value: color, range: range)
            }
            if let similarColor {
                for match in similarMatches {
                    let range = NSRange(location: match.location, length: match.length)
                    guard NSMaxRange(range) <= storage.length else { continue }
                    storage.addAttribute(.backgroundColor, value: similarColor, range: range)
                }
            }
            hasHighlight = searchMatches.isEmpty == false || similarMatches.isEmpty == false
        }

        /// True when the gutter visibility changed since the last update (and records the new
        /// value). Toggling line numbers must not leave the note text in the default colour.
        func showLineNumbersChanged(_ value: Bool) -> Bool {
            defer { lastShowLineNumbers = value }
            return lastShowLineNumbers != value
        }

        init(_ parent: MarkdownTextViewRepresentable) { self.parent = parent }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        func observeBoundsChanges(of view: NSView) {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(boundsDidChange),
                name: NSView.boundsDidChangeNotification,
                object: view
            )
        }

        @MainActor @objc private func boundsDidChange(_ notification: Notification) {
            // Re-fit the floating gutter to the (possibly resized) visible height and repaint it so
            // its numbers track the text as it scrolls.
            if let gutter, let scrollView = textView?.enclosingScrollView {
                gutter.frame = NSRect(x: 0, y: 0, width: MacLineNumberGutter.width,
                                      height: scrollView.contentView.bounds.height)
            }
            gutter?.needsDisplay = true
        }

        /// Records where the pending edit will land (and how long the inserted text is) so the
        /// `textDidChange` that follows can re-colour only the affected paragraph(s). Always returns
        /// true — this observes, it never blocks the edit.
        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            let insertedLength = (replacementString as NSString?)?.length ?? 0
            pendingEditRange = NSRange(location: affectedCharRange.location, length: insertedLength)
            return true
        }

        /// Intercepts Return to continue (or exit) a list marker via the pure `OutlineEngine`,
        /// so bullets and numbered items auto-continue on the next line. A plain newline (no
        /// marker involved) falls through to AppKit's native insertion, and a list edit is applied
        /// as the smallest possible replacement — the old code replaced the WHOLE string on every
        /// Return, re-laying the entire TextKit 2 viewport and lurching the scroll each time.
        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
            let range = textView.selectedRange()
            let selection = DevNotesCore.TextSelection(location: range.location, length: range.length)
            let edit = engine.insertNewline(text: textView.string, selection: selection)

            let plain = (textView.string as NSString).replacingCharacters(in: range, with: "\n")
            if edit.text == plain, edit.selection == .caret(range.location + 1) { return false }

            guard let change = TextDiff.minimalEdit(from: textView.string, to: edit.text) else { return true }
            // The `shouldChangeText`/`didChangeText` pair keeps undo working and routes through
            // `textDidChange`, which updates the bindings and re-colours just the edited lines.
            if textView.shouldChangeText(in: change.range, replacementString: change.replacement) {
                textView.textStorage?.replaceCharacters(in: change.range, with: change.replacement)
                textView.didChangeText()
            }
            textView.setSelectedRange(NSRange(location: edit.selection.location, length: edit.selection.length))
            textView.scrollRangeToVisible(textView.selectedRange())
            if let scrollView = textView.enclosingScrollView {
                relayoutViewport(of: scrollView)
            }
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            let range = textView.selectedRange()
            let reported = DevNotesCore.TextSelection(location: range.location, length: range.length)
            tracker.lastReportedSelection = reported
            parent.selection = reported
            // Re-colour only the paragraph(s) this edit touched (see `MarkdownHighlighter.apply`).
            // Colouring the whole document on every keystroke re-laid the entire TextKit 2 viewport,
            // which on longer notes left freshly-typed glyphs unrendered until a relayout (Return) —
            // the "text disappears after ~500 words until Return is pressed" report.
            let editedRange = pendingEditRange
            pendingEditRange = nil
            if let storage = textView.textStorage {
                // Pin the scroll position across the re-colour, then follow the caret ourselves — so
                // re-colouring never jumps the view, but typing at the bottom still keeps the caret
                // on-screen.
                if let scrollView = textView.enclosingScrollView {
                    preservingScroll(of: scrollView) {
                        highlighter(for: textView).apply(to: storage, editedRange: editedRange)
                    }
                } else {
                    highlighter(for: textView).apply(to: storage, editedRange: editedRange)
                }
                tracker.didHighlight(text: textView.string, style: parent.style)
            }
            restyleRules(in: textView)
            // Follow the caret as the user types so text added at the bottom isn't clipped, then
            // re-lay the viewport for wherever that left the clip view.
            textView.scrollRangeToVisible(range)
            if let scrollView = textView.enclosingScrollView {
                relayoutViewport(of: scrollView)
            }
            textView.needsDisplay = true
            gutter?.needsDisplay = true
        }

        /// The syntax pass for the current settings and caret.
        @MainActor
        func highlighter(for textView: NSTextView) -> MarkdownHighlighter {
            MarkdownHighlighter(
                style: parent.style,
                palette: parent.palette,
                zoom: CGFloat(parent.zoom),
                caret: textView.selectedRange().location
            )
        }

        /// Shows a horizontal rule's dashes when the caret arrives on its line and hides them again
        /// when it leaves. Does nothing for every other caret move.
        @MainActor
        private func restyleRules(in textView: NSTextView) {
            // Mid-edit the storage and selection can disagree; `textDidChange` finishes the job.
            guard pendingEditRange == nil, let storage = textView.textStorage else { return }
            let highlighter = highlighter(for: textView)
            let ranges = highlighter.rulesToRestyle(in: storage)
            guard ranges.isEmpty == false else { return }
            let restyle = { for range in ranges { highlighter.apply(to: storage, editedRange: range) } }
            if let scrollView = textView.enclosingScrollView {
                preservingScroll(of: scrollView, restyle)
            } else {
                restyle()
            }
            textView.needsDisplay = true
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            let range = textView.selectedRange()
            let reported = DevNotesCore.TextSelection(location: range.location, length: range.length)
            tracker.lastReportedSelection = reported
            parent.selection = reported
            restyleRules(in: textView)
            // Repaint so the current-line band and the matching-bracket highlight follow the caret.
            textView.needsDisplay = true
        }
    }
}
#endif
