import Foundation
import notify

/// What the Mute//Check block in Audio Hijack last said it was doing.
enum BlockStatus {
    /// Not loaded, or no audio is running through it.
    case idle
    case live
    case silent
}

/// Tells the Audio Hijack block whether to be silent, and hears back from it.
/// Darwin notifications, because the block runs in its own sandboxed process.
/// Keep the names and the report format in step with MuteBlock.m.
final class MuteSignal {
    /// The block reports many times a second while audio is running.
    static let reportLifetime: UInt64 = 1000
    /// How long to give the block to act on a request.
    static let responseTime: UInt64 = 500

    private let blockName: String
    private let mutedName: String
    private var mutedToken = NOTIFY_TOKEN_INVALID
    private var blockToken = NOTIFY_TOKEN_INVALID
    private var requestedAt: UInt64 = 0

    init(prefix: String = "com.ciretose.app.mutecheck") {
        mutedName = prefix + ".muted"
        blockName = prefix + ".block"
        notify_register_check(mutedName, &mutedToken)
    }

    deinit {
        notify_cancel(mutedToken)
        if blockToken != NOTIFY_TOKEN_INVALID { notify_cancel(blockToken) }
    }

    /// Sent with this process's ID, so that the block passes audio through once the app is gone.
    var isMuted = false {
        didSet {
            guard isMuted != oldValue else { return }
            requestedAt = Self.uptime
            notify_set_state(mutedToken, UInt64(getpid()) << 1 | (isMuted ? 1 : 0))
            notify_post(mutedName)
        }
    }

    var status: BlockStatus {
        var report: UInt64 = 0
        if blockToken != NOTIFY_TOKEN_INVALID { notify_get_state(blockToken, &report) }
        return Self.status(report: report, now: Self.uptime, requestedAt: requestedAt, requestedMute: isMuted)
    }

    /// Calls back on the main thread when the block starts, stops, or changes.
    func observe(_ handler: @escaping () -> Void) {
        notify_register_dispatch(blockName, &blockToken, .main) { _ in handler() }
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
