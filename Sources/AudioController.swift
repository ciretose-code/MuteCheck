import CoreAudio
import Foundation

enum MicState { case muted, live, unavailable }

protocol AudioHardware: AnyObject {
    var defaultInputDevice: AudioDeviceID? { get }
    func uid(of device: AudioDeviceID) -> String
    func canSetMute(_ device: AudioDeviceID) -> Bool
    func isMuted(_ device: AudioDeviceID) -> Bool?
    func setMuted(_ muted: Bool, on device: AudioDeviceID)
    func canSetVolume(_ device: AudioDeviceID) -> Bool
    func volume(of device: AudioDeviceID) -> Float?
    func setVolume(_ volume: Float, on device: AudioDeviceID)
    func observeDefaultInputDevice(_ handler: @escaping () -> Void)
    func observeDevice(_ device: AudioDeviceID?, _ handler: @escaping () -> Void)
}

/// Tracks the default input device and reports what is actually true of it.
/// `state` is always read back from the hardware, never assumed from a write.
/// If the user was muted, a newly selected input device is muted too.
/// Main thread only.
final class AudioController {
    static let shared = AudioController(hardware: CoreAudioHardware(), defaults: .standard)

    private static let fallbackVolume: Float = 0.75

    private let hardware: AudioHardware
    private let defaults: UserDefaults
    private(set) var state: MicState = .unavailable
    /// Whether to mute the next input device. Survives devices that can't be muted.
    private var keepMuted = false
    private var observedDevice: AudioDeviceID?
    var onChange: ((MicState) -> Void)?

    init(hardware: AudioHardware, defaults: UserDefaults) {
        self.hardware = hardware
        self.defaults = defaults
        hardware.observeDefaultInputDevice { [weak self] in
            self?.refresh()
        }
        observeCurrentDevice()
        keepMuted = state == .muted
    }

    func setMuted(_ muted: Bool) {
        // Settle a pending device switch first, so it can't override this request.
        refresh()
        guard let device = hardware.defaultInputDevice, state != .unavailable else { return }
        keepMuted = muted
        write(muted, to: device)
        publish(readState())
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
        if keepMuted, let observedDevice {
            write(true, to: observedDevice)
        }
        publish(readState())
    }

    /// Handles any hardware notification.
    private func refresh() {
        // The old device can notify after the default has already moved on, so
        // check for a switch here rather than trusting which listener fired.
        guard hardware.defaultInputDevice == observedDevice else {
            observeCurrentDevice()
            return
        }
        let newState = readState()
        if newState != state, newState != .unavailable {
            keepMuted = newState == .muted
        }
        publish(newState)
    }

    private func publish(_ newState: MicState) {
        guard newState != state else { return }
        state = newState
        onChange?(newState)
    }

    private func readState() -> MicState {
        guard let device = hardware.defaultInputDevice else { return .unavailable }

        let muted: Bool?
        if hardware.canSetMute(device) {
            muted = hardware.isMuted(device)
        } else if hardware.canSetVolume(device) {
            muted = hardware.volume(of: device).map { $0 == 0 }
        } else {
            muted = nil
        }

        guard let muted else { return .unavailable }
        return muted ? .muted : .live
    }
}

/// The real Core Audio implementation of `AudioHardware`.
final class CoreAudioHardware: AudioHardware {
    private var defaultDeviceHandler: (() -> Void)?
    private var deviceHandler: (() -> Void)?
    private var observedDevice: AudioDeviceID?

    // A C function pointer (not a block) so that removal reliably matches.
    private static let listener: AudioObjectPropertyListenerProc = { objectID, _, _, context in
        guard let context else { return noErr }
        let hardware = Unmanaged<CoreAudioHardware>.fromOpaque(context).takeUnretainedValue()
        DispatchQueue.main.async {
            if objectID == AudioObjectID(kAudioObjectSystemObject) {
                hardware.defaultDeviceHandler?()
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

    func uid(of device: AudioDeviceID) -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid)
        guard status == noErr, let uid else { return String(device) }
        return uid.takeRetainedValue() as String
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
