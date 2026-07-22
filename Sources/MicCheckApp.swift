import SwiftUI
import AppKit
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    static let toggleMute = Self("toggleMute", default: .init(.m, modifiers: [.command, .shift]))
}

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
            Toggle("Push-To-Talk Mode (Right Option)", isOn: $appState.pushToTalkEnabled)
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
                    KeyboardShortcuts.Recorder("Toggle Mute:", name: .toggleMute)
                }
                Text("Push-To-Talk: Hold Right Option key to temporarily unmute.\n(Requires Accessibility Permissions)")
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
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        OverlayManager.shared.setupOverlays()
        
        // Setup KeyboardShortcuts for toggle
        KeyboardShortcuts.onKeyUp(for: .toggleMute) {
            AppState.shared.toggleMute()
        }
        
        // Force the app to request Accessibility permissions if needed (needed for global Push-To-Talk)
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        AXIsProcessTrustedWithOptions(options as CFDictionary)
        
        setupPushToTalkMonitor()
    }
    
    func setupPushToTalkMonitor() {
        // We will listen for flagsChanged for Right Option
        // 61 is typically the keyCode for Right Option
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { event in
            guard AppState.shared.pushToTalkEnabled else { return }
            
            if event.keyCode == 61 {
                let isRightOptionDown = event.modifierFlags.contains(.option)
                if isRightOptionDown {
                    AppState.shared.setMute(false) // Unmute when pressed
                } else {
                    AppState.shared.setMute(true)  // Mute when released
                }
            }
        }
        
        // Also listen locally
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            guard AppState.shared.pushToTalkEnabled else { return event }
            if event.keyCode == 61 {
                let isRightOptionDown = event.modifierFlags.contains(.option)
                if isRightOptionDown {
                    AppState.shared.setMute(false)
                } else {
                    AppState.shared.setMute(true)
                }
            }
            return event
        }
    }
}
