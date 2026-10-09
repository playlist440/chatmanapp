import Foundation
import CryptoKit

// Deliberately Foundation and CryptoKit only. The notification extension compiles this very
// file on its own, without the rest of ChatmanKit: an extension has a small memory budget and
// thirty seconds, and opening a notification needs nothing more than this.

/// What Chatman Thuis puts inside a notification, once it's opened.
///
/// The notification itself carries nothing readable: no name, no room, no server. Only `c`, a
/// block sealed with AES-256-GCM under a key this device made and gave to its own server.
public struct PushEnvelope: Decodable, Equatable, Sendable {

    /// What happened: `msg`, `invite`, `bundle`, `read`, `system` or `ping`.
    public let kind: String
    /// The room, for everything but `ping` and `system`.
    public let room: String?
    /// The event, for a single message.
    public let event: String?
    /// The title and body, as much as the chosen preview allows.
    public let title: String?
    public let body: String?
    /// The number for the app icon.
    public let count: Int?
    /// When, in milliseconds since 1970.
    public let timestamp: Int64?

    enum CodingKeys: String, CodingKey {
        case kind = "k"
        case room = "r"
        case event = "e"
        case title = "t"
        case body = "b"
        case count = "n"
        case timestamp = "ts"
    }

    /// The only version of the block this app understands.
    public static let version = 1

    public enum OpenError: Error, Equatable {
        case unknownVersion
        case notBase64
        case noKeyFits
        case unreadable
    }

    /// Opens `c` with the first key that fits. Keys are tried newest first: a notification
    /// sent just before the key changed is still sealed with the previous one.
    public static func open(_ sealed: String, version: Int?, keys: [Data]) throws(OpenError) -> PushEnvelope {
        guard version == Self.version else { throw .unknownVersion }
        guard let combined = Data(base64Encoded: sealed) else { throw .notBase64 }

        for key in keys where key.count == 32 {
            guard let plain = try? openBlock(combined, key: key) else { continue }
            // The block is padded with spaces to a fixed size; JSON doesn't mind them.
            guard let envelope = try? JSONDecoder().decode(PushEnvelope.self, from: plain) else {
                throw .unreadable
            }
            return envelope
        }
        throw .noKeyFits
    }

    /// AES-256-GCM over nonce (12) + ciphertext + tag (16), without additional data.
    public static func openBlock(_ combined: Data, key: Data) throws -> Data {
        let box = try AES.GCM.SealedBox(combined: combined)
        return try AES.GCM.open(box, using: SymmetricKey(data: key))
    }

    /// Reads `v` and `c` from a notification's payload.
    public static func open(userInfo: [AnyHashable: Any], keys: [Data]) throws(OpenError) -> PushEnvelope {
        let version = (userInfo["v"] as? Int) ?? (userInfo["v"] as? NSNumber)?.intValue
        guard let sealed = userInfo["c"] as? String else { throw .notBase64 }
        return try open(sealed, version: version, keys: keys)
    }

    // MARK: - What to show

    /// A short, stable name for a room's notifications to be grouped and replaced under, made
    /// on the device so the room ID itself never becomes part of what iOS stores about it.
    public static func thread(for room: String) -> String {
        let digest = SHA256.hash(data: Data(("chatman.thread." + room).utf8))
        return "chatman." + digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// `chatman://room/<room>?event=<event>`, both fully percent-encoded.
    public var link: URL? {
        guard let room else { return nil }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let encodedRoom = room.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        var string = "chatman://room/\(encodedRoom)"
        if let event, let encodedEvent = event.addingPercentEncoding(withAllowedCharacters: allowed) {
            string += "?event=\(encodedEvent)"
        }
        return URL(string: string)
    }

    /// Whether this one replaces what's shown rather than adding to it: a read marker takes
    /// notifications away, and a ping replaces every earlier one with itself.
    public var clearsRoom: Bool { kind == "read" }
    public var isPing: Bool { kind == "ping" }
}
