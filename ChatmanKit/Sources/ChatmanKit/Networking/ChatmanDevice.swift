import Foundation
#if canImport(Network)
import Network
#endif

/// Who this device is to a Chatman Thuis server.
///
/// A device paired with Chatman Thuis never holds a Matrix token or a Nextcloud password. It
/// holds a key of its own (`cmt_…`) and sends it with its ID and name on every request. The
/// server adds the Matrix token itself.
public struct ChatmanDevice: Sendable, Hashable, Codable {
    public let deviceID: String
    public var deviceName: String

    public init(deviceID: String, deviceName: String) {
        self.deviceID = deviceID
        self.deviceName = deviceName
    }

    /// The device name as it goes in `X-Chatman-Device-Name`, or `nil` to leave it out.
    ///
    /// At most 64 characters, without control characters. A name with anything outside ASCII
    /// in it ("iPhone van Zoë") is percent-encoded: the proxy in front of Nextcloud refuses a
    /// header with raw bytes outside ASCII, and the server decodes it again. A `%` is encoded
    /// too, so a name that happens to contain one is never read as an escape.
    public static func headerValue(for name: String) -> String? {
        let cleaned = String(String.UnicodeScalarView(
            name.unicodeScalars.filter { !$0.properties.generalCategory.isControl }
        )).trimmingCharacters(in: .whitespaces)

        let limited = String(String.UnicodeScalarView(cleaned.unicodeScalars.prefix(64)))
            .trimmingCharacters(in: .whitespaces)
        guard !limited.isEmpty else { return nil }

        let plain = limited.unicodeScalars.allSatisfy { $0.isASCII && $0 != "%" }
        if plain { return limited }

        var allowed = CharacterSet()
        allowed.insert(charactersIn: Unicode.Scalar(0x20)!...Unicode.Scalar(0x7E)!)
        allowed.remove("%")
        return limited.addingPercentEncoding(withAllowedCharacters: allowed)
    }
}

private extension Unicode.GeneralCategory {
    var isControl: Bool {
        switch self {
        case .control, .format, .lineSeparator, .paragraphSeparator: true
        default: false
        }
    }
}

/// Which of the server's two addresses to use: the one at home, or the one from outside.
///
/// Both are kept and the app chooses for itself; there is no discovery. It starts with the one
/// that last worked, tries the other once when a request can't get through at all, and keeps
/// whichever answered. A reference type, shared by every copy of the client for one pairing,
/// so what one request learns the next one knows.
public final class ChatmanRoute: @unchecked Sendable {

    public let internalAddress: URL?
    public private(set) var externalAddress: URL?

    private let lock = NSLock()
    private var preferred: URL
    private var externalRefusedUntil: Date?
    private let storageKey: String

    #if os(iOS) && canImport(Network)
    private var monitor: NWPathMonitor?
    private var lastInterfaces: [NWInterface.InterfaceType]?
    #endif

    public init(home: URL?, outside: URL?, storageKey: String) {
        self.internalAddress = home
        self.externalAddress = outside
        self.storageKey = "chatman.route." + storageKey
        let remembered = UserDefaults.standard.string(forKey: self.storageKey).flatMap(URL.init(string:))
        let candidates = [home, outside].compactMap { $0 }
        self.preferred = remembered.flatMap { candidates.contains($0) ? $0 : nil }
            ?? home ?? outside ?? URL(string: "https://invalid.invalid")!
    }

    /// The address to try first.
    public var current: URL {
        lock.withLock { preferred }
    }

    /// The other address, when there is one worth trying.
    public var alternate: URL? {
        lock.withLock {
            let other = preferred == internalAddress ? usableExternal : internalAddress
            return other == preferred ? nil : other
        }
    }

    private var usableExternal: URL? {
        if let until = externalRefusedUntil, until > .now { return nil }
        return externalAddress
    }

    /// The address answered: start there next time.
    public func noteWorked(_ address: URL) {
        lock.withLock {
            guard preferred != address else { return }
            preferred = address
            UserDefaults.standard.set(address.absoluteString, forKey: storageKey)
        }
    }

    /// The server said this device may not come in from outside. Back home, and don't try
    /// the outside address again for a while: until the network changes on a phone, a quarter
    /// of an hour on a watch.
    public func refuseExternal() {
        lock.withLock {
            externalRefusedUntil = .now.addingTimeInterval(15 * 60)
            if let internalAddress { preferred = internalAddress }
        }
    }

    /// Starts again from home, as after arriving on a different network.
    public func preferInternal() {
        lock.withLock {
            externalRefusedUntil = nil
            if let internalAddress { preferred = internalAddress }
        }
    }

    /// Whether `address` is the outside one.
    public func isExternal(_ address: URL) -> Bool {
        address == externalAddress && address != internalAddress
    }

    /// On the iPhone: a new network means starting at home again, where the fast path is.
    /// Not on the watch, where the path monitor never reports a usable network for an
    /// ordinary app; there the address only changes after a request fails.
    public func followNetworkChanges() {
        #if os(iOS) && canImport(Network)
        lock.withLock {
            guard monitor == nil else { return }
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                // Called on the monitor's own serial queue, the only place this is touched.
                guard let self else { return }
                let interfaces = path.availableInterfaces.map(\.type)
                defer { self.lastInterfaces = interfaces }
                guard let last = self.lastInterfaces, last != interfaces else { return }
                self.preferInternal()
            }
            monitor.start(queue: DispatchQueue(label: "chatman.route"))
            self.monitor = monitor
        }
        #endif
    }

    // MARK: - Shared instances

    nonisolated(unsafe) private static var shared: [String: ChatmanRoute] = [:]
    private static let sharedLock = NSLock()

    /// One route per pairing, so every client made for it shares what it learned.
    public static func forPairing(home: URL?, outside: URL?, deviceID: String) -> ChatmanRoute {
        sharedLock.withLock {
            if let existing = shared[deviceID],
               existing.internalAddress == home,
               existing.externalAddress == outside {
                return existing
            }
            let route = ChatmanRoute(home: home, outside: outside, storageKey: deviceID)
            shared[deviceID] = route
            return route
        }
    }
}
