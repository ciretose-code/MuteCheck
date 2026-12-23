import SwiftUI

struct OverlayView: View {
    @ObservedObject var appState = AppState.shared
    
    private var color: Color {
        switch appState.micState {
        case .muted: return .red
        case .live: return .green
        case .unavailable: return .orange
        }
    }

    private var symbol: String {
        switch appState.micState {
        case .muted: return "mic.slash.fill"
        case .live: return "mic.fill"
        case .unavailable: return "exclamationmark.triangle.fill"
        }
    }

    private var label: String {
        switch appState.micState {
        case .muted: return "MUTED"
        case .live: return "MIC HOT"
        case .unavailable: return "CAN'T MUTE"
        }
    }

    var body: some View {
        GeometryReader { proxy in
            if appState.overlayEnabled {
                ZStack {
                    // Frame overlay
                    RoundedRectangle(cornerRadius: 0)
                        .stroke(color, lineWidth: 16)
                        .opacity(0.8)
                        .ignoresSafeArea()
                    
                    // Floating badge indicator
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            HStack(spacing: 8) {
                                Image(systemName: symbol)
                                Text(label)
                                    .font(.system(size: 20, weight: .bold, design: .rounded))
                            }
                            .padding(.horizontal, 24)
                            .padding(.vertical, 16)
                            .background(color.opacity(0.9))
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
