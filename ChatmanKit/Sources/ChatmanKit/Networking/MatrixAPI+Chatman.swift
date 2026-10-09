import Foundation

/// The few requests Chatman Thuis has besides Matrix itself. Paths are relative to the
/// `base_path` the server gave at pairing, so `/api/me` is `…/exapps/chatman/app/api/me`.
extension MatrixAPI {

    // MARK: - Who and where

    /// What `GET /api/me` says. Every field is optional: unknown ones are ignored, and the
    /// answer of a server that is being removed holds nothing but `state`.
    public struct ChatmanMe: Decodable, Sendable, Equatable {
        public struct User: Decodable, Sendable, Equatable {
            public let matrixID: String?
            public let displayName: String?
            public let account: String?
            public let federationAllowed: Bool?
            enum CodingKeys: String, CodingKey {
                case account
                case matrixID = "matrix_id"
                case displayName = "display_name"
                case federationAllowed = "federation_allowed"
            }
        }

        public struct Server: Decodable, Sendable, Equatable {
            public struct External: Decodable, Sendable, Equatable {
                public let enabled: Bool?
                public let ok: Bool?
            }
            public let name: String?
            public let version: String?
            public let external: External?
        }

        public struct Device: Decodable, Sendable, Equatable {
            public let id: String?
            public let name: String?
            public let kind: String?
            public let external: Bool?
            public let expiresAt: String?
            enum CodingKeys: String, CodingKey {
                case id, name, kind, external
                case expiresAt = "expires_at"
            }

            /// When the key lapses if the device isn't used, or `nil` for never.
            public var expiry: Date? {
                expiresAt.flatMap { try? Date($0, strategy: .iso8601) }
            }
        }

        public struct Notify: Decodable, Sendable, Equatable {
            public struct ChatmanPush: Decodable, Sendable, Equatable {
                public let allowed: Bool?
                public let route: String?
                public let gatewayOK: Bool?
                enum CodingKeys: String, CodingKey {
                    case allowed, route
                    case gatewayOK = "gateway_ok"
                }
            }
            public let notificationsApp: Bool?
            public let channel: String?
            public let chatmanPush: ChatmanPush?
            enum CodingKeys: String, CodingKey {
                case channel
                case notificationsApp = "notifications_app"
                case chatmanPush = "chatman_push"
            }
        }

        public struct Maintenance: Decodable, Sendable, Equatable {
            public let updateTonight: Bool?
            enum CodingKeys: String, CodingKey { case updateTonight = "update_tonight" }
        }

        public let state: String?
        public let user: User?
        public let server: Server?
        public let device: Device?
        public let notify: Notify?
        public let bridgeOutages: [String]?
        public let maintenance: Maintenance?

        enum CodingKeys: String, CodingKey {
            case state, user, server, device, notify, maintenance
            case bridgeOutages = "bridge_outages"
        }
    }

    public func chatmanMe() async throws -> ChatmanMe {
        try await send(.get, path: "/api/me")
    }

    /// Signs this device off: its key and its Matrix device go, and its watch with it.
    public func revokeChatmanDevice() async throws {
        try await send(.post, path: "/api/devices/self/revoke")
    }

    // MARK: - Names for the browser

    public struct GhostName: Encodable, Sendable, Equatable {
        public let ghost: String
        public let name: String
        public init(ghost: String, name: String) {
            self.ghost = ghost
            self.name = name
        }
    }

    private struct NamesBody: Encodable { let names: [GhostName] }

    /// Replaces the names the browser shows for the people you chat with. Only the pairs of
    /// bridged account and name; never a phone number or any other field.
    public func sendNamesToBrowser(_ names: [GhostName]) async throws {
        try await send(.put, path: "/api/me/names", body: NamesBody(names: names))
    }

    public func deleteNamesInBrowser() async throws {
        try await send(.delete, path: "/api/me/names")
    }

    // MARK: - The watch

    public struct WatchKey: Decodable, Sendable, Equatable {
        public let token: String
        public let deviceID: String
        enum CodingKeys: String, CodingKey {
            case token
            case deviceID = "device_id"
        }
    }

    private struct WatchBody: Encodable {
        let deviceID: String
        let deviceName: String
        let mtls: Bool
        enum CodingKeys: String, CodingKey {
            case mtls
            case deviceID = "device_id"
            case deviceName = "device_name"
        }
    }

    /// Makes the watch's own key. Each call replaces the watch's previous key, so this is
    /// done once, not at every launch.
    public func createWatchKey(deviceID: String, deviceName: String) async throws -> WatchKey {
        try await send(.post, path: "/api/devices/watch",
                       body: WatchBody(deviceID: deviceID,
                                       deviceName: String(deviceName.prefix(64)), mtls: false))
    }

    public func deleteWatchKey() async throws {
        try await send(.delete, path: "/api/devices/watch")
    }

    // MARK: - Notifications

    public struct PushRegistration: Encodable, Sendable {
        public let channel = "apns"
        public let env: String
        public let appID: String
        public let token: String
        public let key: String

        /// - Parameters:
        ///   - token: The APNs token as Apple gave it.
        ///   - key: The 32-byte key this device opens its notifications with.
        public init(env: String, appID: String, token: Data, key: Data) {
            self.env = env
            self.appID = appID
            self.token = token.map { String(format: "%02x", $0) }.joined()
            self.key = key.base64EncodedString()
        }

        enum CodingKeys: String, CodingKey {
            case channel, env, token, key
            case appID = "app_id"
        }
    }

    public struct PushAnswer: Decodable, Sendable, Equatable {
        public let channel: String?
        public let route: String?
    }

    public struct PushStatus: Decodable, Sendable, Equatable {
        public let allowed: Bool?
        public let mode: String?
        public let route: String?
        public let channel: String?
        public let gatewayOK: Bool?
        public let fallbackNextcloud: Bool?
        enum CodingKeys: String, CodingKey {
            case allowed, mode, route, channel
            case gatewayOK = "gateway_ok"
            case fallbackNextcloud = "fallback_nextcloud"
        }
    }

    /// Asks Chatman Thuis to send this device its own notifications.
    public func registerChatmanPush(_ registration: PushRegistration) async throws -> PushAnswer {
        try await send(.post, path: "/api/push/register", body: registration)
    }

    /// Back to notifications through the Nextcloud app, or none.
    public func unregisterChatmanPush() async throws {
        try await send(.delete, path: "/api/push/register")
    }

    public func chatmanPushStatus() async throws -> PushStatus {
        try await send(.get, path: "/api/push/status")
    }

    // MARK: - Sync filter

    private struct FilterAnswer: Decodable {
        let filterID: String
        enum CodingKeys: String, CodingKey { case filterID = "filter_id" }
    }

    /// Stores a sync filter on the server and returns its ID.
    ///
    /// Behind Chatman Thuis the filter goes by ID rather than as JSON in the address: the
    /// proxy refuses a request line that's too long, and counts a very long path against the
    /// network it came from.
    public func uploadFilter(_ json: String, for userID: String) async throws -> String {
        let answer: FilterAnswer = try await send(
            .post, path: "/_matrix/client/v3/user/\(userID.pathEscaped)/filter",
            rawBody: Data(json.utf8)
        )
        return answer.filterID
    }

    // MARK: - Per-chat notifications

    private struct NotifyBody: Encodable { let level: String }

    /// Sets how a chat notifies: `default`, `all`, `mentions` or `mute`. Behind Chatman Thuis
    /// the push rules belong to the server; the app never writes them itself.
    public func setChatmanRoomNotify(_ roomID: String, level: String) async throws {
        try await send(.put, path: "/api/me/rooms/\(roomID.pathEscaped)/notify",
                       body: NotifyBody(level: level))
    }
}
