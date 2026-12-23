# Hold-to-Toggle Mute Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the hardcoded Right-Option-only push-to-talk feature with a configurable hold-to-toggle mode that flips whatever the current mute state is while held, and restores it on release.

**Architecture:** A new `HoldToggleKey` enum (in `AppState.swift`) maps each of the 8 left/right modifier keys to its macOS virtual keycode and `NSEvent.ModifierFlags`. `AppState` persists which key is selected and whether the feature is enabled. `AppDelegate` (in `MuteCheckApp.swift`) consolidates its two duplicate `NSEvent` monitors into one shared `handleFlagsChanged` method backed by one `holdStartMuteState` property, so press/release tracking can't desync between the global and local monitors. The menu bar `Toggle` and a new `Picker` in Preferences expose enable/disable and key selection.

**Tech Stack:** Swift, SwiftUI, AppKit (`NSEvent`), `@AppStorage`. No new dependencies.

## Global Constraints

- No automated test target exists in this project — verification is build success (`xcodebuild`) plus the manual walkthrough in Task 2. Do not attempt to add an XCTest target; out of scope.
- This directory is not a git repository — skip all `git add`/`git commit` steps in this plan; use the build check as the per-task completion gate instead.
- No `project.yml` change is needed (no new files are added, `Sources` is globbed by XcodeGen already) — do not run `xcodegen generate`.
- Renaming `pushToTalkEnabled` → `holdToggleEnabled` changes the `@AppStorage` key; any previously persisted value is abandoned and resets to the default (`false`). This is expected and acceptable per the spec.
- `AppState.swift` and `MuteCheckApp.swift` are tightly coupled by this rename — the project will not compile with only one of the two files updated. Because of this, Task 1 below intentionally edits both files together before the first build check, rather than splitting them into separately-buildable tasks.

---

### Task 1: Replace push-to-talk with configurable hold-to-toggle

**Files:**
- Modify: `Sources/AppState.swift` (whole file)
- Modify: `Sources/MuteCheckApp.swift` (whole file)

**Interfaces:**
- Produces: `enum HoldToggleKey: Int, CaseIterable, Identifiable` with `.rawValue: Int` (macOS virtual keycode), `.modifierFlag: NSEvent.ModifierFlags`, `.displayName: String`, and cases `.leftOption`, `.rightOption`, `.leftCommand`, `.rightCommand`, `.leftShift`, `.rightShift`, `.leftControl`, `.rightControl`.
- Produces: `AppState.holdToggleEnabled: Bool` (`@AppStorage`, default `false`) and `AppState.holdToggleKey: HoldToggleKey` (`@AppStorage`, default `.rightOption`), replacing `AppState.pushToTalkEnabled`.
- Produces: `AppDelegate.handleFlagsChanged(_ event: NSEvent)` and `AppDelegate.holdStartMuteState: Bool?`, replacing `AppDelegate.setupPushToTalkMonitor()` (renamed to `setupHoldToggleMonitor()`).

- [ ] **Step 1: Rewrite `Sources/AppState.swift`**

Replace the entire file with:

```swift
import SwiftUI
import AppKit

enum HoldToggleKey: Int, CaseIterable, Identifiable {
    case leftOption = 58, rightOption = 61
    case leftCommand = 55, rightCommand = 54
    case leftShift = 56, rightShift = 60
    case leftControl = 59, rightControl = 62

    var id: Int { rawValue }

    var modifierFlag: NSEvent.ModifierFlags {
        switch self {
        case .leftOption, .rightOption: return .option
        case .leftCommand, .rightCommand: return .command
        case .leftShift, .rightShift: return .shift
        case .leftControl, .rightControl: return .control
        }
    }

    var displayName: String {
        switch self {
        case .leftOption: return "Left Option"
        case .rightOption: return "Right Option"
        case .leftCommand: return "Left Command"
        case .rightCommand: return "Right Command"
        case .leftShift: return "Left Shift"
        case .rightShift: return "Right Shift"
        case .leftControl: return "Left Control"
        case .rightControl: return "Right Control"
        }
    }
}

class AppState: ObservableObject {
    static let shared = AppState()

    @Published var isMuted: Bool = false
    @AppStorage("holdToggleEnabled") var holdToggleEnabled: Bool = false
    @AppStorage("holdToggleKey") var holdToggleKey: HoldToggleKey = .rightOption
    @AppStorage("overlayEnabled") var overlayEnabled: Bool = true

    private init() {
        self.isMuted = AudioController.shared.isMuted

        AudioController.shared.muteChangeListener = { [weak self] muted in
            DispatchQueue.main.async {
                self?.isMuted = muted
            }
        }
    }

    func toggleMute() {
        isMuted.toggle()
        AudioController.shared.isMuted = isMuted
    }

    func setMute(_ muted: Bool) {
        if isMuted != muted {
            isMuted = muted
            AudioController.shared.isMuted = isMuted
        }
    }
}
```

- [ ] **Step 2: Rewrite `Sources/MuteCheckApp.swift`**

Replace the entire file with:

```swift
import SwiftUI
import AppKit
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    static let toggleMute = Self("toggleMute", default: .init(.m, modifiers: [.command, .shift]))
}

@main
struct MuteCheckApp: App {
    @StateObject private var appState = AppState.shared
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        MenuBarExtra("MuteCheck", systemImage: appState.isMuted ? "mic.slash.fill" : "mic.fill") {
            Toggle("Muted", isOn: Binding(
                get: { appState.isMuted },
                set: { appState.setMute($0) }
            ))
            Toggle("Show Overlay", isOn: $appState.overlayEnabled)
            Toggle("Hold-to-Toggle Mute (\(appState.holdToggleKey.displayName))", isOn: $appState.holdToggleEnabled)
            Divider()
            SettingsLink {
                Text("Preferences...")
            }
            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
        }

        Settings {
            VStack(alignment: .leading, spacing: 20) {
                Text("MuteCheck Preferences").font(.title)
                Form {
                    KeyboardShortcuts.Recorder("Toggle Mute:", name: .toggleMute)
                    Picker("Hold Key:", selection: $appState.holdToggleKey) {
                        ForEach(HoldToggleKey.allCases) { key in
                            Text(key.displayName).tag(key)
                        }
                    }
                }
                Text("Hold the selected key to temporarily flip your mute state; release to restore it.\n(Requires Accessibility Permissions)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(40)
            .frame(width: 400, height: 200)
        }
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    var globalMonitor: Any?
    var holdStartMuteState: Bool?

    func applicationDidFinishLaunching(_ notification: Notification) {
        OverlayManager.shared.setupOverlays()

        // Setup KeyboardShortcuts for toggle
        KeyboardShortcuts.onKeyUp(for: .toggleMute) {
            AppState.shared.toggleMute()
        }

        // Force the app to request Accessibility permissions if needed (needed for global hold-to-toggle)
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        AXIsProcessTrustedWithOptions(options as CFDictionary)

        setupHoldToggleMonitor()
    }

    func handleFlagsChanged(_ event: NSEvent) {
        guard AppState.shared.holdToggleEnabled else { return }
        let key = AppState.shared.holdToggleKey
        guard event.keyCode == key.rawValue else { return }

        let isKeyDown = event.modifierFlags.contains(key.modifierFlag)
        if isKeyDown {
            let current = AppState.shared.isMuted
            holdStartMuteState = current
            AppState.shared.setMute(!current)
        } else if let priorState = holdStartMuteState {
            AppState.shared.setMute(priorState)
            holdStartMuteState = nil
        }
    }

    func setupHoldToggleMonitor() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
        }

        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
            return event
        }
    }
}
```

- [ ] **Step 3: Build to verify it compiles**

Run:
```bash
xcodebuild -project MuteCheck.xcodeproj -scheme MuteCheck -configuration Debug build
```
Expected: `** BUILD SUCCEEDED **`, no references to `pushToTalkEnabled` or `setupPushToTalkMonitor` remaining anywhere (both were fully replaced in Steps 1–2).

If the build fails referencing `pushToTalkEnabled`, grep for it to find the leftover reference:
```bash
grep -rn "pushToTalkEnabled\|setupPushToTalkMonitor" Sources/
```
Expected after fix: no output.

---

### Task 2: Manual verification

**Files:** none (behavioral verification only)

**Interfaces:**
- Consumes: the built `MuteCheck.app` from Task 1.

- [ ] **Step 1: Build and launch**

```bash
xcodebuild -project MuteCheck.xcodeproj -scheme MuteCheck -configuration Debug build
```
Then launch the built app (via Xcode's Run button, or open the built `.app` from the DerivedData products folder). Look for the mic icon in the menu bar — the app is `LSUIElement` so it will not appear in the Dock or Cmd+Tab.

- [ ] **Step 2: Verify default state**

Click the menu bar icon. Confirm the dropdown shows **"Hold-to-Toggle Mute (Right Option)"**, unchecked.

- [ ] **Step 3: Verify push-to-talk direction (muted → hold → unmuted → release → muted)**

Enable "Hold-to-Toggle Mute (Right Option)" from the menu. Mute the mic (via the "Muted" toggle in the menu). Press and hold the Right Option key: confirm the menu bar icon and overlay flip to unmuted (`mic.fill`, green border/"MIC HOT" badge if overlay is enabled). Release Right Option: confirm it returns to muted (`mic.slash.fill`, red border/"MUTED" badge).

- [ ] **Step 4: Verify push-to-mute direction (unmuted → hold → muted → release → unmuted)**

With hold-to-toggle still enabled, unmute the mic via the menu. Press and hold Right Option: confirm it flips to muted. Release: confirm it returns to unmuted.

- [ ] **Step 5: Verify key picker**

Open Preferences (via "Preferences..." in the menu). Confirm a "Hold Key:" picker is present alongside the "Toggle Mute:" recorder, defaulted to "Right Option". Change it to "Left Command". Confirm the menu bar dropdown label updates to **"Hold-to-Toggle Mute (Left Command)"**. Confirm holding Right Option no longer flips mute state, and holding Left Command does (repeat Steps 3–4's press/release check with Left Command instead).

- [ ] **Step 6: Verify disabled state**

Disable "Hold-to-Toggle Mute" from the menu. Confirm holding the configured key (Left Command, from Step 5) no longer has any effect on mute state.

- [ ] **Step 7: Report results**

Note any step that didn't match its expected outcome before considering this plan complete.
