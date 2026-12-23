import CoreAudio
import Foundation

enum MicState: Equatable {
    /// Every mic in use is muted.
    case muted
    case live
    /// There's no default input, or it can't be muted and no Audio Hijack block is running.
    case unavailable
    /// The default input is muted, but these mics are in use and still live.
    case exposed([String])
    /// Muted, but the Audio Hijack block is only turning a live mic down.
    case lowered

    var isMuted: Bool {
        switch self {
        case .muted, .exposed, .lowered: return true
        case .live, .unavailable: return false
        }
    }
}

protocol AudioHardware: AnyObject {
    var defaultInputDevice: AudioDeviceID? { get }
    /// Physical mics only. Virtual devices carry app audio, or a physical mic that is listed itself.
    var inputDevices: [AudioDeviceID] { get }
    /// The physical mics that some app is recording from right now.
    func inputDevicesInUse(ignoringAudioHijack: Bool) -> [AudioDeviceID]
    /// Whether the Audio Hijack block has been told to be silent.
    var isBlockMuted: Bool { get set }
    var blockStatus: BlockStatus { get }
    func observeBlock(_ handler: @escaping () -> Void)
    func observeBlockRequests(_ handler: @escaping (Bool) -> Void)
    func uid(of device: AudioDeviceID) -> String
    func name(of device: AudioDeviceID) -> String
    func canSetMute(_ device: AudioDeviceID) -> Bool
    func isMuted(_ device: AudioDeviceID) -> Bool?
    func setMuted(_ muted: Bool, on device: AudioDeviceID)
    func canSetVolume(_ device: AudioDeviceID) -> Bool
    func volume(of device: AudioDeviceID) -> Float?
    func setVolume(_ volume: Float, on device: AudioDeviceID)
    /// Whether this is the built-in mic and the built-in speakers are playing.
    func sharesPlayingSpeakers(_ device: AudioDeviceID) -> Bool
    func observeDefaultInputDevice(_ handler: @escaping () -> Void)
    func observeInputDevices(_ handler: @escaping () -> Void)
    func observeDevice(_ device: AudioDeviceID?, _ handler: @escaping () -> Void)
}

/// Mutes every physical mic that allows it, and reports what is actually true of them.
/// `state` is always read back from the hardware, never assumed from a write.
/// Mics that appear or become the default while muted are muted too, and any we muted are kept muted.
/// Mics without any control can still be silenced inside Audio Hijack, by the Mute//Check block.
/// Main thread only.
final class AudioController {
    static let shared = AudioController(hardware: CoreAudioHardware(), defaults: .standard)

    private static let fallbackVolume: Float = 0.75
    private static let mutedByUsKey = "micsMutedByUs"

    private let hardware: AudioHardware
    private let defaults: UserDefaults
    private let after: (TimeInterval, @escaping () -> Void) -> Void
    private(set) var state: MicState = .unavailable
    /// Whether to mute the next input device. Survives devices that can't be muted.
    private var keepMuted = false
    private var observedDevice: AudioDeviceID?
    /// Set when we unmuted during a sound: macOS will bring the mute back when the sound ends.
    private var expectsRestoredMute = false
    private var isWaitingForSpeakers = false
    private var knownInputs: Set<AudioDeviceID> = []
    var onChange: ((MicState) -> Void)?
    /// The panel of the Audio Hijack block asked to mute or unmute.
    var onBlockRequest: ((Bool) -> Void)?

    /// UIDs of mics this app muted, so that unmuting leaves alone any the user muted themselves.
    /// Saved, because the mics stay muted if the app quits.
    private var mutedByUs: Set<String> {
        get { Set(defaults.stringArray(forKey: Self.mutedByUsKey) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Self.mutedByUsKey) }
    }

    init(
        hardware: AudioHardware,
        defaults: UserDefaults,
        after: @escaping (TimeInterval, @escaping () -> Void) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }
    ) {
        self.hardware = hardware
        self.defaults = defaults
        self.after = after
        knownInputs = Set(hardware.inputDevices)
        hardware.observeDefaultInputDevice { [weak self] in
            self?.refresh()
        }
        hardware.observeInputDevices { [weak self] in
            self?.refresh()
        }
        hardware.observeBlock { [weak self] in
            self?.refresh()
        }
        hardware.observeBlockRequests { [weak self] in
            self?.onBlockRequest?($0)
        }
        observeCurrentDevice()
        keepMuted = state.isMuted
    }

    func setMuted(_ muted: Bool) {
        // Settle a pending device switch first, so it can't override this request.
        refresh()
        guard let current = hardware.defaultInputDevice, state != .unavailable else { return }
        keepMuted = muted

        let others = hardware.inputDevices.filter { $0 != current }
        if muted {
            ([current] + others).forEach(mute)
            expectsRestoredMute = false
        } else {
            expectsRestoredMute = hardware.sharesPlayingSpeakers(current)
            write(false, to: current)
            mutedByUs.remove(hardware.uid(of: current))
            others.forEach(release)
        }
        updateBlock()
        publish(readState())
    }

    /// Mutes a mic, remembering that it was us unless it was muted already.
    private func mute(_ device: AudioDeviceID) {
        guard readMuted(device) == false else { return }
        write(true, to: device)
        if readMuted(device) == true { mutedByUs.insert(hardware.uid(of: device)) }
    }

    /// Unmutes a mic only if we were the one that muted it.
    private func release(_ device: AudioDeviceID) {
        if mutedByUs.remove(hardware.uid(of: device)) != nil { write(false, to: device) }
    }

    private func write(_ muted: Bool, to device: AudioDeviceID) {
        if hardware.canSetMute(device) {
            hardware.setMuted(muted, on: device)
        } else if hardware.canSetVolume(device) {
            setMutedByVolume(muted, on: device)
        }
    }

    /// For devices without a mute control: volume 0 is muted.
    private func setMutedByVolume(_ muted: Bool, on device: AudioDeviceID) {
        // Keyed by UID because device IDs change across reconnects.
        let key = "volumeBeforeMute.\(hardware.uid(of: device))"
        let current = hardware.volume(of: device) ?? 0

        if muted {
            if current > 0 { defaults.set(current, forKey: key) }
            hardware.setVolume(0, on: device)
        } else if current == 0 {
            let saved = defaults.float(forKey: key)
            hardware.setVolume(saved > 0 ? saved : Self.fallbackVolume, on: device)
        }
    }

    private func observeCurrentDevice() {
        observedDevice = hardware.defaultInputDevice
        hardware.observeDevice(observedDevice) { [weak self] in
            self?.refresh()
        }
        if keepMuted, let observedDevice { mute(observedDevice) }
        updateBlock()
        publish(readState())
    }

    /// Re-reads the hardware. Handles any notification, and is also polled while muted.
    func refresh() {
        let inputs = Set(hardware.inputDevices)
        let added = inputs.subtracting(knownInputs)
        knownInputs = inputs
        added.forEach(keepMuted ? mute : release)

        // macOS drops the built-in mic's mute whenever the built-in speakers start playing,
        // even for an alert sound. A mic we muted stays muted until we're asked to unmute it.
        if keepMuted {
            let ours = mutedByUs
            inputs.union([hardware.defaultInputDevice].compactMap { $0 })
                .filter { ours.contains(hardware.uid(of: $0)) }
                .forEach(mute)
        }

        // The old device can notify after the default has already moved on, so
        // check for a switch here rather than trusting which listener fired.
        guard hardware.defaultInputDevice == observedDevice else {
            expectsRestoredMute = false
            observeCurrentDevice()
            return
        }
        if expectsRestoredMute, let observedDevice, !settleRestoredMute(on: observedDevice) { return }

        let newState = readState()
        if newState != state, newState != .unavailable {
            keepMuted = newState.isMuted
        }
        updateBlock()
        publish(readState())
    }

    /// Undoes the mute that macOS restores when a sound ends, but not one from another app.
    /// Returns false while it's too early to tell which it is.
    private func settleRestoredMute(on device: AudioDeviceID) -> Bool {
        let isPlaying = hardware.sharesPlayingSpeakers(device)
        guard readMuted(device) == true else {
            expectsRestoredMute = isPlaying
            return true
        }
        guard isPlaying else {
            expectsRestoredMute = false
            write(false, to: device)
            return true
        }
        // The mute comes back just before the speakers report that they've stopped.
        if !isWaitingForSpeakers {
            isWaitingForSpeakers = true
            after(0.1) { [weak self] in
                guard let self else { return }
                isWaitingForSpeakers = false
                if hardware.sharesPlayingSpeakers(device) { expectsRestoredMute = false }
                refresh()
            }
        }
        return false
    }

    /// Keeps the Audio Hijack block in step with the default mic, however that was muted.
    private func updateBlock() {
        hardware.isBlockMuted = keepMuted || hardware.defaultInputDevice.flatMap(readMuted) == true
    }

    private func publish(_ newState: MicState) {
        guard newState != state else { return }
        state = newState
        onChange?(newState)
    }

    private func readState() -> MicState {
        guard let device = hardware.defaultInputDevice else { return .unavailable }
        let block = hardware.blockStatus
        // Without a control of its own, the mic can only be muted through the block.
        guard let muted = readMuted(device) ?? (block == .idle ? nil : keepMuted) else { return .unavailable }
        guard muted else { return .live }

        func liveMics(ignoringAudioHijack: Bool) -> [AudioDeviceID] {
            hardware.inputDevicesInUse(ignoringAudioHijack: ignoringAudioHijack).filter { readMuted($0) != true }
        }
        let live = liveMics(ignoringAudioHijack: block == .silent || block == .lowered)
        if !live.isEmpty { return .exposed(live.map(hardware.name).sorted()) }
        return block == .lowered && !liveMics(ignoringAudioHijack: false).isEmpty ? .lowered : .muted
    }

    /// Nil if the device has no control to mute it with.
    private func readMuted(_ device: AudioDeviceID) -> Bool? {
        if hardware.canSetMute(device) { return hardware.isMuted(device) }
        if hardware.canSetVolume(device) { return hardware.volume(of: device).map { $0 == 0 } }
        return nil
    }
}

/// The real Core Audio implementation of `AudioHardware`.
final class CoreAudioHardware: AudioHardware {
    private static let audioHijackBundleID = "com.rogueamoeba.audiohijack"

    private let signal = MuteSignal()
    private var defaultDeviceHandler: (() -> Void)?
    private var deviceListHandler: (() -> Void)?
    private var deviceHandler: (() -> Void)?
    private var observedDevice: AudioDeviceID?

    // A C function pointer (not a block) so that removal reliably matches.
    private static let listener: AudioObjectPropertyListenerProc = { objectID, _, _, context in
        guard let context else { return noErr }
        let hardware = Unmanaged<CoreAudioHardware>.fromOpaque(context).takeUnretainedValue()
        DispatchQueue.main.async {
            if objectID == AudioObjectID(kAudioObjectSystemObject) {
                // Both lead to the same refresh, so there's no need to tell them apart.
                hardware.defaultDeviceHandler?()
                hardware.deviceListHandler?()
            } else if objectID == hardware.observedDevice {
                hardware.deviceHandler?()
            }
        }
        return noErr
    }

    // Unretained: the only instance belongs to `AudioController.shared` and lives forever.
    private var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    var defaultInputDevice: AudioDeviceID? {
        var address = Self.defaultInputAddress
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        guard status == noErr, device != kAudioObjectUnknown else { return nil }
        return device
    }

    var inputDevices: [AudioDeviceID] {
        objects(kAudioHardwarePropertyDevices, of: AudioObjectID(kAudioObjectSystemObject)).filter(isPhysicalInput)
    }

    func inputDevicesInUse(ignoringAudioHijack: Bool) -> [AudioDeviceID] {
        let processes = objects(kAudioHardwarePropertyProcessObjectList, of: AudioObjectID(kAudioObjectSystemObject))
        var inUse: Set<AudioDeviceID> = []
        // Asks each process, because a device also counts as running when it only plays sound.
        for process in processes where number(kAudioProcessPropertyIsRunningInput, of: process) == 1 {
            if ignoringAudioHijack, string(kAudioProcessPropertyBundleID, of: process) == Self.audioHijackBundleID { continue }
            for device in objects(kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput, of: process) {
                // Apps may record through an aggregate; what matters is the mics inside it.
                let isAggregate = number(kAudioDevicePropertyTransportType, of: device) == kAudioDeviceTransportTypeAggregate
                inUse.formUnion(isAggregate ? objects(kAudioAggregateDevicePropertyActiveSubDeviceList, of: device) : [device])
            }
        }
        return inUse.filter(isPhysicalInput)
    }

    var isBlockMuted: Bool {
        get { signal.isMuted }
        set { signal.isMuted = newValue }
    }

    var blockStatus: BlockStatus { signal.status }

    func observeBlock(_ handler: @escaping () -> Void) {
        signal.observe(handler)
    }

    func observeBlockRequests(_ handler: @escaping (Bool) -> Void) {
        signal.observeRequests(handler)
    }

    private func isPhysicalInput(_ device: AudioDeviceID) -> Bool {
        let transport = number(kAudioDevicePropertyTransportType, of: device)
        return transport != kAudioDeviceTransportTypeVirtual
            && transport != kAudioDeviceTransportTypeAggregate
            && !objects(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput, of: device).isEmpty
    }

    func uid(of device: AudioDeviceID) -> String {
        string(kAudioDevicePropertyDeviceUID, of: device) ?? String(device)
    }

    func name(of device: AudioDeviceID) -> String {
        string(kAudioObjectPropertyName, of: device) ?? "Unknown mic"
    }

    private func string(_ selector: AudioObjectPropertySelector, of object: AudioObjectID) -> String? {
        var address = Self.globalAddress(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private func number(_ selector: AudioObjectPropertySelector, of object: AudioObjectID) -> UInt32? {
        var address = Self.globalAddress(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private func objects(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        of object: AudioObjectID
    ) -> [AudioObjectID] {
        var address = Self.globalAddress(selector)
        address.mScope = scope
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    func sharesPlayingSpeakers(_ device: AudioDeviceID) -> Bool {
        func isBuiltIn(_ device: AudioDeviceID) -> Bool {
            number(kAudioDevicePropertyTransportType, of: device) == kAudioDeviceTransportTypeBuiltIn
        }
        return isBuiltIn(device) && objects(kAudioHardwarePropertyDevices, of: AudioObjectID(kAudioObjectSystemObject)).contains {
            isBuiltIn($0)
                && !objects(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput, of: $0).isEmpty
                && number(kAudioDevicePropertyDeviceIsRunningSomewhere, of: $0) == 1
        }
    }

    func canSetMute(_ device: AudioDeviceID) -> Bool {
        !settableElements(kAudioDevicePropertyMute, on: device).isEmpty
    }

    /// Muted only if every control is muted; one live channel means the mic is live.
    func isMuted(_ device: AudioDeviceID) -> Bool? {
        let values = settableElements(kAudioDevicePropertyMute, on: device).map {
            read(kAudioDevicePropertyMute, element: $0, on: device, initial: UInt32(0))
        }
        guard !values.isEmpty, !values.contains(nil) else { return nil }
        return values.allSatisfy { $0 == 1 }
    }

    func setMuted(_ muted: Bool, on device: AudioDeviceID) {
        for element in settableElements(kAudioDevicePropertyMute, on: device) {
            write(kAudioDevicePropertyMute, element: element, on: device, value: UInt32(muted ? 1 : 0))
        }
    }

    func canSetVolume(_ device: AudioDeviceID) -> Bool {
        !settableElements(kAudioDevicePropertyVolumeScalar, on: device).isEmpty
    }

    /// The loudest channel, so that 0 means every channel is silent.
    func volume(of device: AudioDeviceID) -> Float? {
        let values = settableElements(kAudioDevicePropertyVolumeScalar, on: device).map {
            read(kAudioDevicePropertyVolumeScalar, element: $0, on: device, initial: Float32(0))
        }
        guard !values.contains(nil) else { return nil }
        return values.compactMap { $0 }.max()
    }

    func setVolume(_ volume: Float, on device: AudioDeviceID) {
        for element in settableElements(kAudioDevicePropertyVolumeScalar, on: device) {
            write(kAudioDevicePropertyVolumeScalar, element: element, on: device, value: Float32(volume))
        }
    }

    func observeDefaultInputDevice(_ handler: @escaping () -> Void) {
        defaultDeviceHandler = handler
        var address = Self.defaultInputAddress
        AudioObjectAddPropertyListener(AudioObjectID(kAudioObjectSystemObject), &address, Self.listener, context)
    }

    func observeInputDevices(_ handler: @escaping () -> Void) {
        deviceListHandler = handler
        var address = Self.globalAddress(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListener(AudioObjectID(kAudioObjectSystemObject), &address, Self.listener, context)
    }

    func observeDevice(_ device: AudioDeviceID?, _ handler: @escaping () -> Void) {
        if let observedDevice {
            for var address in Self.deviceAddresses {
                AudioObjectRemovePropertyListener(observedDevice, &address, Self.listener, context)
            }
        }
        observedDevice = device
        deviceHandler = handler
        if let device {
            for var address in Self.deviceAddresses {
                AudioObjectAddPropertyListener(device, &address, Self.listener, context)
            }
        }
    }

    private static func globalAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static let defaultInputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    private static let deviceAddresses = [kAudioDevicePropertyMute, kAudioDevicePropertyVolumeScalar].map {
        AudioObjectPropertyAddress(
            mSelector: $0,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementWildcard
        )
    }

    private func inputAddress(_ selector: AudioObjectPropertySelector, _ element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeInput, mElement: element)
    }

    /// The main element if the device has one for this property, otherwise its per-channel elements.
    private func settableElements(_ selector: AudioObjectPropertySelector, on device: AudioDeviceID) -> [AudioObjectPropertyElement] {
        func isSettable(_ element: AudioObjectPropertyElement) -> Bool {
            var address = inputAddress(selector, element)
            var settable: DarwinBoolean = false
            return AudioObjectHasProperty(device, &address)
                && AudioObjectIsPropertySettable(device, &address, &settable) == noErr
                && settable.boolValue
        }

        if isSettable(kAudioObjectPropertyElementMain) { return [kAudioObjectPropertyElementMain] }

        var address = inputAddress(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return [] }
        let buffers = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        let channels = buffers.reduce(0) { $0 + $1.mNumberChannels }

        guard channels > 0 else { return [] }
        return (1...channels).filter(isSettable)
    }

    private func read<T>(_ selector: AudioObjectPropertySelector, element: AudioObjectPropertyElement, on device: AudioDeviceID, initial: T) -> T? {
        var address = inputAddress(selector, element)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0)
        }
        return status == noErr ? value : nil
    }

    private func write<T>(_ selector: AudioObjectPropertySelector, element: AudioObjectPropertyElement, on device: AudioDeviceID, value: T) {
        var address = inputAddress(selector, element)
        var value = value
        let status = withUnsafePointer(to: &value) {
            AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<T>.size), $0)
        }
        if status != noErr {
            print("Error setting audio property \(selector): \(status)")
        }
    }
}
