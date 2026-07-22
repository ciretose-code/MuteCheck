import CoreAudio
import Foundation

class AudioController {
    static let shared = AudioController()
    
    var muteChangeListener: ((Bool) -> Void)?
    
    var defaultInputDevice: AudioDeviceID {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = 0
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(UInt32(kAudioObjectSystemObject), &propertyAddress, 0, nil, &dataSize, &deviceID)
        if status != noErr {
            print("Error getting default input device")
        }
        return deviceID
    }

    var isMuted: Bool {
        get {
            let deviceID = defaultInputDevice
            var propertyAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var isMutedValue: UInt32 = 0
            var dataSize = UInt32(MemoryLayout<UInt32>.size)
            let status = AudioObjectGetPropertyData(deviceID, &propertyAddress, 0, nil, &dataSize, &isMutedValue)
            if status != noErr {
                print("Error getting mute state: \(status)")
                return false
            }
            return isMutedValue == 1
        }
        set {
            let deviceID = defaultInputDevice
            var propertyAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var isMutedValue: UInt32 = newValue ? 1 : 0
            let dataSize = UInt32(MemoryLayout<UInt32>.size)
            let status = AudioObjectSetPropertyData(deviceID, &propertyAddress, 0, nil, dataSize, &isMutedValue)
            if status != noErr {
                print("Error setting mute state: \(status)")
            } else {
                muteChangeListener?(newValue)
            }
        }
    }
}
