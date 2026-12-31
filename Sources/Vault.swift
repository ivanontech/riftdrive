import Foundation
import CryptoKit
import Security

/// Encrypts what riftdrive keeps on this Mac: AES-256-GCM, with a random key in the owner's login Keychain.
/// macOS made the key for this app alone; another app has to ask. If the key cannot be used, nothing is written: there is no plain fallback.
/// It protects a copied file, a backup or another account. It cannot protect against someone using this unlocked Mac account.
final class Vault: @unchecked Sendable {
    enum Key { case ready(SymmetricKey), missing, blocked(OSStatus) }
    static let shared = Vault(find: Vault.keychainKey, make: Vault.newKeychainKey)
    static let head = Data("ODV1".utf8), extra = 4 + 12 + 16
    static let locked = "riftdrive could not use its storage key in the Keychain, so nothing was saved. Your work stays here until you quit."
    private let lock = NSLock(), find: () -> Key, make: () -> Key
    private var kept: SymmetricKey?
    init(find: @escaping () -> Key, make: @escaping () -> Key) { self.find = find; self.make = make }

    private func key(create: Bool) -> SymmetricKey? {
        lock.lock(); defer { lock.unlock() }
        if let kept { return kept }
        switch find() {
        case .ready(let k): kept = k
        case .missing: if create, case .ready(let k) = make() { kept = k }   // only when macOS says there is none, never after a refusal
        case .blocked: break
        }
        return kept
    }
    static func sealed(_ d: Data) -> Bool { d.starts(with: head) }
    /// `name` is bound in, so one file cannot be passed off as another.
    func seal(_ d: Data, _ name: String) -> Data? {
        guard let k = key(create: true), let box = try? AES.GCM.seal(d, using: k, authenticating: Data(name.utf8)), let c = box.combined else { return nil }
        return Self.head + c
    }
    func open(_ d: Data, _ name: String) -> Data? {
        guard Self.sealed(d), let k = key(create: false), let box = try? AES.GCM.SealedBox(combined: Data(d.dropFirst(Self.head.count))) else { return nil }
        return try? AES.GCM.open(box, using: k, authenticating: Data(name.utf8))
    }

    // MARK: Keychain
    private static let item: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: OwnStore.name + " local storage", kSecAttrAccount: "file key v1"]
    private static func keychainKey() -> Key {
        var q = item, out: CFTypeRef?; q[kSecReturnData] = true; q[kSecMatchLimit] = kSecMatchLimitOne
        let s = SecItemCopyMatching(q as CFDictionary, &out)
        if s == errSecItemNotFound { return .missing }
        guard s == errSecSuccess, let d = out as? Data, d.count == 32 else { return .blocked(s) }
        return .ready(SymmetricKey(data: d))
    }
    private static func newKeychainKey() -> Key {
        let k = SymmetricKey(size: .bits256); var q = item
        q[kSecValueData] = k.withUnsafeBytes { Data($0) }; q[kSecAttrSynchronizable] = false; q[kSecAttrLabel] = OwnStore.name + " local storage"
        q[kSecAttrDescription] = "encryption key"; q[kSecAttrComment] = "Unlocks the conversations, memories and queue riftdrive keeps on this Mac. Deleting it makes them unreadable."
        let s = SecItemAdd(q as CFDictionary, nil)
        return s == errSecSuccess ? .ready(k) : .blocked(s)
    }
}
