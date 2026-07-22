import SwiftUI
import AppKit

struct MenuButtonView: View {
    @ObservedObject var appState = AppState.shared

    var body: some View {
        // The visible button. A plain styled view (not a Menu/Button control), so
        // it always renders solid -- SwiftUI's Menu trigger is backed by a real
        // AppKit control, which macOS dims when its window isn't key, making it
        // look pale/transparent next to OverlayView's plain-view MIC HOT badge
        // (which has no such control chrome). Not hit-testable itself; the
        // invisible Menu overlay handles taps.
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
        .allowsHitTesting(false)
        .fixedSize()
        .overlay(
            // Invisible Menu: captures the tap and shows the native popup (this is
            // still a real SwiftUI Menu so SettingsLink keeps working), but
            // contributes no visible chrome of its own since its label is empty.
            // `.overlay` (unlike a ZStack sibling) proposes the base view's own
            // size to this content, so the tappable area spans the whole pill
            // instead of shrinking to the label's own minimal natural size.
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
                Color.clear
            }
            .menuStyle(.borderlessButton)
            .opacity(0.02)
        )
    }
}

#Preview {
    MenuButtonView()
}
