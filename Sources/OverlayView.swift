import SwiftUI

struct OverlayView: View {
    @ObservedObject var appState = AppState.shared
    
    var body: some View {
        GeometryReader { proxy in
            if appState.overlayEnabled {
                ZStack {
                    // Frame overlay
                    RoundedRectangle(cornerRadius: 0)
                        .stroke(appState.isMuted ? Color.red : Color.green, lineWidth: 16)
                        .opacity(0.8)
                        .ignoresSafeArea()
                    
                    // Floating badge indicator
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            HStack(spacing: 8) {
                                Image(systemName: appState.isMuted ? "mic.slash.fill" : "mic.fill")
                                Text(appState.isMuted ? "MUTED" : "MIC HOT")
                                    .font(.system(size: 20, weight: .bold, design: .rounded))
                            }
                            .padding(.horizontal, 24)
                            .padding(.vertical, 16)
                            .background(
                                appState.isMuted ? Color.red.opacity(0.9) : Color.green.opacity(0.9)
                            )
                            .foregroundColor(.white)
                            .cornerRadius(30)
                            .shadow(color: .black.opacity(0.3), radius: 10, x: 0, y: 5)
                            .padding(40)
                        }
                    }
                }
            }
        }
    }
}

#Preview {
    OverlayView()
}
