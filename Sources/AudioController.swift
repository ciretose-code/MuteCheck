import CoreAudio
import Foundation

enum MicState: Equatable {
    /// Every mic in use is muted.
    case muted
    case live
    /// The default input can't be muted, or there isn't one.
    case unavailable
    /// The default input is muted, but these mics are in use and still live.
    case exposed([String])

    var isMuted: Bool {
        switch self {
        case .muted, .exposed: return true
        case .live, .unavailable: return false
        }
    }
}

protocol AudioHardware: AnyObject {
    var defaultInputDevice: AudioDeviceID? { get }
    /// Physical mics only. Virtual devices carry app audio, or a physical mic that is listed itself.
    var inputDevices: [AudioDeviceID] { get }
    /// The physical mics that some app is recording from right now.
    var inputDevicesInUse: [AudioDeviceID] { get }
    func uid(of device: AudioDeviceID) -> String
    func name(of device: AudioDeviceID) -> String
    func canSetMute(_ device: AudioDeviceID) -> Bool
    func isMuted(_ device: AudioDeviceID) -> Bool?
    func setMuted(_ muted: Bool, on device: AudioDeviceID)
    func canSetVolume(_ device: AudioDeviceID) -> Bool
    func volume(of device: AudioDeviceID) -> Float?
    func setVolume(_ volume: Float, on device: AudioDeviceID)
    func observeDefaultInputDevice(_ handler: @escaping () -> Void)
    func observeInputDevices(_ handler: @escaping () -> Void)
    func observeDevice(_ device: AudioDeviceID?, _ handler: @escaping () -> Void)
}

/// Mutes every physical mic that allows it, and reports what is actually true of them.
/// `state` is always read back from the hardware, never assumed from a write.
/// Mics that appear or become the default while muted are muted too.
/// Main thread only.
final class AudioController {
    static let shared = AudioController(hardware: CoreAudioHardware(), defaults: .standard)

    private static let fallbackVolume: Float = 0.75
    private static let mutedByUsKey = "micsMutedByUs"

    private let hardware: AudioHardware
    private let defaults: UserDefaults
    private(set) var state: MicState = .unavailable
    /// Whether to mute the next input device. Survives devices that can't be muted.
    private var keepMuted = false
    private var observedDevice: AudioDeviceID?
    private var knownInputs: Set<AudioDeviceID> = []
    var onChange: ((MicState) -> Void)?

    /// UIDs of mics this app muted, so that unmuting leaves alone any the user muted themselves.
    /// Saved, because the mics stay muted if the app quits.
    private var mutedByUs: Set<String> {
        get { Set(defaults.stringArray(forKey: Self.mutedByUsKey) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Self.mutedByUsKey) }
    }

    init(hardware: AudioHardware, defaults: UserDefaults) {
        self.hardware = hardware
        self.defaults = defaults
        knownInputs = Set(hardware.inputDevices)
        hardware.observeDefaultInputDevice { [weak self] in
            self?.refresh()
        }
        hardware.observeInputDevices { [weak self] in
            self?.refresh()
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
        } else {
            write(false, to: current)
            mutedByUs.remove(hardware.uid(of: current))
            others.forEach(release)
        }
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
        publish(readState())
    }

    /// Re-reads the hardware. Handles any notification, and is also polled while muted.
    func refresh() {
        let inputs = Set(hardware.inputDevices)
        let added = inputs.subtracting(knownInputs)
        knownInputs = inputs
        added.forEach(keepMuted ? mute : release)

        // The old device can notify after the default has already moved on, so
        // check for a switch here rather than trusting which listener fired.
        guard hardware.defaultInputDevice == observedDevice else {
            observeCurrentDevice()
            return
        }
        let newState = readState()
        if newState != state, newState != .unavailable {
            keepMuted = newState.isMuted
        }
        publish(newState)
    }

    private func publish(_ newState: MicState) {
        guard newState != state else { return }
        state = newState
        onChange?(newState)
    }

    private func readState() -> MicState {
        guard let device = hardware.defaultInputDevice, let muted = readMuted(device) else { return .unavailable }
        guard muted else { return .live }

        let live = hardware.inputDevicesInUse.filter { readMuted($0) != true }
        return live.isEmpty ? .muted : .exposed(live.map(hardware.name).sorted())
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

    var inputDevicesInUse: [AudioDeviceID] {
        let processes = objects(kAudioHardwarePropertyProcessObjectList, of: AudioObjectID(kAudioObjectSystemObject))
        var inUse: Set<AudioDeviceID> = []
        // Asks each process, because a device also counts as running when it only plays sound.
        for process in processes where number(kAudioProcessPropertyIsRunningInput, of: process) == 1 {
            for device in objects(kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput, of: process) {
                // Apps may record through an aggregate; what matters is the mics inside it.
                let isAggregate = number(kAudioDevicePropertyTransportType, of: device) == kAudioDeviceTransportTypeAggregate
                inUse.formUnion(isAggregate ? objects(kAudioAggregateDevicePropertyActiveSubDeviceList, of: device) : [device])
            }
        }
        return inUse.filter(isPhysicalInput)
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
