import Foundation

/// The error body Matrix servers return alongside a failing status code.
public struct MatrixErrorResponse: Sendable, Decodable, Hashable {
    /// A machine readable code such as `M_FORBIDDEN` or `M_UNKNOWN_TOKEN`.
    public let errcode: String
    /// A human readable message. Servers write these for developers, not for users.
    public let error: String?
    /// Present on rate limit responses.
    public let retryAfterMilliseconds: Int?
    /// Why Chatman Thuis paused this device (`not_in_group`, `disabled`, `check_unavailable`).
    public var reason: String? = nil
    /// The HTTP status it came with. Chatman Thuis gives every code exactly one.
    public var status: Int? = nil
    /// The `Retry-After` header, in seconds, when there was one.
    public var retryAfterSeconds: Int? = nil

    enum CodingKeys: String, CodingKey {
        case errcode
        case error
        case retryAfterMilliseconds = "retry_after_ms"
        case reason
    }

    public init(errcode: String, error: String? = nil, retryAfterMilliseconds: Int? = nil) {
        self.errcode = errcode
        self.error = error
        self.retryAfterMilliseconds = retryAfterMilliseconds
    }
}

/// Everything that can go wrong talking to a homeserver.
public enum MatrixError: Error, Sendable {
    case notSignedIn
    case invalidHomeserver
    case network(URLError)
    case decoding(String)
    case api(MatrixErrorResponse)
    case unexpectedStatus(Int)
    /// Chatman Thuis answered with a status but no body of its own: the proxy in front of it
    /// did. Chatman is being updated, restarted or is switched off for a moment. Never a sign
    /// the device was disconnected.
    case unavailable(Int)

    /// Whether the session is no longer valid and the user has to sign in again.
    ///
    /// Worth distinguishing, because it's the one failure that can't be retried: everything
    /// else is worth another attempt, this one needs the user.
    public var requiresSignIn: Bool {
        guard case .api(let response) = self else { return false }
        return Self.signedOutCodes.contains(response.errcode)
    }

    private static let signedOutCodes: Set<String> = [
        "M_UNKNOWN_TOKEN", "M_MISSING_TOKEN",
        // Chatman Thuis: the device key was revoked or expired, or the account was erased.
        // Only these two; a server that is set up wrong (CHATMAN_UNAUTHORIZED) keeps the key.
        "CHATMAN_TOKEN_INVALID", "CHATMAN_NO_ACCOUNT"
    ]

    /// Whether the administrator removed Chatman from this Nextcloud for good.
    public var isRetired: Bool {
        guard case .api(let response) = self else { return false }
        return response.errcode == "CHATMAN_RETIRED"
    }

    /// The Chatman Thuis error code, when there is one.
    public var chatmanCode: String? {
        guard case .api(let response) = self else { return nil }
        return response.errcode
    }

    /// How long the server asked us to wait, when it asked at all.
    public var retryAfter: Duration? {
        switch self {
        case .unavailable(404):
            // Nothing there: during an update Chatman is briefly switched off. Each of these
            // counts against this network at the proxy, so they're not repeated quickly.
            return .seconds(30)
        case .api(let response):
            if let milliseconds = response.retryAfterMilliseconds { return .milliseconds(milliseconds) }
            if let seconds = response.retryAfterSeconds { return .seconds(seconds) }
            switch response.errcode {
            // Paused, refused or set up wrong: asking again soon changes nothing.
            case "CHATMAN_DEVICE_BLOCKED", "CHATMAN_NOT_ALLOWED", "CHATMAN_UNAUTHORIZED":
                return .seconds(15 * 60)
            case "CHATMAN_SETUP", "CHATMAN_DISABLED":
                return .seconds(2 * 60)
            case "CHATMAN_CHECK_UNAVAILABLE":
                return .seconds(30)
            case "CHATMAN_STARTING", "CHATMAN_BRIDGE_STARTING":
                return .seconds(5)
            default:
                return nil
            }
        default:
            return nil
        }
    }

    /// Whether trying again later stands a chance of working.
    public var isTransient: Bool {
        switch self {
        case .network:
            return true
        case .unexpectedStatus(let status):
            return status >= 500 || status == 429
        case .unavailable:
            return true
        case .api(let response):
            return response.errcode == "M_LIMIT_EXCEEDED"
                || response.errcode == "CHATMAN_STARTING"
                || response.errcode == "CHATMAN_CHECK_UNAVAILABLE"
                || response.errcode == "CHATMAN_BRIDGE_STARTING"
        case .notSignedIn, .invalidHomeserver, .decoding:
            return false
        }
    }

    /// Whether this failure points at the address rather than at the server.
    ///
    /// A homeserver that can't be reached at all is far more often a wrong or incomplete
    /// address than a server that's actually down. The case that matters here: a server on a
    /// port other than 443 can't announce itself through well-known delegation, because that
    /// lookup happens on 443 in the first place. All the app can do is ask.
    public var suggestsWrongAddress: Bool {
        switch self {
        case .invalidHomeserver:
            return true

        case .network(let error):
            switch error.code {
            case .cannotFindHost, .cannotConnectToHost, .timedOut, .dnsLookupFailed,
                 .secureConnectionFailed, .serverCertificateUntrusted:
                return true
            default:
                return false
            }

        case .unexpectedStatus(let status):
            // Something answered, but it isn't a homeserver.
            return status == 404

        case .notSignedIn, .decoding, .api, .unavailable:
            return false
        }
    }
}

extension MatrixError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notSignedIn:
            return String(localized: "You're not signed in.", bundle: .module)
        case .invalidHomeserver:
            return String(localized: "That server address doesn't look right.", bundle: .module)
        case .network(let error):
            return error.localizedDescription
        case .decoding:
            return String(localized: "The server sent something this app didn't understand.", bundle: .module)
        case .api(let response) where response.errcode == "M_FORBIDDEN":
            return String(localized: "The server refused. Check your username and password.", bundle: .module)
        case .api(let response):
            return ChatmanMessages.text(for: response) ?? response.error ?? response.errcode
        case .unexpectedStatus(let status):
            return "The server replied with an error (\(status))."
        case .unavailable(404):
            return String(localized: "Chatman is off or not installed on this Nextcloud.", bundle: .module)
        case .unavailable:
            return String(localized: "Chatman is temporarily unavailable.", bundle: .module)
        }
    }
}
