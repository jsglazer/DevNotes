import DevNotesCore
import DevStyleKit
import SwiftUI

/// Choosing the DevStyle profile, the same way as every DevStyle app (DevStyleKit 1.0.5, DevTex
/// 1.0.10): Settings ▸ Style picks one light and one dark profile, View ▸ Style Profile lists every
/// profile in one list and shows the picked one in both light and dark mode, and the window takes
/// the shown profile's appearance. While "Follow shared style" is on (macOS, App Group folder) a
/// choice changes the style for every app that follows it; otherwise only DevNotes' own pair. The
/// preference is per device (`DSAppPreference` in UserDefaults), not synced through iCloud.
extension AppModel {
    /// True where there is a shared DevStyle folder to follow (macOS with the App Group).
    var canShareStyle: Bool { style.canShare }

    /// True while DevNotes follows the shared style.
    var followsSharedStyle: Bool { style.followsShared }

    /// The profile id chosen for an appearance's slot.
    func styleProfileID(for appearance: DSAppearance) -> String {
        DSSelection.resolve(style.config, style.preference, appearance)
    }

    /// Turn "Follow shared style" on or off. Turning it off keeps the profiles that are showing.
    func setFollowsSharedStyle(_ on: Bool) {
        style.setFollowsShared(on)
    }

    /// Choose a profile for one or both appearances (nil keeps that appearance's current profile).
    func chooseStyleProfiles(light: String? = nil, dark: String? = nil) throws {
        try style.chooseProfiles(light: light, dark: dark)
    }

    /// View ▸ Style Profile: show one profile in both light and dark mode.
    func chooseStyleProfile(_ id: String) throws {
        try style.chooseProfile(id)
    }

    /// The window appearance: the Theme setting's, unless the profile showing is of the other
    /// appearance (e.g. a dark profile picked in View ▸ Style Profile while Theme is Light).
    var windowColorScheme: ColorScheme? {
        style.windowAppearance(requested: theme.dsAppearance)?.colorScheme
    }
}

extension AppTheme {
    /// The DevStyle slot this setting asks for (nil = follow the system).
    var dsAppearance: DSAppearance? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
