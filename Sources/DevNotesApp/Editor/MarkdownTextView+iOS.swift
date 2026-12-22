#if os(iOS)
import UIKit
import DevNotesCore
import DevNotesSession
import SwiftUI

// The UIKit (UITextView) side of `MarkdownTextView`. Change tracking common to both platforms
// lives in `EditorUpdateTracker`; the overlay views are in `IOSEditorOverlays.swift`.

struct MarkdownTextViewRepresentable: UIViewRepresentable {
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
    /// Accepted for signature parity with macOS; the Find bar is macOS-only, so iOS ignores these.
    var searchMatches: [DevNotesCore.TextSelection]
    var currentMatch: DevNotesCore.TextSelection?
    /// Every occurrence of the current selection's text, painted with `similarHighlightColor`
    /// when the "Highlight Similar" toolbar button is active.
    var similarMatches: [DevNotesCore.TextSelection]
    var similarHighlightColor: PlatformColor?
    var focusRequest: Int
    /// Bumped by the model to perform one undo step (the pinned toolbar's Undo button).
    var undoRequest: Int
    /// Bumped by the model to scroll the caret/selection into view without a full note reload
    /// (jumping to a search result or outline heading within the already-open note).
    var scrollRequest: Int
    /// Bumped by the model every time the text was replaced wholesale (opening/switching notes),
    /// as opposed to an in-place edit — tells the editor surface when to reset the undo stack
    /// instead of registering the change as an undoable edit.
    var loadGeneration: Int
    /// When true, a long press that lands on a URL opens it in the browser.
    var openLinksOnLongPress: Bool
    /// Accepted for signature parity with macOS; iOS uses hardware-keyboard commands elsewhere and
    /// does not route key events through the keymap here.
    var onKeyChord: (@MainActor (DevNotesCore.KeyChord) -> Bool)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> EditorContainerView {
        // UITextView uses the TextKit 2 stack by default on iOS 16+.
        let textView = UITextView()
        textView.delegate = context.coordinator
        textView.autocorrectionType = .no
        textView.spellCheckingType = spellCheck ? .yes : .no
        // Smart dashes turn a typed `--` into an em-dash, so `---` never becomes a thematic break
        // ("the second dash collapses into a single dash"); smart quotes rewrite straight quotes in
        // code. Both are separate from autocorrection above, so disable them explicitly — pasted
        // Markdown skips substitution and renders fine, but typed Markdown needs these off to match.
        textView.smartDashesType = .no
        textView.smartQuotesType = .no
        textView.smartInsertDeleteType = .no
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        textView.backgroundColor = .clear
        // Keyboard-dismiss button pinned above the keyboard. A SwiftUI `.toolbar(placement:.keyboard)`
        // never attaches to this UIKit text view, so the button was missing; an inputAccessoryView is
        // the reliable way to give the editor a "hide keyboard" affordance on iOS.
        let accessory = UIToolbar()
        accessory.sizeToFit()
        accessory.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(
                image: UIImage(systemName: "keyboard.chevron.compact.down"),
                style: .plain,
                target: textView,
                action: #selector(UIResponder.resignFirstResponder)
            )
        ]
        textView.inputAccessoryView = accessory
        // Long-press-to-open-URL: recognised alongside the system's own long-press behaviours
        // (selection magnifier), and only acts when the press actually lands on a link and the
        // Settings toggle is on.
        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPress.delegate = context.coordinator
        textView.addGestureRecognizer(longPress)
        let container = EditorContainerView(textView: textView)
        context.coordinator.container = container
        context.coordinator.startObservingKeyboard()
        // Re-measure the keyboard overlap whenever the container is re-laid: SwiftUI's own keyboard
        // avoidance can resize the editor AFTER the keyboard notification fired, and an inset based
        // on the stale pre-layout frame double-counted the keyboard (text scrolled up past the top).
        container.onLayout = { [weak coordinator = context.coordinator] in
            coordinator?.applyBottomInset()
        }
        return container
    }

    func updateUIView(_ container: EditorContainerView, context: Context) {
        context.coordinator.parent = self
        let textView = container.textView
        let desiredSpellCheck: UITextSpellCheckingType = spellCheck ? .yes : .no
        if textView.spellCheckingType != desiredSpellCheck {
            textView.spellCheckingType = desiredSpellCheck
        }
        // Scroll-past-end room so the caret on the last line clears the keyboard/bottom edge. Uses
        // whichever is larger — the configured padding or the current keyboard overlap — so a SwiftUI
        // refresh mid-typing can't wipe the keyboard inset.
        context.coordinator.applyBottomInset()
        // A text mismatch here means the model changed the text out-of-band (an outline command,
        // find/replace) — assigning `.text` resets the scroll position and selection, which was the
        // "screen jumps / goes blank after a menu command" report. Pin the scroll offset across the
        // reset so the view stays put.
        let preservedOffset = textView.contentOffset
        var didResetText = false
        // Consumed every pass (not just when the text differs) so a load that happens to leave the
        // text unchanged doesn't leave this flag pending and misattribute a later, genuine edit as
        // a note switch.
        let isNoteLoad = context.coordinator.tracker.loadGenerationChanged(loadGeneration)
        if textView.text != text {
            if isNoteLoad {
                // Opening/switching notes: a hard reset is correct here, but it must also drop any
                // undo history from the note that was just closed — otherwise Cmd-Z / shake-to-undo
                // in the newly-opened note could replay edits from a completely different file.
                textView.text = text
                textView.undoManager?.removeAllActions()
            } else {
                // A same-note model edit (outline command, find/replace, insert date/time) must go
                // through `replace(_:withText:)` — UIKit's text-replacement entry point — instead of
                // a raw `.text =` reset, which registered no undo action for the edit (the "Undo
                // doesn't work" report).
                context.coordinator.applyModelTextChange(to: textView, newText: text)
            }
            // Resetting the string wipes attribute runs — re-colour is mandatory.
            context.coordinator.tracker.invalidateHighlight()
            didResetText = true
        }
        // A zoom change must re-run the (font-sizing) syntax pass over the whole note.
        if context.coordinator.tracker.zoomChanged(zoom) {
            context.coordinator.tracker.invalidateHighlight()
        }
        // A new DevStyle profile (or a light/dark switch) re-colours the note and the editor chrome
        // in place: the text, selection, caret, scroll position and undo stack are untouched.
        if context.coordinator.paletteChanged(palette) {
            context.coordinator.tracker.invalidateHighlight()
            container.palette = palette
        }
        let background = StyleApplier(palette: palette, zoom: CGFloat(zoom)).editorBackground(from: style)
        if container.backgroundColor != background {
            container.backgroundColor = background
        }
        textView.typingAttributes = StyleApplier(palette: palette, zoom: CGFloat(zoom)).bodyAttributes(from: style)
        // Skip the syntax pass when the delegate callbacks already highlighted this exact
        // text/style — otherwise every keystroke runs the highlighter twice.
        if context.coordinator.tracker.needsHighlight(text: textView.text, style: style) {
            context.coordinator.highlighter(for: textView).apply(to: textView.textStorage)
            context.coordinator.tracker.didHighlight(text: textView.text, style: style)
        }
        context.coordinator.applySimilarHighlight(matches: similarMatches, color: similarHighlightColor)

        // Only a selection the view didn't itself report (see `EditorUpdateTracker.selectionToApply`).
        if let desired = context.coordinator.tracker.selectionToApply(
            model: selection,
            view: textView.selectedRange,
            textLength: (textView.text as NSString).length
        ) {
            textView.selectedRange = desired
        }
        if didResetText, isNoteLoad == false, textView.contentOffset != preservedOffset {
            // Same-note model edit: keep the view where it was.
            textView.setContentOffset(preservedOffset, animated: false)
        }
        // Opening/switching notes always needs this scroll (last line, saved position, or a search
        // match). A bumped scroll token additionally forces it for a same-note jump (search result
        // or outline heading click) — otherwise the caret moves but the view doesn't follow it,
        // since a plain `selection` assignment alone has no scroll effect on iOS outside a load.
        if isNoteLoad || context.coordinator.tracker.scrollRequestChanged(scrollRequest) {
            DispatchQueue.main.async { [weak textView] in
                guard let textView else { return }
                textView.scrollRangeToVisible(textView.selectedRange)
            }
        }
        if container.showLineNumbers != showLineNumbers {
            container.showLineNumbers = showLineNumbers
        }
        container.currentLineHighlight = currentLineHighlight
        // Honour a focus request (new/opened note) so the caret is live without a tap.
        if context.coordinator.tracker.focusRequestChanged(focusRequest) {
            DispatchQueue.main.async { [weak textView] in textView?.becomeFirstResponder() }
        }
        // A bumped undo token performs one undo step on the text view's undo manager.
        if context.coordinator.tracker.undoRequestChanged(undoRequest) {
            textView.undoManager?.undo()
        }
        container.refreshOverlays()
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: MarkdownTextViewRepresentable
        weak var container: EditorContainerView?
        /// Highlight cache, request counters, zoom and the stale-selection guard, shared with the
        /// macOS coordinator (`EditorUpdateTracker`, in DevNotesSession, tested).
        var tracker = EditorUpdateTracker()
        private let engine = OutlineEngine()

        /// The character range an in-progress edit will land on (from `shouldChangeText`), so the
        /// following `textViewDidChange` re-colours only the edited paragraph(s). `nil` → full pass.
        private var pendingEditRange: NSRange?

        /// The keyboard's frame in screen coordinates from the most recent frame-change
        /// notification, or nil while it's hidden. The overlap is re-derived from this at every
        /// layout pass rather than captured once: SwiftUI's keyboard avoidance can resize the
        /// editor after the notification fires, and a frozen overlap then double-counted the
        /// keyboard — the "text scrolls up beyond the top edge" report.
        private var keyboardScreenFrame: CGRect?

        /// True while "Highlight Similar" backgrounds are painted, so we only pay to clear them
        /// when some were actually applied.
        private var hasSimilarHighlight = false

        /// How far the keyboard currently overlaps the editor (points), measured against the text
        /// view's LIVE frame.
        private var keyboardOverlap: CGFloat {
            guard let keyboardScreenFrame,
                  let textView = container?.textView,
                  let window = textView.window else { return 0 }
            let keyboardFrame = window.convert(keyboardScreenFrame, from: window.screen.coordinateSpace)
            let textFrame = textView.convert(textView.bounds, to: window)
            return max(0, textFrame.maxY - keyboardFrame.minY)
        }

        /// Sets the text view's bottom scroll-past-end inset to whichever is larger: the note's
        /// configured `bottomPadding`, or the height the keyboard currently covers. Called from the
        /// keyboard handler, `updateUIView`, and the container's layout pass, so neither a SwiftUI
        /// refresh nor a post-keyboard resize can leave a stale inset behind.
        func applyBottomInset() {
            guard let textView = container?.textView else { return }
            let bottom = max(CGFloat(max(0, parent.bottomPadding)), keyboardOverlap)
            if textView.contentInset.bottom != bottom {
                textView.contentInset.bottom = bottom
                textView.verticalScrollIndicatorInsets.bottom = bottom
            }
        }

        /// Subscribes to keyboard-frame changes so the editor can inset itself out from under the
        /// keyboard and keep the caret visible — without this the last lines slid behind the keyboard
        /// with no way to scroll them back into view.
        func startObservingKeyboard() {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(keyboardFrameWillChange(_:)),
                name: UIResponder.keyboardWillChangeFrameNotification,
                object: nil
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(keyboardWillHide(_:)),
                name: UIResponder.keyboardWillHideNotification,
                object: nil
            )
        }

        @objc private func keyboardFrameWillChange(_ note: Notification) {
            guard let value = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
            keyboardScreenFrame = value.cgRectValue
            applyBottomInset()
            if let textView = container?.textView {
                scrollCaretToVisible(in: textView, animated: true)
            }
        }

        @objc private func keyboardWillHide(_ note: Notification) {
            keyboardScreenFrame = nil
            applyBottomInset()
        }

        /// Scrolls the caret's rect into view above the keyboard after an inset change.
        private func scrollCaretToVisible(in textView: UITextView, animated: Bool) {
            guard let selectedRange = textView.selectedTextRange else { return }
            let caret = textView.caretRect(for: selectedRange.end)
            guard caret.isNull == false, caret.isInfinite == false else { return }
            textView.scrollRectToVisible(caret.insetBy(dx: 0, dy: -8), animated: animated)
        }

        /// Last DevStyle palette applied, so a profile or light/dark change re-colours the note once.
        private var lastPalette: EditorPalette?

        /// True when the palette changed since the last update (records the new value).
        func paletteChanged(_ value: EditorPalette) -> Bool {
            defer { lastPalette = value }
            return lastPalette != value
        }

        // MARK: - Long press → open URL

        /// Lets the link long-press coexist with the system's own long-press gestures (text
        /// selection/magnifier) instead of fighting them.
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool { true }

        /// Opens the URL under the press point, if the Settings toggle is on and the press lands
        /// inside a detected link (bare URLs and the address part of `[text](url)` alike).
        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, parent.openLinksOnLongPress,
                  let textView = container?.textView, let text = textView.text else { return }
            let point = gesture.location(in: textView)
            guard let position = textView.closestPosition(to: point) else { return }
            let offset = textView.offset(from: textView.beginningOfDocument, to: position)
            guard let url = DevNotesCore.LinkDetector.url(in: text, at: offset) else { return }
            UIApplication.shared.open(url)
        }

        /// Applies a model-driven, same-note text change (outline command, toolbar action,
        /// find/replace, insert date/time) via `replace(_:withText:)` — UIKit's text-replacement
        /// entry point — instead of a raw `.text =` reset, so it registers on the undo stack
        /// instead of being invisible to Cmd-Z / shake-to-undo.
        @MainActor
        func applyModelTextChange(to textView: UITextView, newText: String) {
            guard let change = TextDiff.minimalEdit(from: textView.text, to: newText),
                  let start = textView.position(from: textView.beginningOfDocument, offset: change.range.location),
                  let end = textView.position(from: start, offset: change.range.length),
                  let range = textView.textRange(from: start, to: end)
            else { return }
            textView.replace(range, withText: change.replacement)
        }

        /// Paints `color` over every "Highlight Similar" match. Cleared and repainted each pass so a
        /// changed selection stays in sync; skipped entirely when there's nothing to show and
        /// nothing was shown last time.
        @MainActor
        func applySimilarHighlight(matches: [DevNotesCore.TextSelection], color: PlatformColor?) {
            guard matches.isEmpty == false || hasSimilarHighlight else { return }
            guard let storage = container?.textView.textStorage else { return }
            let full = NSRange(location: 0, length: storage.length)
            storage.removeAttribute(.backgroundColor, range: full)
            if let color {
                for match in matches {
                    let range = NSRange(location: match.location, length: match.length)
                    guard NSMaxRange(range) <= storage.length else { continue }
                    storage.addAttribute(.backgroundColor, value: color, range: range)
                }
            }
            hasSimilarHighlight = matches.isEmpty == false
        }

        init(_ parent: MarkdownTextViewRepresentable) { self.parent = parent }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        /// Intercepts Return to continue (or exit) a list marker via the pure `OutlineEngine`.
        /// A plain newline (no marker involved) goes through UIKit's native insertion — the path
        /// that never disturbs the scroll — and a list edit is applied as the smallest possible
        /// replacement. The old code reassigned `.text` wholesale, which re-laid the entire
        /// document and snapped the scroll to the top before the pin put it back: the "screen
        /// flashes up and back down on Return" report.
        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard text == "\n" else {
                // Record where non-newline input lands so `textViewDidChange` re-colours only the
                // edited paragraph(s) rather than the whole note on every keystroke.
                pendingEditRange = NSRange(location: range.location, length: (text as NSString).length)
                return true
            }
            let selection = DevNotesCore.TextSelection(location: range.location, length: range.length)
            let edit = engine.insertNewline(text: textView.text, selection: selection)

            let plain = (textView.text as NSString).replacingCharacters(in: range, with: "\n")
            if edit.text == plain, edit.selection == .caret(range.location + 1) {
                pendingEditRange = NSRange(location: range.location, length: 1)
                return true
            }

            guard let change = TextDiff.minimalEdit(from: textView.text, to: edit.text) else { return false }
            textView.textStorage.replaceCharacters(in: change.range, with: change.replacement)
            textView.selectedRange = NSRange(location: edit.selection.location, length: edit.selection.length)
            textView.typingAttributes = StyleApplier(palette: parent.palette, zoom: CGFloat(parent.zoom)).bodyAttributes(from: parent.style)
            // Storage-level edits bypass `textViewDidChange`, so do its work here, scoped to the
            // paragraphs the replacement touched.
            let recolour = NSRange(location: change.range.location, length: (change.replacement as NSString).length)
            highlighter(for: textView).apply(to: textView.textStorage, editedRange: recolour)
            tracker.didHighlight(text: textView.text, style: parent.style)
            parent.text = textView.text
            parent.selection = edit.selection
            tracker.lastReportedSelection = edit.selection
            scrollCaretToVisible(in: textView, animated: false)
            container?.refreshOverlays()
            return false
        }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            let range = textView.selectedRange
            let reported = DevNotesCore.TextSelection(location: range.location, length: range.length)
            tracker.lastReportedSelection = reported
            parent.selection = reported
            // Don't re-apply attributes while the system is mid-composition (dictation / IME marked
            // text). Rewriting the storage under a live dictation session both jumped the view and
            // duplicated spaces ("extra spaces after voice-to-text"); defer the colour pass until
            // composition commits and this fires again with no marked range.
            guard textView.markedTextRange == nil else {
                // Mid-composition: defer colouring until commit, and force that commit to re-colour
                // in full (the small pending range no longer maps onto the finished text).
                pendingEditRange = nil
                container?.refreshOverlays()
                return
            }
            // Re-colour only the paragraph(s) this edit touched (see `MarkdownHighlighter.apply`).
            // Colouring the whole note on every keystroke re-laid the entire TextKit 2 viewport and,
            // past ~500 words, left freshly-typed glyphs unrendered until a relayout — the "typed
            // text disappears until Return" report. Pin the scroll offset across the pass so typing
            // never moves the view out from under the caret.
            let editedRange = pendingEditRange
            pendingEditRange = nil
            let offset = textView.contentOffset
            highlighter(for: textView).apply(to: textView.textStorage, editedRange: editedRange)
            tracker.didHighlight(text: textView.text, style: parent.style)
            restyleRules(in: textView)
            if textView.contentOffset != offset {
                textView.setContentOffset(offset, animated: false)
            }
            container?.refreshOverlays()
        }

        /// The syntax pass for the current settings and caret.
        @MainActor
        func highlighter(for textView: UITextView) -> MarkdownHighlighter {
            MarkdownHighlighter(
                style: parent.style,
                palette: parent.palette,
                zoom: CGFloat(parent.zoom),
                caret: textView.selectedRange.location
            )
        }

        /// Shows a horizontal rule's dashes when the caret arrives on its line and hides them again
        /// when it leaves. Does nothing for every other caret move.
        @MainActor
        private func restyleRules(in textView: UITextView) {
            // Mid-edit the storage and selection can disagree; `textViewDidChange` finishes the job.
            guard pendingEditRange == nil, textView.markedTextRange == nil else { return }
            let highlighter = highlighter(for: textView)
            let ranges = highlighter.rulesToRestyle(in: textView.textStorage)
            guard ranges.isEmpty == false else { return }
            let offset = textView.contentOffset
            for range in ranges { highlighter.apply(to: textView.textStorage, editedRange: range) }
            if textView.contentOffset != offset {
                textView.setContentOffset(offset, animated: false)
            }
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            let range = textView.selectedRange
            let reported = DevNotesCore.TextSelection(location: range.location, length: range.length)
            tracker.lastReportedSelection = reported
            parent.selection = reported
            restyleRules(in: textView)
            // Move the current-line band to the caret's new line.
            container?.refreshOverlays()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            container?.refreshOverlays()
        }
    }
}

/// Hosts the editor's `UITextView` and an optional line-number gutter drawn to its left. The
/// gutter is a non-scrolling overlay that reads the text view's live layout + scroll offset, so it
/// stays aligned as the user types and scrolls.
#endif
