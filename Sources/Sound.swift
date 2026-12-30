import AudioToolbox
import CoreAudio

/// 지금 소리가 나가는 장치의 음량. HDMI 처럼 맥이 조절하지 못하는 출력이면 `level` 이 nil 이다.
enum Sound {
    static var level: Float? {
        guard let device, settable(device, volume) else { return nil }
        var address = volume, value = Float(0), size = UInt32(MemoryLayout<Float>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static func set(_ value: Float) {
        guard let device else { return }
        var address = volume, value = min(max(value, 0), 1)
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float>.size), &value)
    }

    static var canMute: Bool { device.map { settable($0, mute) } ?? false }

    static var muted: Bool {
        get {
            guard let device else { return false }
            var address = mute, value = UInt32(0), size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr && value != 0
        }
        set {
            guard let device, settable(device, mute) else { return }
            var address = mute, value = UInt32(newValue ? 1 : 0)
            AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
        }
    }

    private static let volume = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
    private static let mute = address(kAudioDevicePropertyMute)

    private static func address(
        _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static var device: AudioDeviceID? {
        var address = address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
        var id = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return status == noErr && id != 0 ? id : nil
    }

    private static func settable(_ device: AudioDeviceID, _ property: AudioObjectPropertyAddress) -> Bool {
        var address = property, yes = DarwinBoolean(false)
        return AudioObjectHasProperty(device, &address)
            && AudioObjectIsPropertySettable(device, &address, &yes) == noErr && yes.boolValue
    }
}
