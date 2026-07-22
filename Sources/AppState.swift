import SwiftUI

class AppState: ObservableObject {
    static let shared = AppState()
    
    @Published var isMuted: Bool = false
    @AppStorage("pushToTalkEnabled") var pushToTalkEnabled: Bool = false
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
