# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

MuteCheck is a macOS menu bar utility (`LSUIElement`, no Dock icon) that lets a user mute/unmute their default microphone system-wide via a global keyboard shortcut, with an optional full-screen colored border overlay (red/green) showing current mute state, and an optional hold-to-toggle mode bound to a configurable modifier key.

## Build system

`MuteCheck.xcodeproj` is maintained directly (no XcodeGen/`project.yml` — that was removed; the project file is hand-edited in Xcode). Adding a new `.swift` file under `Sources/` requires adding it to the Xcode project/target manually (via Xcode, or by editing `project.pbxproj`), since there's no glob-based generation step anymore.

### Building / running

There is no CLI test target. To build:

```bash
xcodebuild -project MuteCheck.xcodeproj -scheme MuteCheck -configuration Debug build
```

Or open `MuteCheck.xcodeproj` in Xcode and run the `MuteCheck` scheme (Debug config uses macOS 26.0 as the deployment target). The app is a `LSUIElement` background app — when run it will not show a Dock icon; look for the Menu button in the bottom-left corner of each display.

There are currently no automated tests in this repo.

### Releasing

Releases use the `osxr` toolkit (`osxr.json`): run it as a dry run first, then `/osxr:release`. Version and build numbers are literal values in `Info.plist`. The Apple Team ID lives in the gitignored `Config/Local.xcconfig` (copy from the template).

## Architecture

Everything but the Audio Hijack block lives in `Sources/` as a small set of singletons wired together through Combine/SwiftUI, not through dependency injection:

- **`AudioController`** (`Sources/AudioController.swift`) — mutes every physical mic that allows it and publishes a `MicState` through `onChange`: `muted`, `live`, `unavailable` (the default input can't be muted, and no Audio Hijack block is running), `exposed` (the default is muted, but the named mics are being recorded and are still live), or `lowered` (muted, but the Audio Hijack block only turns a live mic down). The state is always read back from the hardware, never assumed from a write. Mics that appear or become the default while muted are muted too. `refresh()` also re-mutes any mic this app muted that something else unmuted: macOS clears the built-in mic's mute whenever the built-in speakers start playing (even an alert sound) and restores it when they stop. `settleRestoredMute` undoes that restored mute if the user unmuted during the sound. Unmuting only touches the default and mics this app muted (UIDs saved in `UserDefaults`). Devices without a settable mute fall back to input volume 0, with the previous level saved by UID. Virtual and aggregate devices are ignored unless they are the default; aggregates are resolved to the mics inside them. `AppState` calls `refresh()` every 2 seconds to notice apps starting to record. All Core Audio calls are in `CoreAudioHardware` (same file), behind the `AudioHardware` protocol.
- **`MuteSignal`** (`Sources/MuteSignal.swift`) and the **Audio Hijack block** (`AudioUnit/MuteBlock.m`, with its panel in `AudioUnit/BlockPanel.swift`; target `MuteCheckBlock`) — an AUv3 effect (`aufx`/`mtck`/`Cire`) embedded in the app that outputs silence while muted, for mics macOS can't mute. They talk over Darwin notifications, because the block is sandboxed in its own process: `.muted` (app → block, with the app's PID so the block passes audio through once the app is gone) and `.block` (block → app: last render time and whether it was silent), `.lowered` (the same, from blocks set to turn the audio down rather than silence it, which shows as `MicState.lowered` and never as muted), and `.requestMute`/`.requestUnmute` (the panel's button). Settings are AU parameters, saved by the host; never renumber `MuteBlockSetting`. The names and report format are duplicated in `MuteSignal.swift` and `MuteBlock.m`; keep them in step. While the block reports silence, `AudioController` leaves Audio Hijack's own recording out of the `exposed` check, and an uncontrollable default input counts as mutable while a block is running. The render block must stay real-time safe (no allocation, locks, or Objective-C/Swift calls). A build phase copies the app's version into the extension.
- **`AppState`** (`Sources/AppState.swift`) — the single `ObservableObject` source of truth (`AppState.shared`) that SwiftUI views bind to. Wraps `AudioController.shared`, publishes `micState` (with `isMuted` derived from it), and persists `holdToggleEnabled`/`holdToggleKey`/`overlayEnabled` via `@AppStorage`. Also defines `HoldToggleKey`, an 8-case enum (Left/Right × Option/Command/Shift/Control) mapping each modifier to its macOS virtual keycode and `NSEvent.ModifierFlags`. `toggleMute()`/`setMute(_:)` are the only mutation entry points — they ask `AudioController`, which reports the resulting state back to `AppState` on the main thread.
- **`MuteCheckApp`** (`Sources/MuteCheckApp.swift`) — app entry point. Defines a `Settings` scene (Settings window: `ShortcutRecorderView`, a `Picker` for `HoldToggleKey`, and sliders for the edge fade). Call it "Settings", never "Preferences". The `AppDelegate` (`NSApplicationDelegate`) does the non-declarative setup on launch: registers the overlay windows, wires the global `toggleMute` hotkey via `GlobalHotKey.shared.register(_:onKeyUp:)`, requests Accessibility permission only once hold-to-toggle is enabled (`AccessibilityPrompter`), and installs both a global and local `NSEvent` monitor for `flagsChanged`, both forwarded to `AppState.shared.holdToToggle`. That `HoldToToggle` object (in `Sources/AppState.swift`) captures the mute state on press, flips it, and restores it on release — so the same configured key acts as push-to-talk when muted and push-to-mute when unmuted. It tells left from right modifiers, ends the hold if the setting changes, and lets an explicit toggle replace the hold.
- **`OverlayManager`** (`Sources/OverlayManager.swift`) — creates one borderless, click-through (`ignoresMouseEvents`), always-on-top (`.screenSaver` level) `NSWindow` per `NSScreen`, hosting an `OverlayView`. Rebuilds all windows on `didChangeScreenParametersNotification` (e.g. display connected/disconnected/resolution change).
- **`OverlayView`** (`Sources/OverlayView.swift`) — the red/green screen-edge fade (`EdgeGlow`) + floating "MUTED"/"MIC HOT" badge, driven directly off `AppState.shared.isMuted` and `overlayEnabled`.

Data flow for a mute toggle: hotkey or menu → `AppState.toggleMute()`/`setMute()` → `AudioController.setMuted(_:)` → Core Audio write → state read back → `onChange` → `AppState.micState` → SwiftUI (`MenuButtonView`, `OverlayView`) re-renders.

## Dependencies

None. `Sources/GlobalHotKey.swift` implements global hotkey registration directly via Carbon's `RegisterEventHotKey`/`InstallEventHandler` (the same mechanism the previously-used `KeyboardShortcuts` package relied on internally, sized down to MuteCheck's single fixed shortcut).

## Permissions

- Accessibility (requested only when hold-to-toggle is enabled) — needed for the global modifier-key monitor to work outside the app's own windows. `AccessibilityStatus` (in `Sources/AppState.swift`) drives the Enabled/Disabled row in Settings; it is polled on `AppState`'s 2-second timer, and the monitor is reinstalled when access is granted.
- `Info.plist` also declares `NSMicrophoneUsageDescription`.
