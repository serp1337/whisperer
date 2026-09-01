import AudioToolbox
import CoreAudio
import Foundation

/// One selectable microphone.
///
/// Identity is the CoreAudio UID, not the `AudioDeviceID`: device IDs are handed out per
/// boot and change when a device is unplugged and plugged back in, so persisting one
/// would silently point at the wrong microphone later. Names are not unique either —
/// two identical headsets produce two identical names.
struct AudioInputDevice: Identifiable, Hashable {
    let id: String      // UID
    let deviceID: AudioDeviceID
    let name: String
}

enum AudioDevices {
    // MARK: - Enumeration

    /// Every device that can actually capture, newest CoreAudio order preserved.
    static func inputs() -> [AudioInputDevice] {
        allDeviceIDs().compactMap { id in
            guard inputChannelCount(id) > 0,
                  let uid = uid(of: id),
                  let name = name(of: id)
            else { return nil }
            return AudioInputDevice(id: uid, deviceID: id, name: name)
        }
    }

    /// Resolves a stored UID back to a live device, or nil when it is not plugged in.
    static func deviceID(forUID uid: String) -> AudioDeviceID? {
        inputs().first { $0.id == uid }?.deviceID
    }

    static func displayName(forUID uid: String) -> String? {
        inputs().first { $0.id == uid }?.name
    }

    /// What the system would pick on its own — shown in the UI so "system default" is
    /// never an opaque choice.
    static func systemDefaultInputName() -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return name(of: deviceID)
    }

    // MARK: - Selection

    enum SelectionError: LocalizedError {
        case notFound(uid: String)
        case unitUnavailable
        case rejected(OSStatus)

        var errorDescription: String? {
            switch self {
            case .notFound:
                return "выбранный микрофон не подключён"
            case .unitUnavailable:
                return "аудиодвижок не отдал input unit"
            case .rejected(let status):
                return "CoreAudio отклонил устройство (\(status))"
            }
        }
    }

    /// Points an idle `AVAudioEngine`'s input at a specific device.
    ///
    /// Must be called while the engine is stopped and before the input format is read —
    /// the format belongs to the device, so reading it first caches the wrong one.
    static func setInput(uid: String, on inputUnit: AudioUnit?) throws {
        guard let deviceID = deviceID(forUID: uid) else { throw SelectionError.notFound(uid: uid) }
        guard let inputUnit else { throw SelectionError.unitUnavailable }

        var value = deviceID
        let status = AudioUnitSetProperty(
            inputUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &value,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else { throw SelectionError.rejected(status) }
    }

    // MARK: - CoreAudio plumbing

    private static func allDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size
        ) == noErr, size > 0 else { return [] }

        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids
        ) == noErr else { return [] }
        return ids
    }

    /// Channels on the input scope. Zero means the device is output-only.
    private static func inputChannelCount(_ deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }

        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, raw) == noErr else { return 0 }

        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func uid(of deviceID: AudioDeviceID) -> String? {
        string(deviceID, selector: kAudioDevicePropertyDeviceUID)
    }

    private static func name(of deviceID: AudioDeviceID) -> String? {
        string(deviceID, selector: kAudioObjectPropertyName)
    }

    private static func string(_ deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        // CoreAudio hands back a +1 retained CFStringRef, so it has to come out through
        // `Unmanaged` and be released with `takeRetainedValue`. Reading it straight into a
        // `CFString` variable both trips the compiler and leaks the string.
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr,
              let result = value?.takeRetainedValue() as String?
        else { return nil }
        return result.isEmpty ? nil : result
    }
}
