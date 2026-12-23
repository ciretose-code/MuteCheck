import SwiftUI

struct OverlayView: View {
    @ObservedObject var appState = AppState.shared
    
    private var color: Color {
        switch appState.micState {
        case .muted: return .red
        case .live: return .green
        case .unavailable, .exposed, .lowered: return .orange
        }
    }

    private var symbol: String {
        switch appState.micState {
        case .muted: return "mic.slash.fill"
        case .live: return "mic.fill"
        case .unavailable, .exposed, .lowered: return "exclamationmark.triangle.fill"
        }
    }

    private var label: String {
        switch appState.micState {
        case .muted: return "MUTED"
        case .live: return "MIC HOT"
        case .unavailable: return "CAN'T MUTE"
        case .lowered: return "TURNED DOWN"
        case .exposed(let mics): return "CAN'T MUTE: " + mics.joined(separator: ", ")
        }
    }

    var body: some View {
        GeometryReader { proxy in
            if appState.overlayEnabled {
                ZStack {
                    // Frame overlay
                    EdgeGlow(
                        color: color,
                        depth: appState.glowDepth,
                        softness: appState.glowSoftness,
                        cornerRadius: appState.glowCornerRadius
                    )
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

/// Color that is solid at the screen edge and fades out toward the middle, with rounded corners.
struct EdgeGlow: View {
    let color: Color

    /// How far in from the edge the middle of the fade sits.
    var depth: CGFloat = EdgeGlow.defaultDepth
    /// How soft the fade is.
    var softness: CGFloat = EdgeGlow.defaultSoftness
    var cornerRadius: CGFloat = EdgeGlow.defaultCornerRadius

    static let defaultDepth: CGFloat = 16
    static let defaultSoftness: CGFloat = 8
    static let defaultCornerRadius: CGFloat = 32

    var body: some View {
        Frame(depth: depth, cornerRadius: cornerRadius)
            .fill(color, style: FillStyle(eoFill: true))
            .blur(radius: softness)
            .clipped()
    }

    /// Everything outside a rounded window. It extends past the view's bounds so
    /// that blurring doesn't also fade the screen edge.
    private struct Frame: Shape {
        let depth: CGFloat
        let cornerRadius: CGFloat

        func path(in rect: CGRect) -> Path {
            var path = Path(rect.insetBy(dx: -100, dy: -100))
            path.addRoundedRect(
                in: rect.insetBy(dx: depth, dy: depth),
                cornerSize: CGSize(width: cornerRadius, height: cornerRadius),
                style: .continuous
            )
            return path
        }
    }
}

#Preview {
    OverlayView()
}
