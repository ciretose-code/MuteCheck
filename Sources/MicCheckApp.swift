import SwiftUI
import AppKit

@main
struct MicCheckApp: App {
    @StateObject private var appState = AppState.shared
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        MenuBarExtra("MicCheck", systemImage: appState.isMuted ? "mic.slash.fill" : "mic.fill") {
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
                Text("MicCheck Preferences").font(.title)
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
