# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

MicCheck is a macOS menu bar utility (`LSUIElement`, no Dock icon) that lets a user mute/unmute their default microphone system-wide via a global keyboard shortcut, with an optional full-screen colored border overlay (red/green) showing current mute state, and an optional hold-to-toggle mode bound to a configurable modifier key.

## Build system

`MicCheck.xcodeproj` is maintained directly (no XcodeGen/`project.yml` — that was removed; the project file is hand-edited in Xcode). Adding a new `.swift` file under `Sources/` requires adding it to the Xcode project/target manually (via Xcode, or by editing `project.pbxproj`), since there's no glob-based generation step anymore.

### Building / running

There is no CLI test target. To build:

```bash
xcodebuild -project MicCheck.xcodeproj -scheme MicCheck -configuration Debug build
```

Or open `MicCheck.xcodeproj` in Xcode and run the `MicCheck` scheme (Debug config uses macOS 14.0+ as the deployment target). The app is a `LSUIElement` background app — when run it will not show a Dock icon; look for the mic icon in the menu bar.

There are currently no automated tests in this repo.

## Architecture

Everything lives in `Sources/` as a small set of singletons wired together through Combine/SwiftUI, not through dependency injection:

- **`AudioController`** (`Sources/AudioController.swift`) — the only layer that talks to Core Audio directly. Uses `AudioObjectGetPropertyData`/`AudioObjectSetPropertyData` against `kAudioHardwarePropertyDefaultInputDevice` to find the current input device, and `kAudioDevicePropertyMute` to read/write its mute state. Exposes a `muteChangeListener` closure so state changes (including ones made outside the app, e.g. via System Settings or a physical mute button) propagate back up.
- **`AppState`** (`Sources/AppState.swift`) — the single `ObservableObject` source of truth (`AppState.shared`) that SwiftUI views bind to. Wraps `AudioController.shared`, publishes `isMuted`, and persists `holdToggleEnabled`/`holdToggleKey`/`overlayEnabled` via `@AppStorage`. Also defines `HoldToggleKey`, an 8-case enum (Left/Right × Option/Command/Shift/Control) mapping each modifier to its macOS virtual keycode and `NSEvent.ModifierFlags`. `toggleMute()`/`setMute(_:)` are the only mutation entry points — they update `AudioController` which fires the listener back into `AppState` on the main queue.
- **`MicCheckApp`** (`Sources/MicCheckApp.swift`) — app entry point. Defines the `MenuBarExtra` (menu bar dropdown UI) and a `Settings` scene (Preferences window with the `KeyboardShortcuts.Recorder` and a `Picker` for `HoldToggleKey`). The `AppDelegate` (`NSApplicationDelegate`) does the non-declarative setup on launch: registers the overlay windows, wires the global `toggleMute` hotkey via the `KeyboardShortcuts` package, requests Accessibility permission (`AXIsProcessTrustedWithOptions`), and installs both a global and local `NSEvent` monitor for `flagsChanged`, both routed through one shared `handleFlagsChanged(_:)` method backed by a single `holdStartMuteState` property. On press it captures the current mute state and flips it; on release it restores the captured state — so the same configured key acts as push-to-talk when muted and push-to-mute when unmuted.
- **`OverlayManager`** (`Sources/OverlayManager.swift`) — creates one borderless, click-through (`ignoresMouseEvents`), always-on-top (`.screenSaver` level) `NSWindow` per `NSScreen`, hosting an `OverlayView`. Rebuilds all windows on `didChangeScreenParametersNotification` (e.g. display connected/disconnected/resolution change).
- **`OverlayView`** (`Sources/OverlayView.swift`) — the actual red/green screen-edge border + floating "MUTED"/"MIC HOT" badge, driven directly off `AppState.shared.isMuted` and `overlayEnabled`.

Data flow for a mute toggle: hotkey or menu Toggle → `AppState.toggleMute()`/`setMute()` → `AudioController.isMuted` setter → Core Audio property set → `muteChangeListener` fires → `AppState.isMuted` updated on main thread → SwiftUI (`MenuBarExtra` icon, `OverlayView`) re-renders via `@Published`/`@ObservedObject`.

## Dependencies

- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) (SwiftPM dependency, declared directly in `MicCheck.xcodeproj`) — provides the global hotkey recorder UI and hotkey registration (`KeyboardShortcuts.Name.toggleMute`, default `⌘⇧M`). Note: this is only used for the fixed toggle-mute hotkey; the hold-to-toggle modifier key is handled separately via raw `NSEvent` monitors, not this package.

## Permissions

The app requires two macOS permissions, both declared in `Info.plist`:
- Microphone access (`NSMicrophoneUsageDescription`) — needed to read/set the input device's mute property.
- Accessibility/Apple Events (`NSAppleEventsUsageDescription`, requested via `AXIsProcessTrustedWithOptions`) — needed for the global hold-to-toggle key monitor to work outside the app's own windows.
