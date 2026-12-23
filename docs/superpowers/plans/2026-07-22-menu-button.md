# Menu Button Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remove the menu bar (`MenuBarExtra`) entirely and replace it with an always-visible "Menu" button in the bottom-left corner of every connected display, styled like the existing MIC HOT/MUTED badge but neutral gray, opening the same popup menu on click.

**Architecture:** A new `MenuButtonView` (SwiftUI `Menu` control styled as a capsule) is hosted in a small, non-click-through `NSWindow` created per screen by `OverlayManager`, separate from the existing full-screen click-through overlay window (`OverlayView`, unchanged). `MuteCheckApp.swift` drops the `MenuBarExtra` scene, keeping only `Settings`.

**Tech Stack:** Swift, SwiftUI, AppKit. No new dependencies.

## Global Constraints

- No automated test target exists — verification is build success (`xcodebuild`) plus the manual walkthrough in Task 4.
- `project.pbxproj` is hand-maintained directly (no XcodeGen) — any new source file must be wired in manually (`PBXBuildFile`, `PBXFileReference`, group membership, `PBXSourcesBuildPhase` entry) in the *same* task that adds the file, or the project won't compile it at all (a gap that bit an earlier task in this project's history — don't repeat it).
- `Sources/OverlayView.swift` is explicitly out of scope — the Menu button is a fully separate view/window, not part of it.
- The Menu button must remain visible regardless of `AppState.shared.overlayEnabled` — it is the app's only remaining control surface once the menu bar is removed.
- A single window's `ignoresMouseEvents` is all-or-nothing at the OS level; there is no supported way to make one region of a window click-through to a different application's window below while another region of the *same* window is clickable. This is why the Menu button lives in its own small window rather than being added to the existing full-screen overlay window.

---

### Task 1: Add `Sources/MenuButtonView.swift`

**Files:**
- Create: `Sources/MenuButtonView.swift`
- Modify: `MuteCheck.xcodeproj/project.pbxproj`

**Interfaces:**
- Produces: `struct MenuButtonView: View` — a self-contained SwiftUI view with no external parameters (reads `AppState.shared` directly, matching the existing pattern in `OverlayView.swift`).

This task is purely additive: nothing references `MenuButtonView` yet, so the project must still build with it simply present and correctly wired into the target.

- [ ] **Step 1: Create `Sources/MenuButtonView.swift`**

```swift
import SwiftUI
import AppKit

struct MenuButtonView: View {
    @ObservedObject var appState = AppState.shared

    var body: some View {
        Menu {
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
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal")
                Text("Menu")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .background(Color.gray.opacity(0.9))
            .foregroundColor(.white)
            .cornerRadius(30)
            .shadow(color: .black.opacity(0.3), radius: 10, x: 0, y: 5)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

#Preview {
    MenuButtonView()
}
```

- [ ] **Step 2: Wire `MenuButtonView.swift` into `project.pbxproj`**

Four additions, following the exact pattern already used for `GlobalHotKey.swift` in this same file:

1. Add to the `PBXBuildFile` section (alongside the other `... in Sources` entries):
```
		4A9620F75E00B1417CB88600 /* MenuButtonView.swift in Sources */ = {isa = PBXBuildFile; fileRef = FF24B915035DF8C55937FF15 /* MenuButtonView.swift */; };
```

2. Add to the `PBXFileReference` section:
```
		FF24B915035DF8C55937FF15 /* MenuButtonView.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = MenuButtonView.swift; sourceTree = "<group>"; };
```

3. Add to the `Sources` group's `children` list (in the `78A6A0352AC5CE07E66A9919 /* Sources */` `PBXGroup`), alphabetically after `GlobalHotKey.swift` and before `MuteCheckApp.swift`:
```
				CD60E88D6A8006703C1F61BF /* GlobalHotKey.swift */,
				FF24B915035DF8C55937FF15 /* MenuButtonView.swift */,
				063758B3A88814D96AFFAE75 /* MuteCheckApp.swift */,
```

4. Add to the `PBXSourcesBuildPhase` section's `files` list, in the same alphabetical position:
```
				D2CE90FDB664E913986C9AF3 /* GlobalHotKey.swift in Sources */,
				4A9620F75E00B1417CB88600 /* MenuButtonView.swift in Sources */,
				82266DF16B8C3B4340EAD298 /* MuteCheckApp.swift in Sources */,
```

- [ ] **Step 3: Build to verify it compiles**

```bash
xcodebuild -project MuteCheck.xcodeproj -scheme MuteCheck -configuration Debug build
```
Expected: `** BUILD SUCCEEDED **`.

---

### Task 2: Add the per-screen Menu button window in `OverlayManager`

**Files:**
- Modify: `Sources/OverlayManager.swift` (whole file)

**Interfaces:**
- Consumes: `MenuButtonView` (from Task 1).

This task adds a second `NSWindow` per screen without touching the existing overlay window's behavior at all — after this task, both the border/badge overlay and a new Menu button appear on every screen (the old `MenuBarExtra` menu bar icon is removed separately, in Task 3).

- [ ] **Step 1: Rewrite `Sources/OverlayManager.swift`**

Replace the entire file with:

```swift
import Cocoa
import SwiftUI

class OverlayManager {
    static let shared = OverlayManager()

    var windows: [NSWindow] = []

    func setupOverlays() {
        updateWindows()
        NotificationCenter.default.addObserver(self, selector: #selector(updateWindows), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc func updateWindows() {
        windows.forEach { $0.close() }
        windows.removeAll()

        for screen in NSScreen.screens {
            let window = NSWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )

            window.isOpaque = false
            window.backgroundColor = .clear
            window.level = .screenSaver
            window.ignoresMouseEvents = true
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

            let view = OverlayView()
            window.contentView = NSHostingView(rootView: view)

            window.makeKeyAndOrderFront(nil)
            windows.append(window)

            windows.append(makeMenuButtonWindow(on: screen))
        }
    }

    private func makeMenuButtonWindow(on screen: NSScreen) -> NSWindow {
        let hostingView = NSHostingView(rootView: MenuButtonView())
        let size = hostingView.fittingSize
        let padding: CGFloat = 40

        let window = NSWindow(
            contentRect: NSRect(
                x: screen.frame.minX + padding,
                y: screen.frame.minY + padding,
                width: size.width,
                height: size.height
            ),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .screenSaver
        window.ignoresMouseEvents = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.contentView = hostingView

        window.makeKeyAndOrderFront(nil)
        return window
    }
}
```

- [ ] **Step 2: Build to verify it compiles**

```bash
xcodebuild -project MuteCheck.xcodeproj -scheme MuteCheck -configuration Debug build
```
Expected: `** BUILD SUCCEEDED **`.

---

### Task 3: Remove the menu bar (`MenuBarExtra`)

**Files:**
- Modify: `Sources/MuteCheckApp.swift` (whole file)

**Interfaces:**
- Consumes: nothing new (the `Settings` scene and `AppDelegate` are unchanged from their current state).

This is the task that actually removes the menu bar icon — after this task, the app has no menu bar presence at all, and the only way to reach the popup menu is the new Menu button windows from Task 2.

- [ ] **Step 1: Rewrite `Sources/MuteCheckApp.swift`**

Replace the entire file with:

```swift
import SwiftUI
import AppKit

@main
struct MuteCheckApp: App {
    @StateObject private var appState = AppState.shared
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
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
            .onAppear {
                // LSUIElement (accessory) apps don't activate themselves when opening a
                // window, so it can open behind whatever's currently focused even though
                // it's on-screen. (The window's position itself is left alone: AppKit
                // restores it to wherever the user last had it, on whichever display
                // System Settings > Displays has configured as primary — overriding that
                // would be wrong for anyone whose primary display isn't their built-in one.)
                NSApp.activate()
            }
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

- [ ] **Step 2: Build to verify it compiles**

```bash
xcodebuild -project MuteCheck.xcodeproj -scheme MuteCheck -configuration Debug build
```
Expected: `** BUILD SUCCEEDED **`.

Grep to confirm `MenuBarExtra` is fully gone:
```bash
grep -rn "MenuBarExtra" Sources/
```
Expected: no output.

---

### Task 4: Manual verification

**Files:** none (behavioral verification only)

**Interfaces:**
- Consumes: the built `MuteCheck.app` from Task 3.

- [ ] **Step 1: Build and launch**

```bash
xcodebuild -project MuteCheck.xcodeproj -scheme MuteCheck -configuration Debug build
```
Launch the built app (find its path via `xcodebuild -showBuildSettings` → `BUILT_PRODUCTS_DIR`, then `open <path>/MuteCheck.app`).

- [ ] **Step 2: Verify no menu bar icon**

Check the menu bar — confirm there is no MuteCheck icon anywhere in it.

- [ ] **Step 3: Verify the Menu button appears and is always visible**

Confirm a gray "Menu" capsule appears in the bottom-left corner of the screen. In the popup menu, toggle "Show Overlay" off: confirm the colored border and MIC HOT/MUTED badge disappear, but the Menu button itself remains visible and clickable. Toggle "Show Overlay" back on.

- [ ] **Step 4: Verify the popup menu's contents and behavior**

Click the Menu button. Confirm the popup shows: Muted toggle, Show Overlay toggle, Hold-to-Toggle Mute toggle (with the configured key name), a divider, "Preferences...", and "Quit" — matching what the old menu bar icon showed. Toggle "Muted": confirm the badge/border updates accordingly. Toggle "Hold-to-Toggle Mute": confirm the existing hold-key behavior (from the earlier hold-to-toggle-mute feature) still works when enabled.

- [ ] **Step 5: Verify Preferences**

Click "Preferences...". Confirm the Settings window opens and comes to the front (per the existing activation fix), showing the "Toggle Mute:" shortcut recorder and "Hold Key:" picker.

- [ ] **Step 6: Verify click-through still works**

With the popup menu closed, click on empty desktop areas covered by the colored border overlay (away from the Menu button and the MIC HOT/MUTED badge). Confirm clicks pass through normally to whatever's underneath (e.g., clicking a Finder window or desktop icon still works).

- [ ] **Step 7: Verify multi-monitor behavior (if more than one display is connected)**

Confirm a Menu button appears on every connected display, each independently functional.

- [ ] **Step 8: Verify Quit**

Click the Menu button, then "Quit". Confirm the app terminates (no menu bar icon or Menu button remains on screen).

- [ ] **Step 9: Report results**

Note any step that didn't match its expected outcome before considering this plan complete.
