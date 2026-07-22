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
