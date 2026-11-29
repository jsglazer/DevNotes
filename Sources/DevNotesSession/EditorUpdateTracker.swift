import DevNotesCore
import Foundation

/// Remembers the last value of something the SwiftUI update pass pushes into the native text view,
/// so the view does the work only when the value actually changed.
public struct ChangeTracker<Value: Equatable> {
    private var last: Value?
    private var hasValue = false

    public init() {}

    /// True when `value` differs from the last one seen (always true the first time); records it.
    public mutating func changed(_ value: Value) -> Bool {
        defer { last = value; hasValue = true }
        return hasValue == false || last != value
    }
}

/// The change-tracking state shared by the macOS (`NSTextView`) and iOS (`UITextView`) editor
/// coordinators. Both used to carry their own copy of these counters and guards, so a fix such as
/// the stale-selection guard had to be made twice; now both call this one, and it's tested.
public struct EditorUpdateTracker {
    /// The text/style the highlighter last ran over, so the update pass can skip re-highlighting
    /// content the delegate callbacks already styled.
    private var highlightedText: String?
    private var highlightedStyle: StyleSheet?

    private var focus = ChangeTracker<Int>()
    private var undo = ChangeTracker<Int>()
    private var scroll = ChangeTracker<Int>()
    private var loadGeneration = ChangeTracker<Int>()
    private var zoom = ChangeTracker<Double>()

    /// The selection the view itself last reported through its delegate callbacks, so the update
    /// pass can tell a stale binding echo from a real model-driven selection change and never snap
    /// the caret backwards mid-typing.
    public var lastReportedSelection: TextSelection?

    public init() {
        // The model's request counters start at 0; seed them so the first pass isn't a "request".
        _ = focus.changed(0)
        _ = undo.changed(0)
        _ = scroll.changed(0)
        _ = loadGeneration.changed(0)
    }

    public func needsHighlight(text: String, style: StyleSheet) -> Bool {
        highlightedText != text || highlightedStyle != style
    }

    public mutating func didHighlight(text: String, style: StyleSheet) {
        highlightedText = text
        highlightedStyle = style
    }

    /// Forces the next update pass to re-run the syntax highlighter.
    public mutating func invalidateHighlight() {
        highlightedText = nil
        highlightedStyle = nil
    }

    /// Each "request" is a counter the model bumps; true once per bump.
    public mutating func focusRequestChanged(_ value: Int) -> Bool { focus.changed(value) }
    public mutating func undoRequestChanged(_ value: Int) -> Bool { undo.changed(value) }
    public mutating func scrollRequestChanged(_ value: Int) -> Bool { scroll.changed(value) }
    /// True when the text was just replaced wholesale (a note opened) rather than edited in place.
    /// Consume it on every pass, so a load that left the text unchanged can't make a later, genuine
    /// edit look like a note switch.
    public mutating func loadGenerationChanged(_ value: Int) -> Bool { loadGeneration.changed(value) }
    public mutating func zoomChanged(_ value: Double) -> Bool { zoom.changed(value) }

    /// The selection the update pass should push into the view, or nil to leave the view's own.
    /// Only a selection the view didn't itself report (an outline command, find/replace, opening a
    /// note) is applied: re-applying the binding's stale echo of a fast typist's caret snapped it
    /// backwards — the "screen randomly jumps while typing" report.
    public func selectionToApply(model: TextSelection, view: NSRange, textLength: Int) -> NSRange? {
        let desired = NSRange(location: model.location, length: model.length)
        guard view != desired, model != lastReportedSelection, NSMaxRange(desired) <= textLength else { return nil }
        return desired
    }
}
