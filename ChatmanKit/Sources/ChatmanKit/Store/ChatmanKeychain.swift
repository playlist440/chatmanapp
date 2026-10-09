import Foundation
import Security

/// The small secrets of a device paired with Chatman Thuis, each in the keychain on this
/// device only: never in iCloud Keychain, never in a backup.
public enum ChatmanKeychain {

    private static let service = "com.example.Chatman.thuis"

    /// The keychain group shared with the notification extension, when the build has one.
    ///
    /// Read from the app's Info.plist (`ChatmanKeychainGroup`). Only a build with a paid
    /// developer account fills it in; without it every item stays in the app's own group,
    /// which is all a build without notifications needs.
    public static var sharedGroup: String? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "ChatmanKeychainGroup") as? String,
              !group.isEmpty, !group.hasPrefix("$(")
        else { return nil }
        return group
    }

    // MARK: - Items

    static func data(_ account: String, group: String? = nil) -> Data? {
        var query = baseQuery(account, group: group)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    @discardableResult
    static func set(_ data: Data?, for account: String, group: String? = nil) -> Bool {
        SecItemDelete(baseQuery(account, group: group) as CFDictionary)
        guard let data else { return true }
        var query = baseQuery(account, group: group)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    private static func baseQuery(_ account: String, group: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if let group { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    // MARK: - This device's ID

    /// The ID this installation goes by, made once and kept.
    ///
    /// Saved before it is first used, so a pairing whose answer got lost on the way is simply
    /// replaced by the next one with the same ID — rather than leaving a ghost device in the
    /// list that nobody has the key for.
    public static func deviceID() -> String {
        if let stored = data("deviceID").flatMap({ String(data: $0, encoding: .utf8) }), isDeviceID(stored) {
            return stored
        }
        let made = randomID()
        set(Data(made.utf8), for: "deviceID")
        return made
    }

    /// The ID the watch of this iPhone goes by. Made on the phone, kept on the phone.
    public static func watchDeviceID() -> String {
        if let stored = data("watchDeviceID").flatMap({ String(data: $0, encoding: .utf8) }), isDeviceID(stored) {
            return stored
        }
        let made = randomID()
        set(Data(made.utf8), for: "watchDeviceID")
        return made
    }

    /// 8 to 64 characters of `[A-Za-z0-9_-]`.
    public static func isDeviceID(_ id: String) -> Bool {
        (8...64).contains(id.count)
            && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    static func randomID(length: Int = 16) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in alphabet.randomElement(using: &generator)! })
    }

    // MARK: - The watch's key, kept on the phone

    /// The package last handed to the watch, so the phone can hand it over again after a
    /// restart without making a new key: each new key revokes the previous one.
    public static var watchPackage: Data? {
        get { data("watchPackage") }
        set { set(newValue, for: "watchPackage") }
    }

    // MARK: - Notification keys

    /// The keys notifications are opened with: the newest first, then the one before it, for
    /// a notification that was already on its way when the key changed.
    public static func pushKeys() -> [Data] {
        ["pushKey", "pushKeyPrevious"].compactMap { data($0, group: sharedGroup) }
    }

    /// Makes a new key and keeps the current one as the previous, until the server has the new.
    public static func makePushKey() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let key = Data(bytes)
        if let current = data("pushKey", group: sharedGroup) {
            set(current, for: "pushKeyPrevious", group: sharedGroup)
        }
        set(key, for: "pushKey", group: sharedGroup)
        return key
    }

    /// The server has the new key: the previous one has had its time.
    public static func confirmPushKey() {
        set(nil, for: "pushKeyPrevious", group: sharedGroup)
    }

    /// Everything of this pairing, gone. The device ID stays: pairing again with the same ID
    /// keeps the same Matrix device on the server.
    public static func forgetPairing() {
        set(nil, for: "watchPackage")
        set(nil, for: "pushKey", group: sharedGroup)
        set(nil, for: "pushKeyPrevious", group: sharedGroup)
    }
}
