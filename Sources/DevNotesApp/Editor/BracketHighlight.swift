import DevNotesCore
import Foundation

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Where to paint the highlight behind the bracket pair touching the caret. It is drawn, not set as
/// a text attribute, so moving the caret never re-lays the text or clashes with the
/// `.backgroundColor` that Find and Highlight Similar own.
@MainActor
enum BracketHighlight {
    /// The pair's two rectangles in text-container coordinates. Brackets outside the laid-out
    /// viewport are skipped rather than forcing layout.
    static func rects(text: String, selection: NSRange, layoutManager: NSTextLayoutManager) -> [CGRect] {
        guard let pair = BracketMatcher.pair(touching: selection, in: text as NSString),
              let contentManager = layoutManager.textContentManager,
              let viewport = layoutManager.textViewportLayoutController.viewportRange else { return [] }
        let documentStart = contentManager.documentRange.location
        var rects: [CGRect] = []
        for offset in [pair.open, pair.close] {
            guard let start = contentManager.location(documentStart, offsetBy: offset),
                  let end = contentManager.location(start, offsetBy: 1),
                  let range = NSTextRange(location: start, end: end),
                  viewport.contains(range) else { continue }
            layoutManager.enumerateTextSegments(in: range, type: .standard, options: .rangeNotRequired) { _, frame, _, _ in
                rects.append(frame)
                return true
            }
        }
        return rects
    }
}
