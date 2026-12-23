# Vendor Global Hotkey Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remove the `KeyboardShortcuts` SwiftPM dependency and replace it with a small, purpose-built implementation of exactly what MuteCheck uses: one fixed, user-recordable global shortcut (default `⌘⇧M`) that toggles mute on key-up.

**Architecture:** A new `Sources/GlobalHotKey.swift` provides `RecordedShortcut` (a persistable value type), `GlobalHotKey` (a singleton wrapping Carbon's `RegisterEventHotKey`/`UnregisterEventHotKey`/`InstallEventHandler` — the same permission-free mechanism the removed package used internally, sized down to one shortcut), and `ShortcutRecorderView` (a minimal SwiftUI capture control). `AppState` persists the chosen shortcut via `@AppStorage`. `MuteCheckApp.swift` and `project.pbxproj` are updated together to fully remove the old package.

**Tech Stack:** Swift, SwiftUI, AppKit, `Carbon.HIToolbox` (new import). No SwiftPM dependencies remain after this change.

## Global Constraints

- No automated test target exists in this project — verification is build success (`xcodebuild`) plus the manual walkthrough in Task 3.
- `xcodegen`/`project.yml` no longer exist in this project — `MuteCheck.xcodeproj/project.pbxproj` is hand-maintained directly; edit it with precise text replacement, not `xcodegen generate`.
- `Sources/AppState.swift`, `Sources/MuteCheckApp.swift`, and `MuteCheck.xcodeproj/project.pbxproj` must all change together in Task 2 — the project will not compile with only some of them updated, because removing `import KeyboardShortcuts` requires the package to already be gone from the pbxproj (or vice versa: removing the pbxproj entries first breaks the still-present `import KeyboardShortcuts`/`KeyboardShortcuts.Recorder` usages). Task 2 intentionally edits all three before the first build check.
- Do not migrate the previously-persisted `KeyboardShortcuts`-managed shortcut value — resetting to the `⌘⇧M` default is accepted, matching the earlier `pushToTalkEnabled` → `holdToggleEnabled` precedent in this project.
- Carbon's `RegisterEventHotKey` does not require Accessibility permission — do not add any new permission request for this feature. (The app already requests Accessibility separately, for the unrelated hold-to-toggle-mute feature.)

---

### Task 1: Add `Sources/GlobalHotKey.swift`

**Files:**
- Create: `Sources/GlobalHotKey.swift`

**Interfaces:**
- Produces: `struct RecordedShortcut: Codable, Equatable, RawRepresentable` with `keyCode: Int`, `carbonModifiers: Int`, `displayString: String`, and `static let default: RecordedShortcut` (`⌘⇧M`).
- Produces: `final class GlobalHotKey` with `static let shared: GlobalHotKey` and `func register(_ shortcut: RecordedShortcut, onKeyUp: @escaping () -> Void)`.
- Produces: `struct ShortcutRecorderView: View` with `init(shortcut: Binding<RecordedShortcut>, onKeyUp: @escaping () -> Void)`.

This task is purely additive — nothing else in the project references this new file yet, so the existing `KeyboardShortcuts`-based code keeps working unmodified and the project remains buildable throughout.

- [ ] **Step 1: Create `Sources/GlobalHotKey.swift`**

```swift
import AppKit
import Carbon.HIToolbox
import SwiftUI

struct RecordedShortcut: Codable, Equatable {
    let keyCode: Int
    let carbonModifiers: Int
    let displayString: String
}

extension RecordedShortcut: RawRepresentable {
    init?(rawValue: String) {
        guard
            let data = rawValue.data(using: .utf8),
            let decoded = try? JSONDecoder().decode(RecordedShortcut.self, from: data)
        else {
            return nil
        }
        self = decoded
    }

    var rawValue: String {
        guard
            let data = try? JSONEncoder().encode(self),
            let string = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return string
    }
}

extension RecordedShortcut {
    static let `default` = RecordedShortcut(
        keyCode: kVK_ANSI_M,
        carbonModifiers: cmdKey | shiftKey,
        displayString: "⌘⇧M"
    )
}

private func globalHotKeyEventHandler(eventHandlerCall: EventHandlerCallRef?, event: EventRef?, userData: UnsafeMutableRawPointer?) -> OSStatus {
    GlobalHotKey.shared.handle(event)
}

final class GlobalHotKey {
    static let shared = GlobalHotKey()

    private static let signature: OSType = 0x4D435348 // "MCSH"

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private var onKeyUp: (() -> Void)?

    private init() {}

    func register(_ shortcut: RecordedShortcut, onKeyUp: @escaping () -> Void) {
        self.onKeyUp = onKeyUp
        unregisterCurrent()
        installEventHandlerIfNeeded()

        var newHotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: 1)
        let status = RegisterEventHotKey(
            UInt32(shortcut.keyCode),
            UInt32(shortcut.carbonModifiers),
            hotKeyID,
            GetEventDispatcherTarget(),
            0,
            &newHotKeyRef
        )

        guard status == noErr else {
            print("Error registering global hotkey: \(status)")
            return
        }

        hotKeyRef = newHotKeyRef
    }

    private func unregisterCurrent() {
        guard let hotKeyRef else { return }
        UnregisterEventHotKey(hotKeyRef)
        self.hotKeyRef = nil
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandler == nil, let dispatcher = GetEventDispatcherTarget() else { return }

        var handler: EventHandlerRef?
        let status = InstallEventHandler(dispatcher, globalHotKeyEventHandler, 0, nil, nil, &handler)
        guard status == noErr, let handler else { return }

        eventHandler = handler

        let eventTypes = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        AddEventTypesToHandler(handler, eventTypes.count, eventTypes)
    }

    fileprivate func handle(_ event: EventRef?) -> OSStatus {
        guard let event else { return OSStatus(eventNotHandledErr) }

        var eventHotKeyID = EventHotKeyID()
        let error = GetEventParameter(
            event,
            UInt32(kEventParamDirectObject),
            UInt32(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &eventHotKeyID
        )

        guard error == noErr, eventHotKeyID.signature == Self.signature else {
            return OSStatus(eventNotHandledErr)
        }

        onKeyUp?()
        return noErr
    }
}

private extension NSEvent.ModifierFlags {
    var carbonModifiers: Int {
        var result = 0
        if contains(.control) { result |= controlKey }
        if contains(.option) { result |= optionKey }
        if contains(.shift) { result |= shiftKey }
        if contains(.command) { result |= cmdKey }
        return result
    }
}

struct ShortcutRecorderView: View {
    @Binding var shortcut: RecordedShortcut
    let onKeyUp: () -> Void

    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        Button(isRecording ? "Press shortcut… (Esc to cancel)" : shortcut.displayString) {
            startRecording()
        }
        .disabled(isRecording)
    }

    private func startRecording() {
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            defer { stopRecording() }

            if Int(event.keyCode) == kVK_Escape {
                return nil
            }

            let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
            guard !modifiers.isEmpty else { return nil }

            let newShortcut = RecordedShortcut(
                keyCode: Int(event.keyCode),
                carbonModifiers: modifiers.carbonModifiers,
                displayString: Self.displayString(modifiers: modifiers, event: event)
            )
            shortcut = newShortcut
            GlobalHotKey.shared.register(newShortcut, onKeyUp: onKeyUp)

            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }

    private static func displayString(modifiers: NSEvent.ModifierFlags, event: NSEvent) -> String {
        var symbols = ""
        if modifiers.contains(.control) { symbols += "⌃" }
        if modifiers.contains(.option) { symbols += "⌥" }
        if modifiers.contains(.shift) { symbols += "⇧" }
        if modifiers.contains(.command) { symbols += "⌘" }
        let key = event.charactersIgnoringModifiers?.uppercased() ?? "?"
        return symbols + key
    }
}
```

- [ ] **Step 2: Build to verify it compiles**

Run:
```bash
xcodebuild -project MuteCheck.xcodeproj -scheme MuteCheck -configuration Debug build
```
Expected: `** BUILD SUCCEEDED **`. The existing `KeyboardShortcuts`-based code is untouched at this point, so this only proves the new file itself compiles cleanly (unused-but-valid Swift is not an error).

If it fails, the most likely causes are:
- `EventHandlerUPP`/function-pointer mismatch for `globalHotKeyEventHandler` — the function signature must match exactly `(EventHandlerCallRef?, EventRef?, UnsafeMutableRawPointer?) -> OSStatus`.
- Missing `Carbon.HIToolbox` availability — confirm `import Carbon.HIToolbox` is present at the top of the file.

---

### Task 2: Wire in `GlobalHotKey`/`ShortcutRecorderView` and remove `KeyboardShortcuts`

**Files:**
- Modify: `Sources/AppState.swift`
- Modify: `Sources/MuteCheckApp.swift` (whole file)
- Modify: `MuteCheck.xcodeproj/project.pbxproj`
- Delete: `MuteCheck.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
- Modify: `CLAUDE.md`

**Interfaces:**
- Consumes: `RecordedShortcut`, `GlobalHotKey.shared.register(_:onKeyUp:)`, `ShortcutRecorderView(shortcut:onKeyUp:)` from Task 1.
- Produces: `AppState.toggleMuteShortcut: RecordedShortcut` (`@AppStorage`, default `.default`), replacing all `KeyboardShortcuts` usage in the app.

- [ ] **Step 1: Add the new `@AppStorage` property to `Sources/AppState.swift`**

In the `AppState` class, add this line alongside the other `@AppStorage` properties (after `@AppStorage("overlayEnabled") var overlayEnabled: Bool = true`):

```swift
    @AppStorage("toggleMuteShortcut") var toggleMuteShortcut: RecordedShortcut = .default
```

- [ ] **Step 2: Rewrite `Sources/MuteCheckApp.swift`**

Replace the entire file with:

```swift
import SwiftUI
import AppKit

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
                    LabeledContent("Toggle Mute:") {
                        ShortcutRecorderView(shortcut: $appState.toggleMuteShortcut) {
                            AppState.shared.toggleMute()
                        }
                    }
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

        GlobalHotKey.shared.register(AppState.shared.toggleMuteShortcut) {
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

- [ ] **Step 3: Remove `KeyboardShortcuts` from `MuteCheck.xcodeproj/project.pbxproj`**

Six exact removals (verify each still matches before removing — the surrounding file is otherwise untouched by this plan):

1. Remove this line from the `PBXBuildFile` section:
```
		06D625DF5626BAA9D16CA08F /* KeyboardShortcuts in Frameworks */ = {isa = PBXBuildFile; productRef = 8E89EE586706D75E71072C09 /* KeyboardShortcuts */; };
```

2. Remove this line from the `PBXFrameworksBuildPhase` section's `files` list:
```
				06D625DF5626BAA9D16CA08F /* KeyboardShortcuts in Frameworks */,
```

3. Remove this line from the `MuteCheck` target's `packageProductDependencies` list (in `PBXNativeTarget`):
```
				8E89EE586706D75E71072C09 /* KeyboardShortcuts */,
```
If this was the only entry in that list, `packageProductDependencies` becomes `packageProductDependencies = ();` — leave it as an empty list rather than removing the key.

4. Remove this line from the `PBXProject` object's `packageReferences` list:
```
			A21D1B89AB954110D4394C1E /* XCRemoteSwiftPackageReference "KeyboardShortcuts" */,
```
If this was the only entry, leave `packageReferences = ();` as an empty list rather than removing the key.

5. Remove the entire `XCRemoteSwiftPackageReference` block, including its begin/end section comments:
```
/* Begin XCRemoteSwiftPackageReference section */
		A21D1B89AB954110D4394C1E /* XCRemoteSwiftPackageReference "KeyboardShortcuts" */ = {
			isa = XCRemoteSwiftPackageReference;
			repositoryURL = "https://github.com/sindresorhus/KeyboardShortcuts";
			requirement = {
				kind = upToNextMajorVersion;
				minimumVersion = 2.0.0;
			};
		};
/* End XCRemoteSwiftPackageReference section */
```

6. Remove the entire `XCSwiftPackageProductDependency` block, including its begin/end section comments:
```
/* Begin XCSwiftPackageProductDependency section */
		8E89EE586706D75E71072C09 /* KeyboardShortcuts */ = {
			isa = XCSwiftPackageProductDependency;
			package = A21D1B89AB954110D4394C1E /* XCRemoteSwiftPackageReference "KeyboardShortcuts" */;
			productName = KeyboardShortcuts;
		};
/* End XCSwiftPackageProductDependency section */
```

After these six removals, confirm no `KeyboardShortcuts` string remains anywhere in the file:
```bash
grep -n "KeyboardShortcuts" MuteCheck.xcodeproj/project.pbxproj
```
Expected: no output.

- [ ] **Step 4: Delete the stale `Package.resolved`**

```bash
rm MuteCheck.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
```

(It currently pins only `KeyboardShortcuts` — with no packages left in the project, it's stale as of Step 3.)

- [ ] **Step 5: Update `CLAUDE.md`'s Dependencies section**

Find the `## Dependencies` section (it currently reads roughly: `- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) (SwiftPM dependency, declared directly in \`MuteCheck.xcodeproj\`) — provides the global hotkey recorder UI and hotkey registration...`). Replace the section body with:

```markdown
## Dependencies

None. `Sources/GlobalHotKey.swift` implements global hotkey registration directly via Carbon's `RegisterEventHotKey`/`InstallEventHandler` (the same mechanism the previously-used `KeyboardShortcuts` package relied on internally, sized down to MuteCheck's single fixed shortcut).
```

- [ ] **Step 6: Build to verify it compiles**

Run:
```bash
xcodebuild -project MuteCheck.xcodeproj -scheme MuteCheck -configuration Debug build
```
Expected: `** BUILD SUCCEEDED **`.

Then confirm no trace of the old dependency remains anywhere in the repo:
```bash
grep -rn "KeyboardShortcuts" --include="*.swift" --include="*.pbxproj" --include="*.md" .
```
Expected: no output.

---

### Task 3: Manual verification

**Files:** none (behavioral verification only)

**Interfaces:**
- Consumes: the built `MuteCheck.app` from Task 2.

- [ ] **Step 1: Build and launch**

```bash
xcodebuild -project MuteCheck.xcodeproj -scheme MuteCheck -configuration Debug build
```
Then launch the built app (find its path via `xcodebuild -showBuildSettings` → `BUILT_PRODUCTS_DIR`, then `open <path>/MuteCheck.app`). Look for the mic icon in the menu bar.

- [ ] **Step 2: Verify default shortcut**

Open Preferences. Confirm "Toggle Mute:" shows a button reading "⌘⇧M". Press `⌘⇧M` anywhere (with another app focused): confirm mute toggles.

- [ ] **Step 3: Verify recording a new shortcut**

In Preferences, click the "⌘⇧M" button. Confirm it changes to "Press shortcut… (Esc to cancel)". Press `⌘⇧U`. Confirm the button now reads "⌘⇧U". Press `⌘⇧U` anywhere: confirm mute toggles. Press the old `⌘⇧M`: confirm it no longer does anything.

- [ ] **Step 4: Verify Escape cancels**

Click the shortcut button again, then press Escape. Confirm the button returns to showing the unchanged current shortcut ("⌘⇧U"), and that shortcut still works.

- [ ] **Step 5: Verify bare-key rejection**

Click the shortcut button, then press a letter key with no modifier held (e.g. just "A"). Confirm the capture is rejected — the button returns to showing the current shortcut, unchanged.

- [ ] **Step 6: Report results**

Note any step that didn't match its expected outcome before considering this plan complete.
