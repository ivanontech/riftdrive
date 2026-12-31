import Foundation
import CoreAudio
import CryptoKit

// Keeps how loud the owner was, for the next Talk and after a restart. One number and a date for each microphone, on this Mac only, never sent.
// No sound, no words, and nothing that tells one voice from another: it is loudness, not a voice print.
enum VoiceMemory {
    static let key = "voice.levels", most = 8
    private static func all(_ d: UserDefaults) -> [String: [Double]] { (d.dictionary(forKey: key) ?? [:]).compactMapValues { $0 as? [Double] }.filter { $0.value.count == 2 && $0.value.allSatisfy(\.isFinite) && (-85.0 ... 0).contains($0.value[0]) } }
    static func load(_ mic: String, _ d: UserDefaults = .standard) -> Double? { mic.isEmpty ? nil : all(d)[mic]?[0] }
    static func save(_ db: Double, _ mic: String, at date: Date = Date(), _ d: UserDefaults = .standard) {
        guard !mic.isEmpty, db.isFinite, (-85.0 ... 0).contains(db) else { return }
        var l = all(d); l[mic] = [(db * 10).rounded() / 10, date.timeIntervalSince1970.rounded()]
        while l.count > most, let old = l.min(by: { $0.value[1] < $1.value[1] }) { l[old.key] = nil }
        d.set(l, forKey: key)
    }
    /// What was saved in this Talk came from somebody else: the number from before comes back, or none.
    static func undo(to before: Double?, _ mic: String, _ d: UserDefaults = .standard) {
        if let before { save(before, mic, d) } else { var l = all(d); if l.removeValue(forKey: mic) != nil { d.set(l, forKey: key) } }
    }
    static func forget(_ d: UserDefaults = .standard) { d.removeObject(forKey: key) }
    /// A short code for the microphone in use, so its serial number is not written down. Other microphones, and macOS's voice isolation, have other levels.
    static func mic(reduced: Bool) -> String { device().map { name(uid: $0, reduced: reduced) } ?? "" }
    static func name(uid: String, reduced: Bool) -> String { SHA256.hash(data: Data(uid.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined() + (reduced ? "-r" : "") }
    /// Only asks macOS which input is chosen. Opens nothing and needs no permission.
    private static func device() -> String? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        a.mSelector = kAudioDevicePropertyDeviceUID; var uid: Unmanaged<CFString>?; size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &uid) == noErr else { return nil }
        return uid?.takeRetainedValue() as String?
    }
}
