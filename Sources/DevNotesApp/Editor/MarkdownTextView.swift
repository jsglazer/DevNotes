import DevNotesCore
import DevNotesSession
import SwiftUI

/// A native **TextKit 2** editing surface (NOT a WebView) — required for launch speed and for
/// the cursor/selection control the outline operations depend on. It binds two-way to the
/// editor's `text` and `selection`, applies the sanitised `StyleSheet` (plus live Markdown syntax
/// coloring) to the text container, continues list markers on Return, and honours the View-menu
/// preferences for soft-wrapping and the line-number gutter.
struct MarkdownTextView: View {
    @Binding var text: String
    @Binding var selection: DevNotesCore.TextSelection
    var style: StyleSheet
    /// The active DevStyle theme's editor colours and body font (resolved for light/dark by the
    /// caller). The custom style box (`style`) still wins for every token it sets.
    var palette: EditorPalette = .builtin(dark: false)
    var wrapText: Bool = true
    var showLineNumbers: Bool = false
    var spellCheck: Bool = true
    /// Text-zoom multiplier (⌘+/⌘-) applied to the note's fonts.
    var zoom: Double = 1
    /// Background band painted behind the caret's line, or nil when the current-line highlight is
    /// off. Already resolved for the active light/dark theme by the model.
    var currentLineHighlight: PlatformColor?
    /// Extra scrollable space kept below the last line (points), so the caret never sits against
    /// the bottom edge and the final lines can scroll up into view.
    var bottomPadding: Double = 0
    /// Find/Replace overlay: every match range (highlighted faintly) and the current one
    /// (highlighted strongly). macOS only; empty/nil elsewhere.
    var searchMatches: [DevNotesCore.TextSelection] = []
    var currentMatch: DevNotesCore.TextSelection?
    /// Every occurrence of the current selection's text, painted with `similarHighlightColor`
    /// when the "Highlight Similar" toolbar button is active. Independent of Find's matches.
    var similarMatches: [DevNotesCore.TextSelection] = []
    var similarHighlightColor: PlatformColor?
    /// Bumped by the model to ask the editor to take keyboard focus (new/opened note).
    var focusRequest = 0
    /// Bumped by the model to perform one undo step on the native undo manager (the mobile
    /// toolbar's Undo button has no other path to the text view's undo stack).
    var undoRequest = 0
    /// Bumped by the model to scroll the caret/selection into view without a full note reload
    /// (jumping to a search result or outline heading within the already-open note).
    var scrollRequest = 0
    /// Bumped by the model every time the text was replaced wholesale (opening/switching notes),
    /// as opposed to an in-place edit — tells the editor surface when to reset the undo stack
    /// instead of registering the change as an undoable edit.
    var loadGeneration = 0
    /// When true, a long press (click-and-hold on the Mac) on a URL opens it in the browser — the
    /// editable text view has no clickable/tappable links otherwise.
    var openLinksOnLongPress = false
    /// Resolves a pressed key chord to a keymap action; returns true when handled so the editor
    /// consumes the event. Provided by the shell (macOS only); iOS ignores it.
    var onKeyChord: (@MainActor (DevNotesCore.KeyChord) -> Bool)?

    var body: some View {
        MarkdownTextViewRepresentable(
            text: $text,
            selection: $selection,
            style: style,
            palette: palette,
            wrapText: wrapText,
            showLineNumbers: showLineNumbers,
            spellCheck: spellCheck,
            zoom: zoom,
            currentLineHighlight: currentLineHighlight,
            bottomPadding: bottomPadding,
            searchMatches: searchMatches,
            currentMatch: currentMatch,
            similarMatches: similarMatches,
            similarHighlightColor: similarHighlightColor,
            focusRequest: focusRequest,
            undoRequest: undoRequest,
            scrollRequest: scrollRequest,
            loadGeneration: loadGeneration,
            openLinksOnLongPress: openLinksOnLongPress,
            onKeyChord: onKeyChord
        )
    }
}
