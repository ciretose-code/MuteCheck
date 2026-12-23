import Foundation
import notify

/// What the Mute//Check block in Audio Hijack last said it was doing.
enum BlockStatus {
    /// Not loaded, or no audio is running through it.
    case idle
    case live
    case silent
    /// Muted, but set to turn the audio down rather than silence it.
    case lowered
}

/// Tells the Audio Hijack block whether to be silent, and hears back from it.
/// Darwin notifications, because the block runs in its own sandboxed process.
/// Keep the names and the report format in step with MuteBlock.m.
final class MuteSignal {
    /// The block reports many times a second while audio is running.
    static let reportLifetime: UInt64 = 1000
    /// How long to give the block to act on a request.
    static let responseTime: UInt64 = 500

    private let mutedName: String
    private let blockName: String
    private let loweredName: String
    private let requestMuteName: String
    private let requestUnmuteName: String
    private var mutedToken = NOTIFY_TOKEN_INVALID
    private var observerTokens: [Int32] = []
    private var blockToken = NOTIFY_TOKEN_INVALID
    private var loweredToken = NOTIFY_TOKEN_INVALID
    private var requestedAt: UInt64 = 0

    init(prefix: String = "com.ciretose.app.mutecheck") {
        mutedName = prefix + ".muted"
        blockName = prefix + ".block"
        loweredName = prefix + ".lowered"
        requestMuteName = prefix + ".requestMute"
        requestUnmuteName = prefix + ".requestUnmute"
        notify_register_check(mutedName, &mutedToken)
        notify_register_check(blockName, &blockToken)
        notify_register_check(loweredName, &loweredToken)
    }

    deinit {
        ([mutedToken, blockToken, loweredToken] + observerTokens).forEach { notify_cancel($0) }
    }

    /// Sent with this process's ID, so that the block knows when the app is gone.
    /// Setting it again repairs the signal if another copy of the app has overwritten it.
    var isMuted = false {
        didSet {
            if isMuted != oldValue { requestedAt = Self.uptime }
            let message = UInt64(getpid()) << 1 | (isMuted ? 1 : 0)
            var current: UInt64 = 0
            notify_get_state(mutedToken, &current)
            guard current != message else { return }
            notify_set_state(mutedToken, message)
            notify_post(mutedName)
        }
    }

    var status: BlockStatus {
        func status(_ token: Int32) -> BlockStatus {
            var report: UInt64 = 0
            notify_get_state(token, &report)
            return Self.status(report: report, now: Self.uptime, requestedAt: requestedAt, requestedMute: isMuted)
        }
        return Self.combine(block: status(blockToken), lowered: status(loweredToken))
    }

    /// Calls back on the main thread when a block starts, stops, or changes.
    func observe(_ handler: @escaping () -> Void) {
        observe(blockName, handler)
        observe(loweredName, handler)
    }

    /// Calls back on the main thread when the Mute button in the block's panel is clicked.
    func observeRequests(_ handler: @escaping (Bool) -> Void) {
        observe(requestMuteName) { handler(true) }
        observe(requestUnmuteName) { handler(false) }
    }

    private func observe(_ name: String, _ handler: @escaping () -> Void) {
        var token = NOTIFY_TOKEN_INVALID
        notify_register_dispatch(name, &token, .main) { _ in handler() }
        observerTokens.append(token)
    }

    /// Several blocks may be running, so report the one letting the most through.
    /// `lowered` is the report from blocks that only turn the audio down.
    static func combine(block: BlockStatus, lowered: BlockStatus) -> BlockStatus {
        guard lowered != .idle else { return block }
        return block == .live || lowered == .live ? .live : .lowered
    }

    static func status(report: UInt64, now: UInt64, requestedAt: UInt64, requestedMute: Bool) -> BlockStatus {
        let reportedAt = report >> 1
        guard report != 0, now < reportedAt + reportLifetime else { return .idle }
        // The report may describe audio from before the request, so allow time for the next one.
        if now < requestedAt + responseTime {
            return requestedMute ? .silent : .live
        }
        return report & 1 == 1 ? .silent : .live
    }

    private static var uptime: UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / NSEC_PER_MSEC }
}
