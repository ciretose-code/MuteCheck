# Vendor Global Hotkey Handling — Design

## Summary

Remove the `KeyboardShortcuts` SwiftPM dependency and replace it with a small, purpose-built implementation covering exactly what MuteCheck uses: one fixed, user-recordable global keyboard shortcut (default `⌘⇧M`) that toggles mute on key-up.

## Motivation

MuteCheck only uses one feature of the `KeyboardShortcuts` package: a single named shortcut with a recorder UI and a key-up callback. The package (~3,400 lines of library source) is built for a much broader problem — multiple named shortcuts, system-shortcut-conflict detection, sandboxed-shortcut restrictions, chord/sequence shortcuts, `NSMenuItem` validation. None of that is used here. Since the package is MIT-licensed, the core mechanism it relies on (Carbon's `RegisterEventHotKey`/`UnregisterEventHotKey` + `InstallEventHandler`) is a well-understood, standard technique — not something specific to the package — so this design re-implements just that mechanism directly, sized for MuteCheck's single-shortcut use case, rather than porting the package's general-purpose architecture.

Carbon's `RegisterEventHotKey` requires no Accessibility permission (it's the standard permission-free way macOS apps register global hotkeys) — this is a pre-existing property of the mechanism, not a new capability; the app already requires Accessibility separately for the hold-to-toggle-mute feature's `NSEvent` monitors.

## New File: `Sources/GlobalHotKey.swift`

**`RecordedShortcut`** — a small value type:
```swift
struct RecordedShortcut: Codable, Equatable {
    let keyCode: Int
    let carbonModifiers: Int
    let displayString: String
}
```
`displayString` (e.g. `"⌘⇧M"`) is captured once, directly from the triggering `NSEvent`, at record time — there's no need for keyboard-layout translation APIs (`UCKeyTranslate` etc.) since we always have the real event in hand when a new shortcut is captured. A `RawRepresentable` conformance (JSON-encode/decode to/from `String`) lets it persist via `@AppStorage`, matching the pattern already used for `HoldToggleKey` elsewhere in `AppState`. A `static let default` provides `⌘⇧M` (`kVK_ANSI_M`, `cmdKey | shiftKey`).

**`GlobalHotKey`** — a singleton wrapping Carbon registration:
- `register(_ shortcut: RecordedShortcut, onKeyUp: @escaping () -> Void)`: unregisters any existing hotkey, installs the Carbon event handler once (lazily, for `kEventHotKeyReleased` only — key-up is the only event MuteCheck uses), then calls `RegisterEventHotKey` for the given key/modifiers.
- The Carbon event handler requires a C function pointer, not a closure, so a top-level function forwards into the singleton (mirroring the bridging technique in the upstream package's `CarbonKeyboardShortcuts.swift`).
- One fixed `EventHotKeyID` signature/id is sufficient — MuteCheck only ever has one hotkey registered at a time.

**`ShortcutRecorderView`** — a minimal SwiftUI view:
- A `Button` showing the current shortcut's `displayString`.
- Clicking arms a local `NSEvent` monitor for the next `.keyDown`: Escape (`kVK_Escape`) cancels without changing anything; any other keydown requires at least one modifier (`.command`/`.option`/`.shift`/`.control`) to count as a valid shortcut (bare-letter global hotkeys would be unusable — they'd fire on every keystroke everywhere). A valid capture updates the bound `RecordedShortcut` and immediately calls `GlobalHotKey.shared.register(_:onKeyUp:)` with the new value, so the live registration and the persisted value change together — no separate `onChange` hook or scene-lifecycle dependency needed.
- A small private `NSEvent.ModifierFlags.carbonModifiers` conversion (`.command`/`.option`/`.shift`/`.control` → `cmdKey`/`optionKey`/`shiftKey`/`controlKey`) — MuteCheck doesn't need the Fn-key handling the upstream conversion has, since Fn isn't relevant to a modifier+letter shortcut.

## Changes to Existing Files

**`Sources/AppState.swift`**: add `@AppStorage("toggleMuteShortcut") var toggleMuteShortcut: RecordedShortcut = .default`. This is a new storage key — the previous `KeyboardShortcuts`-managed persistence (stored under the package's own `UserDefaults` keys) is not migrated; any customized shortcut resets to the `⌘⇧M` default. This mirrors the accepted `pushToTalkEnabled` → `holdToggleEnabled` precedent from the hold-to-toggle-mute feature — acceptable since this app hasn't shipped externally.

**`Sources/MuteCheckApp.swift`**:
- Remove `import KeyboardShortcuts` and the `KeyboardShortcuts.Name` extension.
- Preferences `Form`: replace `KeyboardShortcuts.Recorder("Toggle Mute:", name: .toggleMute)` with `LabeledContent("Toggle Mute:") { ShortcutRecorderView(shortcut: $appState.toggleMuteShortcut) }`, matching the existing `Picker("Hold Key:", ...)` row style.
- `AppDelegate.applicationDidFinishLaunching`: replace `KeyboardShortcuts.onKeyUp(for: .toggleMute) { AppState.shared.toggleMute() }` with `GlobalHotKey.shared.register(AppState.shared.toggleMuteShortcut) { AppState.shared.toggleMute() }`.

**`MuteCheck.xcodeproj/project.pbxproj`**: with `project.yml`/XcodeGen already removed, this file is hand-maintained directly. Remove all six `KeyboardShortcuts`-related entries: the `PBXBuildFile` entry, the `PBXFrameworksBuildPhase` files-list entry, the `packageProductDependencies` list entry on the `MuteCheck` target, the `packageReferences` list entry on the `PBXProject` object, the `XCRemoteSwiftPackageReference "KeyboardShortcuts"` block, and the `XCSwiftPackageProductDependency` block.

**`MuteCheck.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`**: delete — it currently pins only `KeyboardShortcuts`; with no packages left to resolve, the file is stale as soon as the dependency is removed from the project.

**`CLAUDE.md`**: update the Dependencies section — `KeyboardShortcuts` is no longer a dependency; MuteCheck has zero third-party dependencies.

## Out of Scope

- Multiple named shortcuts / a shortcut registry — MuteCheck only ever needs one (`toggleMute`).
- System-shortcut-conflict detection, sandboxed-shortcut restrictions, sequence/chord shortcuts, `NSMenuItem` shortcut validation — none of these are used by MuteCheck today.
- Migrating the previously-persisted `KeyboardShortcuts`-managed value — accepted reset to default, per precedent.
- Fn-key support in the recorder — not relevant to a modifier+letter shortcut.

## Manual Verification Plan

No automated test target exists in this project (confirmed previously) — verification is build success plus a manual walkthrough:
1. Build succeeds with `KeyboardShortcuts` fully removed (no remaining `import KeyboardShortcuts` or package references anywhere in the repo).
2. Default state: Preferences shows "Toggle Mute:" with a button reading "⌘⇧M".
3. Pressing `⌘⇧M` anywhere (app not focused) toggles mute, exactly as before.
4. Click the button in Preferences, press a new combo (e.g. `⌘⇧U`): button updates to show the new combo immediately.
5. Press the new combo (`⌘⇧U`) anywhere: toggles mute. Confirm the old combo (`⌘⇧M`) no longer does.
6. Click the button, press Escape: recording cancels, previous shortcut is unchanged and still works.
7. Click the button, press a bare letter key with no modifier: capture is rejected (button returns to showing the current, unchanged shortcut), confirming the "requires at least one modifier" guard.
