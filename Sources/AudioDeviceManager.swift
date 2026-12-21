import AVFoundation
import Foundation

struct AudioInputDevice: Identifiable, Hashable {
    var id: String { uid }
    let uid: String
    let name: String
}

final class AudioDeviceManager {
    static func listInputDevices() -> [AudioInputDevice] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        return discovery.devices
            .filter { dev in
                !dev.localizedName.hasPrefix("CADefaultDeviceAggregate") &&
                !dev.uniqueID.hasPrefix("CADefaultDeviceAggregate")
            }
            .map { AudioInputDevice(uid: $0.uniqueID, name: $0.localizedName) }
    }

    static func defaultInputDevice() -> AudioInputDevice? {
        guard let dev = AVCaptureDevice.default(for: .audio) else { return nil }
        return AudioInputDevice(uid: dev.uniqueID, name: dev.localizedName)
    }

    static func captureDevice(forUID uid: String?) -> AVCaptureDevice? {
        if let uid = uid, !uid.isEmpty, let specific = AVCaptureDevice(uniqueID: uid) {
            return specific
        }
        return AVCaptureDevice.default(for: .audio)
    }

    static func activeDeviceDisplayName(preferredUID: String?) -> String {
        if let uid = preferredUID, !uid.isEmpty,
           let dev = AVCaptureDevice(uniqueID: uid) {
            return dev.localizedName
        }
        if let def = defaultInputDevice() {
            return "系统默认（\(def.name)）"
        }
        return "系统默认"
    }
}
