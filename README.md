# DevNotes

[![GitHub release](https://img.shields.io/github/v/release/jsglazer/DevNotes?logo=github)](https://github.com/jsglazer/DevNotes/releases) [![License](https://img.shields.io/badge/License-MIT-blue.svg)](https://github.com/jsglazer/DevNotes/blob/main/LICENSE) [![Made with Claude](https://img.shields.io/badge/Made_with-Claude-D97756?logo=anthropic)](https://claude.ai) [![CI](https://github.com/jsglazer/DevNotes/actions/workflows/ci.yml/badge.svg)](https://github.com/jsglazer/DevNotes/actions/workflows/ci.yml) [![CodeQL](https://github.com/jsglazer/DevNotes/actions/workflows/codeql.yml/badge.svg)](https://github.com/jsglazer/DevNotes/actions/workflows/codeql.yml) [![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/jsglazer/DevNotes/badge)](https://securityscorecards.dev/viewer/?uri=github.com/jsglazer/DevNotes) [![Swift 6.0](https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white)](https://swift.org) [![Gemini Flash Antigravity](https://img.shields.io/badge/Gemini%20Flash-Antigravity-4f86f7?logo=google-gemini&logoColor=white)](https://github.com/google-gemini)

DevNotes is an ultra-fast, lightweight, offline-first Markdown editor for macOS and iOS visually inspired by the early Drafts app. It takes its colours and fonts from [DevStyle](https://github.com/jsglazer/devstyle), the style system shared by all my apps, so one style choice restyles every app at once. It has a collapsible file list, regex-supported search, an in-editor find & replace bar, outline editing tools, and real-time iCloud Drive synchronization with visual conflict resolution.

## Features

- **Shared Style Profiles (DevStyle):** The editor, sidebar, bars and merge view take their colours and fonts from a DevStyle profile: Default, Paper, High Contrast or Solarized, each Light and Dark, or one you make. See [Style Profiles](#style-profiles-devstyle) below.
- **Ultra-Fast Launch:** Boots to interactive state in under 1 second on Apple Silicon.
- **Collapsible Sidebar:** Toggle the note list (each row shows the note's name only, in a slightly larger bold font) using `Cmd-B` (also under the **View** menu). The list is ordered by modification date, with pinned notes hoisted to the top. **Reading a note never re-orders the list** — only a real edit moves a note, so browsing around doesn't shuffle what's under your cursor.
- **Opens Where You Left Off:** On launch DevNotes selects the note at the top of the (pin-first) list — or a **specific note you choose** in Settings ▸ On Open, which falls back to the top of the list if that note is later deleted — gives the editor keyboard focus so you can type immediately, and places the caret at the **first line**, **last line**, or **where you left off** (the note's last caret position, remembered per note — your choice in Settings). The editor scrolls to wherever the caret lands, on both platforms.
- **Search Jumps to the Line:** With a search query active, opening a note from the filtered list lands directly on the **first matching line** (match selected and scrolled into view) instead of the top of the note.
- **Heading Outline Panel:** Toggle a collapsible table of contents below the file list (sidebar toolbar button) built from the open note's `#`–`######` headings, nested by level. Click a heading to jump the caret straight to that line; click its chevron to collapse or expand just that branch.
- **Pin & Re-order Notes:** Right-click any note to **Pin to Top** or **Delete** it (deletes are recoverable: the file goes to the system **Trash** on macOS, or to a hidden **.Recently Deleted** folder in the notes folder on iOS, kept for 30 days). Pinned notes float above the date-sorted list and can be **dragged into any order**, and your pins **sync across devices** through iCloud key-value storage — pin on the Mac and it shows pinned on iPhone/iPad. A pin is dropped only when its note is really gone, never because a new device hasn't downloaded the notes yet.
- **Live Markdown Syntax Coloring:** Markdown markers are colored in place as you type — heading lines take a colour per level, markers and text alike (from the profile's `syn-heading-1` … `syn-heading-6`; the Default profile keeps DevNotes' red, orange, yellow, green rainbow), list markers, inline `` `code` `` in monospace, **bold**/*italic* delimiters highlighted, plus blockquotes and links — layered over your custom editor style without any WebView.
- **Line Numbers Everywhere:** A **line-number gutter** on both macOS and iOS. Toggle it (and **Wrap Text**) from the **View** menu on macOS or from **Settings** on iOS. The gutter — like the current-line band and rule overlays — draws against only the visible portion of the note, so it stays smooth (and never disturbs the text) even on long documents.
- **Auto-Continuing Lists:** Press **Return** in a bullet, numbered item, or task and the next line continues the list automatically; a task (`- [ ]` or `- [x]`) continues as a new unticked `- [ ]`. Pressing Return on an empty item exits the list. Continuations are applied as a minimal in-place edit, so Return never resets the layout or jolts the scroll position.
- **Subtree Indenting:** Indenting a bullet with the caret on its line carries its nested children along — the whole sub-list shifts one level instead of orphaning the items beneath it.
- **Hanging List Indents:** When a bullet or numbered item wraps onto a second line, the continuation lines tuck under the item's text (past the marker) instead of falling back to the left margin, so long list items stay visually aligned.
- **Real Horizontal Rules:** A Markdown thematic break (`---`, `***`, or `___`) is drawn as an actual full-width rule line across the editor on both macOS and iOS. Put the caret on that line and the characters show in place of the rule, ready to edit.
- **Bracket Highlighting:** With the caret next to a `( )`, `[ ]` or `{ }`, that bracket and its partner are highlighted together. An opening bracket that is never closed on its line turns red (the profile's error colour) with a thick underline, wherever the caret is; a stray closer, as in `1)` or `:)`, is left alone. Pairs are matched within a line of the note, so one forgotten bracket never affects the rest of it.
- **Current-Line Highlight:** Optionally paint a background band behind the line the caret is on. Turn it on in **Settings**. The band uses the style profile's current-line colour; you can pick your own **separate colour for light and dark themes**, and **Use profile colour** goes back to the profile's.
- **Text Zoom:** Scale the editor content area (the note text) up or down with **⌘+ / ⌘- / ⌘0** on macOS, a **Settings** stepper, or the **zoom in/out buttons on the iOS toolbar**. The file list, window chrome, and toolbars stay at their native size.
- **Insert Date & Time:** Press **⌃⌥D** (or tap the **date/time button on the iOS toolbar**) to drop the current date and time at the caret. The format is a configurable `DateFormatter` pattern in **Settings** (default `yyyyMMdd-HHmmss`, e.g. `20260707-143022`).
- **One-Tap Backup:** **Settings ▸ Backup ▸ Create Backup** zips every note and exports it through the system save dialog (a save panel on macOS, Files on iOS) as `DevNotes-Backup-YYYYMMDD-HHMMSS.zip`. The archive **unzips to a folder of the same name**, and each note inside is filed under its **title** rather than the UUID it's stored as on disk — so a backup is readable without opening a single file. A `_manifest.txt` at the archive root maps every archived file back to its original on-disk name, which is what you'd restore it as to keep its pins, caret position, and open-on-launch setting. Notes sharing a title are numbered rather than overwritten. If a backup can't be built or written, DevNotes says why in an alert rather than failing quietly.
- **No Empty Files:** A note you empty out is deleted when you **move to another note** (recoverably, as above), never while you're still in it — so select-all, delete, then paste keeps the same note.
- **View Menu Controls:** Toggle **Wrap Text**, the **line-number gutter**, and **Check Spelling While Typing**, and switch between **System / Light / Dark** themes.
- **Configurable Keyboard Shortcuts:** Every editor and navigation action is bound through a user-editable `keymap.json` — because the Mac app is sandboxed, it lives in the app's container at `~/Library/Containers/com.jsglazer.DevNotes/Data/.config/devnotes/keymap.json`, and Settings → Keyboard Shortcuts shows the exact path (created on first launch, pre-filled with every bindable action so the file itself is the catalog). Defaults follow standard-macOS conventions — indent/outdent with **Tab / Shift-Tab**, move a line with **⌃⌥↑ / ⌃⌥↓**, jump notes with **⌥⌘↑ / ⌥⌘↓**, select to the top/bottom of a note with **⇧⌘↑ / ⇧⌘↓**, insert the date & time with **⌃⌥D**, and toggle wrap (**⇧⌘W**) and line numbers (**⇧⌘N**). **Settings → Keyboard Shortcuts** shows the full list and flags any bad edits.
- **Basic Spell Checking:** Continuous, in-line spell checking (red underlines) — on by default and toggleable from the **View** menu or **Settings**. It never rewrites your text: automatic correction, text substitutions, grammar checking, and **smart-dash / smart-quote substitution** all stay off, so code and identifiers are left alone and typed Markdown matches its source — a typed `--` stays two hyphens (so `---` forms a real horizontal rule) and straight quotes never turn curly.
- **Word & Line Count:** A status bar pinned along the bottom of the editor shows a live **word count** and **line count** for the open note on its left side, updating as you type — on both macOS and iOS.
- **Follows the Caret:** The editor auto-scrolls to keep the cursor in view, so text typed at the bottom of the window is never clipped. Re-coloring is **incremental** — only the edited line is re-highlighted, so even long notes never blank out or drop keystrokes while typing — and both the syntax pass and the editor decorations are scoped to the visible viewport, so the view never jumps or jitters under your hands. Whenever the editor moves the view itself — pinning your position across a re-colour, or following the caret — it re-lays that viewport in the same pass, so a long note never shows a blank band waiting for the next scroll to fill it in. On iOS the editor **insets and scrolls itself clear of the on-screen keyboard** — re-measuring the overlap as the layout changes, so the inset always matches the actual keyboard coverage — and a configurable **bottom padding** (Settings, default 120pt) keeps scroll-past-end room so the caret on the last line never sits against the edge.
- **Export & Print:** From the **File** menu, export the open note as **Markdown** or **plain text**, **Save as PDF** (rendered with your editor styling), or **Create Backup…** to zip every note — the same backup this menu item and **Settings ▸ Backup** both build and save.
- **Regex Search:** Advanced search over the note list supporting regular expressions, whole-word filtering, and case-sensitivity. With a query active, each matching note appears as a **bold file name** with every occurrence listed below it — line number plus a snippet of the surrounding text — so you can jump straight to the exact line instead of just opening the note. A clear (**×**) button appears at the right edge of the search field whenever it has text — click it to clear the query and return to the full file list.
- **In-Editor Find & Replace (macOS):** A Sublime-style find/replace bar over the open note — press **⌘F** to find or **⌘⌥F** to find and replace. It carries the same **regex**, **whole-word**, and **case-sensitive** toggles, walks matches with **⌘G / ⇧⌘G** (with a live "N of M" counter), highlights every match in the editor (the current one emphasized), and offers **Replace** and **Replace All** (regex mode expands `$1`-style capture-group references in the replacement).
- **Outline Editing Tools:** Built-in actions to toggle bullets and numbered lists (with continuous auto-formatting), indent and outdent lines, increment/decrement headings, and move lines up or down.
- **Ordered Lists Re-Number Themselves:** Moving a line, indenting or outdenting it, or pressing Return in the middle of a numbered list re-sequences the markers, so the list keeps reading `1. 2. 3.` instead of falling out of order. A newly nested item starts again at `1.` and the list it left closes the gap. Only the list you actually disturbed is rewritten; nested sub-lists number independently of their parent, a list that deliberately starts at `5.` keeps its start value, and the lazy all-`1.` Markdown style is left exactly as you wrote it.
- **Legal Numbering:** Type a marker like `1.1 ` or `1.1.1 ` (a trailing dot is optional) and Return, Tab, Shift-Tab and line moves keep the numbers in sequence: indenting `1.2` under `1.1` makes it `1.1.1`. Once a list uses legal numbers, newly nested items are legal too; plain lists stay plain.
- **Highlight Similar:** A toolbar toggle highlights every occurrence of the currently selected text across the open note (case-insensitive), updating live as the selection changes. The highlight uses the style profile's colour, or your own **separate colour for light and dark themes** set in **Settings**.
- **iPhone-Ready Editing:** A bold note-title bar (showing the note's **file name** in small text beside the title, when that name is meaningful) above an always-visible top bar (with roomier, ~20%-larger controls), the **outline formatting tools pinned on-screen** rather than hidden behind a sheet — the row scrolls sideways and adds **Undo**, **Insert Date & Time**, and **zoom in/out** buttons — a dedicated key to dismiss the keyboard, and note-list/settings sheets tuned for a phone-sized layout.
- **iPad Split-View Sidebar:** iPad gets the same collapsible `NavigationSplitView` sidebar as macOS — file list, search, and the heading outline panel all live in a persistent column beside the editor, toggled with a sidebar button in the toolbar — instead of iPhone's popup sheet. iPhone keeps the single-pane, sheet-based layout that fits its screen.
- **Toolbar Tooltips:** Every button on the outline toolbar, the sidebar toolbar, and the top bar shows its name on hover (macOS pointer, or iPadOS with a trackpad/mouse) via the standard `.help()` tooltip.
- **Long-Press to Open Links:** Press and hold any URL in a note to open it in your browser — a long press on iOS, a click-and-hold on macOS — on bare URLs and the address part of `[text](url)` links alike. Toggleable in **Settings** on both platforms (on by default). A plain click still places the caret and dragging still selects, so the gesture never gets in the way of editing.
- **iCloud Drive Sync:** Automatic background synchronization through iCloud Drive (notes) and iCloud key-value storage (pins and settings), with offline storage support (degrades gracefully to local storage if iCloud is unavailable). A metadata-query monitor spots remote edits the moment iCloud learns about them and starts downloading immediately — no waiting for the system to materialize files on its own — and local edits are saved (and begin uploading) within 400ms of a typing pause.
- **Edits Are Never Lost or Overwritten:** Switching notes always saves the note you're leaving into its own file first, and an edit still waiting to be saved is written when the app goes to the background or before the Mac app quits. Every read and write goes through file coordination, and each save checks that the file still holds what you started from: if another device changed it in between, the merge sheet opens instead of your save overwriting theirs. If a save, delete, export, backup or merge fails, an alert tells you why.
- **Live External-Change Detection:** DevNotes watches its notes folder, so edits arriving from iCloud or another device refresh the list — and reload the open note when you have no unsaved edits — without you having to switch notes first.
- **Visual Conflict Merge:** Resolve sync conflicts using a side-by-side view on macOS and an inline view on iOS. The header shows the note's full on-disk path plus each side's originating device (**Mine** / **Theirs**), so it's clear exactly which file and which device is involved. With three or more devices, every conflicting version is shown in turn, oldest first, each merged onto the previous result, and the sheet says how many are still waiting. Your choice is saved first; only then is that version cleared on disk, so a failed save never loses a side and a cleared conflict can't resurface after a relaunch. Conflicts are re-checked whenever the notes folder changes, not only at launch.
- **File Name in the Title:** A note's on-disk file name is shown alongside its title — as the **window subtitle** on macOS and in small text next to the title on iOS — but only when the name says something. Notes DevNotes creates are named after a UUID, so those show just the title (e.g. "Inbox"); a file you named yourself, such as `Inbox.md` dropped in via iCloud, still shows its name.
- **Version Indicator:** The current app version is shown in small text in the **lower-right corner of the status bar** on both macOS and iOS.
- **Settings Follow You Across Devices:** Your **Editor Style** token sheet, theme, your own current-line and Highlight Similar colours, Insert Date & Time format, and On-Open jump all sync between Mac and iPhone/iPad through iCloud key-value storage — style the editor once and it looks the same everywhere, live (changes land while both apps are open, and on returning to the foreground). Genuinely device-specific preferences stay local: text zoom, wrap, line numbers, spell check, bottom padding, the open-on-launch note, and the style profile choice (iOS has no shared style folder).
- **Settings Conflicts Are Yours to Settle:** Each device stamps its settings with when they changed, so DevNotes can tell a change that genuinely arrived from another device from one of your own. If only one side changed, it's applied silently. If **both** devices changed their settings since they last agreed, DevNotes asks — a **Settings Differ Between Devices** alert naming what disagrees and which device the other copy came from, with **Use iCloud Settings**, **Keep This Device's**, or **Later**. Whichever you keep is published as the winner, so your other devices settle without asking you again.
- **Sanitized Custom CSS Styling:** Apply custom formatting to the editor text area via a safe, parsed set of CSS-like properties applied to the native TextKit 2 renderer.

## Architecture

The project is structured as a Swift Package with three primary targets to enforce strict division of concerns:

1. **`DevNotesCore`:** A pure, platform-independent library containing all core domain logic. It has zero dependencies on AppKit, UIKit, SwiftUI, CloudKit, or file/network I/O, allowing for a fully deterministic and headless test suite.
   - **`Outline`:** Handles outline command applications (bullet/number toggling, indenting, moving lines, heading levels, and list continuations).
   - **`Diff` & `Merge`:** Implements Longest Common Subsequence (LCS) diffing, 3-way merge logic, and side-by-side/inline highlight generation.
   - **`Search`:** Evaluates regex, case sensitivity, and whole-word matching logic, and performs single/all match replacement (with capture-group templating) for the in-editor find & replace.
   - **`Style`:** Parses and sanitizes custom stylesheet configurations against a strict blocklist/allowlist.
   - **`Keymap`:** Defines the closed catalog of bindable actions, parses/serializes key chords, and merges a user's `keymap.json` over the built-in defaults (with duplicate/parse warnings) — all pure and headless-tested.
   - **`Model` & `Repository`:** Handles entities like `Note` and `Conflict` along with the in-memory fake repositories for testing.

2. **`DevNotesSession`:** The note data path, in Foundation only (no AppKit, UIKit or SwiftUI), so it has its own test suite (`DevNotesSessionTests`).
   - **`NoteSession`:** which note is open, the debounced save, external changes and conflicts. A note switch loads first and swaps the editor only if it's still the latest request; unsaved edits are tracked per note; saves are guarded against the body last loaded.
   - **`FileNoteStore`:** one `.md` file per note under the iCloud ubiquity folder, with every read and write through `NSFileCoordinator`, recoverable deletes, and `NSFileVersion` conflict capture.
   - **`FileVersionSyncService`:** scans for the conflict versions iCloud recorded and clears each once it's merged. There is no CloudKit record sync.
   - **`EditorViewModel`**, **`BackupBuilder`** (builds the backup zip off the main thread) and **`EditorUpdateTracker`** (change tracking shared by the macOS and iOS editors).

3. **`DevNotesApp`:** The SwiftUI shell targets macOS and iOS, linking `DevNotesCore` and `DevNotesSession` and implementing native platform controls.
   - **`App`:** `AppModel` holds preferences and their iCloud mirror, pins, Find/Replace and zoom, and forwards the note data path to `NoteSession`.
   - **`Editor`:** Builds a native TextKit 2 `NSTextView` / `UITextView` wrapper, avoiding WebViews for extreme efficiency, with a `MarkdownHighlighter` that colors syntax in place and Return routed through the pure outline engine for list continuation. On macOS an `EditorTextView` subclass resolves each key press against the loaded keymap (`DevNotesCore/Keymap`) before the field editor's defaults, so Tab-to-indent and the other bindings run through the same pure engine.
   - **`Sync`:** `UbiquityDownloadMonitor`, an `NSMetadataQuery` watcher that eagerly downloads remote iCloud changes as soon as their metadata arrives, and `PreferenceSync` for the key-value store.

## Where Your Notes Live (iCloud Sync)

DevNotes stores each note as a single Markdown (`.md`) file inside its **own app-specific iCloud container** (`iCloud.com.jsglazer.DevNotes`), not in the general iCloud Drive folder. On macOS that path is:

```
~/Library/Mobile Documents/iCloud~com~jsglazer~DevNotes/Documents/
```

iCloud syncs those files between every signed-in device automatically (file-level ubiquitous sync); a metadata-query monitor accelerates that by triggering downloads of remote changes as soon as they become visible, and `FileVersionSyncService` sits on top only for conflict detection. If iCloud is unavailable the app falls back to `~/Library/Application Support/DevNotes/` and keeps working offline, syncing when the connection returns.

**Why don't I see a `DevNotes` folder in iCloud Drive / Finder?** Two reasons, both expected:

1. The container directory is created **lazily the first time the signed app launches** while you're signed into iCloud — it won't exist before then.
2. An app's iCloud container is **hidden from the Finder iCloud Drive UI by default**. Surfacing it as a browsable folder requires declaring `NSUbiquitousContainers` with `NSUbiquitousContainerIsDocumentScopePublic = true` in the app's `Info.plist`. DevNotes doesn't do this — sync still works exactly the same; the files simply live under the app-specific Mobile Documents path above (which you can still open directly in Finder with **Go → Go to Folder…**) rather than appearing in the iCloud Drive sidebar.

## Getting Started

### Prerequisites

- Swift 6.0 / Xcode 15+ (Xcode 26.6 / Swift 6.3.3 recommended)
- macOS 14.0+ / iOS 17.0+
- XcodeGen (optional, for regenerating the Xcode project file)

### Generating the Xcode Project

An Xcode wrapper is required to build the app with iCloud entitlements and signing. You can generate or regenerate the project file using XcodeGen:

```bash
xcodegen generate
```

This reads the `project.yml` configuration and creates `DevNotes.xcodeproj`.

### Building and Running

You can build the project from the terminal via Swift Package Manager:

```bash
# Build the package
swift build

# Run unit, session and performance tests
swift test
```

For full App Store packaging, signing, and iCloud capability support, open `DevNotes.xcodeproj` in Xcode, select your Apple Developer Team ID in the signing settings, and build the target.

## Style Profiles (DevStyle)

DevNotes uses [DevStyle](https://github.com/jsglazer/devstyle) profiles: plain `.css` files of `--ds-*` tokens in light/dark pairs, shared by all my apps (DevNotes, devtex, and the rest). DevNotes reads only the typed token values (colours, sizes, font lists) through the `DevStyleKit` package. No CSS ever reaches the text view, so the sanitized-style rule below still holds.

- **Shared folder (macOS):** `~/Library/Group Containers/PWGXN26URQ.com.jsglazer.devstyle/DevStyle/`, holding `devstyle.json` (the light and dark profile every app follows) and `profiles/<id>.css`. DevNotes reaches it through the App Group `PWGXN26URQ.com.jsglazer.devstyle`. The first app to start installs the built-in profiles there. Edited files are never overwritten.
- **Settings ▸ General ▸ Style:** with **Follow shared style** on (the default), the Light and Dark profile pickers change the style for every app that follows it. Turn it off to give DevNotes its own pair without touching other apps. Problems with a profile, such as a bad value or a missing file, are listed in that section.
- **View ▸ Style Profile** lists every profile, light and dark together in one list sorted by name, plus any custom profiles in the shared folder, with a check mark on the one showing. Picking one shows it in both light and dark mode, the same as in devtex. To switch between two profiles with the appearance again, pick a light and a dark profile in Settings.
- **Theme** (System / Light / Dark) still decides which slot shows. DevStyle then supplies that slot's profile, and the window takes the profile's own appearance, so a dark profile picked from the menu gets a dark window even with Theme set to Light.
- **Changes from other apps apply live:** pick Solarized in devtex and DevNotes follows within a moment. Your caret, scroll position and undo history are kept.
- **What the profile styles:** the editor background, text, caret, selection, current line, Highlight Similar, find matches, matching and unclosed brackets, line-number gutter, the per-level heading colours and other Markdown colours, the editor font, size and line height, and the sidebar, outline, bars, status bar and merge view. Native menus, the title bar and standard controls stay system-styled.
- **iOS** has no shared folder (an iOS App Group must start with `group.`), so it shows the two pickers over DevStyle's built-in profiles.
- **Your own changes stay on top:** any token you set in the **Editor Style** box below, and any current-line or Highlight Similar colour you pick, wins over the profile in DevNotes only.
- **Upgrading from 1.0.32:** colour pickers still at the old defaults are cleared so the profile's colours show. A style box that only restated the old Menlo 14 defaults is cleared too. Anything you chose yourself is kept.

To make your own profile, add `profiles/<id>.css` to the shared folder. The [devstyle README](https://github.com/jsglazer/devstyle) lists every token.

## Editor Style: How To Use It

The **Editor Style** box in Settings lets you change the writing area on top of the style profile, in DevNotes only, without touching a config file — and without the risk of real CSS. You write one `token: value` declaration per line (semicolons also work as separators). Only the tokens in the catalog below are honoured; **anything else is quietly ignored and never executed** — this is a sanitized token set applied to the native TextKit 2 renderer, not a stylesheet run in a WebView.

**How to apply a style:**

1. Open **DevNotes → Settings** (`Cmd-,`) and select the **Editor Style** tab. (Settings is organized into three tabs — **General**, **Keyboard Shortcuts**, and **Editor Style** — so each pane fits without scrolling or clipping.)
2. Type or paste declarations into the outlined **Editor Style** box, or click **Insert Example** to drop in a starter stylesheet.
3. Changes apply live as you type. Any line DevNotes couldn't use is listed in orange with the reason (e.g. `unknown token`, `invalid value`), so you always know what was skipped.

A **DevNotes on GitHub** link sits at the top of Settings and again just above the Editor Style example, so the full token catalog below is always one click away from the box you're typing in.

### Examples

**Minimal — bump the size and soften the text color:**

```css
font-size: 16
text-color: #d0d0d0
```

**Comfortable reading — larger type with generous spacing:**

```css
font-family: "SF Pro Text"
font-size: 17
line-spacing: 6
paragraph-spacing: 14
heading-color: #3b82f6
```

**Dracula-inspired dark theme:**

```css
font-family: "Courier New"
font-size: 15px
font-weight: regular
text-color: #f8f8f2
background-color: #282a36
accent-color: #bd93f9
line-spacing: 6
paragraph-spacing: 14
heading1-size: 26
heading2-size: 22
heading3-size: 18
heading-color: #ff79c6
```

**High-contrast large print:**

```css
font-size: 22
font-weight: semibold
text-color: #ffffff
heading-color: #ffd166
line-spacing: 8
```

## CSS Customization Catalog

DevNotes supports personalizing the text area rendering using a sanitized CSS-like syntax. These settings are applied directly to the native TextKit 2 text container (not a WebView) for optimal performance and safety. Any properties or syntax not matching the exact keys below will be safely rejected by the sanitization engine.

| CSS Property | Supported Values | Description | Example |
|---|---|---|---|
| `font-family` | System font names | Sets the typeface family used in the text area. | `font-family: Menlo` |
| `font-size` | Numeric values with units (`px`, `pt`, `em`, `rem`) | Sets the baseline font size (between 1 and 400). | `font-size: 14pt` |
| `font-weight` | Name (`thin`, `light`, `regular`, `medium`, `semibold`, `bold`, `heavy`, `black`) or Number (`1`–`1000`) | Configures the thickness of the typeface. | `font-weight: semibold` |
| `text-color` | Hexadecimal color code (`#rgb`, `#rrggbb`, `#rrggbbaa`) | Configures the default text color. | `text-color: #e0e0e0` |
| `background-color` | Hexadecimal color code (`#rgb`, `#rrggbb`, `#rrggbbaa`) | Configures the text area background. | `background-color: #121212` |
| `accent-color` | Hexadecimal color code (`#rgb`, `#rrggbb`, `#rrggbbaa`) | Configures UI accent coloring. | `accent-color: #007aff` |
| `line-spacing` | Positive numeric values | Configures space between lines of text. | `line-spacing: 4` |
| `paragraph-spacing` | Positive numeric values | Configures space between paragraphs. | `paragraph-spacing: 12` |
| `heading1-size` | Positive numeric values | Font size for Level 1 headings (`#`). | `heading1-size: 24` |
| `heading2-size` | Positive numeric values | Font size for Level 2 headings (`##`). | `heading2-size: 20` |
| `heading3-size` | Positive numeric values | Font size for Level 3 headings (`###`). | `heading3-size: 18` |
| `heading-color` | Hexadecimal color code (`#rgb`, `#rrggbb`, `#rrggbbaa`) | One colour for every heading level, instead of the profile's per-level colours. | `heading-color: #3b82f6` |
| `bullet-color` | Hexadecimal color code (`#rgb`, `#rrggbb`, `#rrggbbaa`) | Color of bullet (`-`, `*`, `+`) and numbered-list markers (overrides the profile's). | `bullet-color: #ff9500` |
| `section-spacing` | Positive numeric values | Extra vertical space added **before each heading line**, so sections breathe without blank lines. | `section-spacing: 12` |

### CSS Example

Here is a full styling stylesheet configuration you can paste into the DevNotes settings pane:

```css
font-family: "Courier New";
font-size: 15px;
font-weight: regular;
text-color: #f8f8f2;
background-color: #282a36;
accent-color: #bd93f9;
line-spacing: 6;
paragraph-spacing: 14;
heading1-size: 26;
heading2-size: 22;
heading3-size: 18;
heading-color: #ff79c6;
```
