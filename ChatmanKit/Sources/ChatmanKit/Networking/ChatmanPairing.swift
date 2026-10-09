import Foundation

/// Pairing this device with Chatman Thuis: the QR code, the typed code, and the one request
/// that turns either into a device key.
///
/// Pairing always starts in the browser, where Chatman shows a QR code and an eight-character
/// code that are valid for five minutes. Only at home or over your own VPN: the public way in
/// doesn't let `/pair` through.
public enum ChatmanPairing {

    /// The path in front of `/pair` when only a code was typed and there is no QR code to say.
    public static let defaultPrefix = "/exapps/chatman"

    // MARK: - The QR code

    /// What a `chatman://pair?…` link says.
    public struct Link: Hashable, Sendable {
        /// The pairing secret. Only ever sent to `/pair`; never stored or logged.
        public let secret: String
        public let internalAddress: URL?
        public let externalAddress: URL?
        /// `/exapps/chatman`.
        public let prefix: String
        /// Only shown: "Connect to example.com".
        public let serverName: String

        public init(secret: String, internalAddress: URL?, externalAddress: URL?, prefix: String, serverName: String) {
            self.secret = secret
            self.internalAddress = internalAddress
            self.externalAddress = externalAddress
            self.prefix = prefix
            self.serverName = serverName
        }

        /// The addresses to try, home first. Pairing only works from home or the VPN, so the
        /// outside address is only there to get the server's own "not from outside" answer.
        public var addresses: [URL] {
            [internalAddress, externalAddress].compactMap { $0 }
        }
    }

    public enum LinkError: Error, Hashable, Sendable {
        /// A newer version of the QR code than this app knows.
        case needsUpdate
        /// Not a Chatman link, or one pointing somewhere it shouldn't.
        case notChatman
    }

    /// Reads a `chatman://pair` link.
    ///
    /// Strict about the addresses: `https`, a host, nothing else. A forged QR code that points
    /// at a stranger's server would get the pairing secret, which is worthless without the
    /// real server, but there is no reason to send it anywhere at all.
    public static func parse(_ url: URL) throws(LinkError) -> Link {
        guard url.scheme?.lowercased() == "chatman", url.host()?.lowercased() == "pair",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { throw .notChatman }

        var fields: [String: String] = [:]
        for item in components.queryItems ?? [] where fields[item.name] == nil {
            fields[item.name] = item.value ?? ""
        }

        guard let version = fields["v"] else { throw .notChatman }
        guard version == "1" else { throw .needsUpdate }

        guard let secret = fields["s"], isSecret(secret),
              let prefix = fields["p"], isPrefix(prefix),
              let name = fields["n"]?.trimmingCharacters(in: .whitespaces), !name.isEmpty
        else { throw .notChatman }

        var internalAddress: URL?
        var externalAddress: URL?
        if let value = fields["i"], !value.isEmpty {
            guard let url = origin(value) else { throw .notChatman }
            internalAddress = url
        }
        if let value = fields["x"], !value.isEmpty {
            guard let url = origin(value) else { throw .notChatman }
            externalAddress = url
        }
        guard internalAddress != nil || externalAddress != nil else { throw .notChatman }

        return Link(secret: secret, internalAddress: internalAddress,
                    externalAddress: externalAddress, prefix: prefix, serverName: name)
    }

    /// `https://host[:port]` and nothing more, or `nil`.
    public static func origin(_ string: String) -> URL? {
        guard let components = URLComponents(string: string),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.path.isEmpty || components.path == "/",
              components.query == nil, components.fragment == nil
        else { return nil }

        var clean = URLComponents()
        clean.scheme = "https"
        clean.host = host
        clean.port = components.port
        return clean.url
    }

    private static func isSecret(_ secret: String) -> Bool {
        secret.count == 43 && secret.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    private static func isPrefix(_ prefix: String) -> Bool {
        prefix.hasPrefix("/") && !prefix.hasSuffix("/") && Homeserver.isEncodedPath(prefix)
            && !prefix.contains("?") && !prefix.contains("#")
    }

    // MARK: - The typed code

    /// The letters a code is made of: no 0, O, 1 or I, so nothing can be misread.
    public static let codeAlphabet = Set("23456789ABCDEFGHJKLMNPQRSTUVWXYZ")

    /// A typed code without dashes or spaces, in capitals: `K7PX9MQ2`, or `nil` when it can't
    /// be a code. Checked before anything is sent: a wrong code costs an attempt, and enough
    /// of those in five minutes and the proxy shuts out the whole network.
    public static func normalizedCode(_ typed: String) -> String? {
        let code = typed.uppercased().filter { $0 != "-" && !$0.isWhitespace }
        guard code.count == 8, code.allSatisfy({ codeAlphabet.contains($0) }) else { return nil }
        return code
    }

    /// What's being typed, shaped as `XXXX-XXXX` while it's typed. Anything that can't be part
    /// of a code is kept, so the check can say so rather than silently swallowing it.
    public static func formatted(_ typed: String) -> String {
        let raw = String(typed.uppercased().filter { $0 != "-" && !$0.isWhitespace }.prefix(8))
        guard raw.count > 4 else { return raw }
        return String(raw.prefix(4)) + "-" + String(raw.dropFirst(4))
    }

    /// Whether what's typed so far could still become a code.
    public static func couldBeCode(_ typed: String) -> Bool {
        typed.uppercased().filter { $0 != "-" && !$0.isWhitespace }.allSatisfy { codeAlphabet.contains($0) }
    }

    // MARK: - The request

    /// Pairing with the secret from a QR code, or with a typed code. Exactly one of the two.
    public enum Proof: Sendable {
        case secret(String)
        case code(String)
    }

    /// What the server gives a newly paired device.
    public struct Response: Decodable, Sendable {
        public struct User: Decodable, Sendable {
            public let matrixID: String
            public let displayName: String?
            enum CodingKeys: String, CodingKey {
                case matrixID = "matrix_id"
                case displayName = "display_name"
            }
        }

        public struct Server: Decodable, Sendable {
            public let name: String
            public let version: String?
        }

        public struct Addresses: Decodable, Sendable {
            public let external: String?
            public let `internal`: String?
        }

        public let token: String
        public let deviceID: String
        public let user: User
        public let server: Server
        public let addresses: Addresses
        public let basePath: String
        public let external: Bool?

        enum CodingKeys: String, CodingKey {
            case token, user, server, addresses, external
            case deviceID = "device_id"
            case basePath = "base_path"
        }
    }

    private struct Request: Encodable {
        let secret: String?
        let code: String?
        let deviceID: String
        let deviceName: String
        let kind: String
        let appVersion: String

        enum CodingKeys: String, CodingKey {
            case secret, code, kind
            case deviceID = "device_id"
            case deviceName = "device_name"
            case appVersion = "app_version"
        }
    }

    /// A connection that never carries a cookie, and that waits for the network a moment: the
    /// first request to an address at home is what makes iOS ask about the local network, and
    /// it can be refused while that question is still on screen.
    public static let connection: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 40
        return URLSession(configuration: configuration)
    }()

    /// Asks one address for a device key.
    ///
    /// No `X-Chatman-Token`, no `Authorization`, no cookies. Never repeated automatically:
    /// every refused attempt counts against this network at the proxy.
    public static func pair(
        at address: URL,
        prefix: String,
        proof: Proof,
        deviceID: String,
        deviceName: String,
        kind: String,
        appVersion: String,
        session: URLSession = ChatmanPairing.connection
    ) async throws(MatrixError) -> Response {
        let server = Homeserver(url: address, pathPrefix: prefix)
        guard let url = server.endpoint("/pair") else { throw .invalidHomeserver }

        var secret: String?
        var code: String?
        switch proof {
        case .secret(let value): secret = value
        case .code(let value): code = normalizedCode(value).map { String($0.prefix(4)) + "-" + String($0.dropFirst(4)) }
        }

        let body = Request(
            secret: secret, code: code, deviceID: deviceID,
            deviceName: String(String.UnicodeScalarView(deviceName.unicodeScalars.prefix(64))),
            kind: kind, appVersion: appVersion
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw .network(error)
        } catch {
            throw .network(URLError(.unknown))
        }

        guard let http = response as? HTTPURLResponse else { throw .unexpectedStatus(-1) }

        guard (200..<300).contains(http.statusCode) else {
            let client = MatrixAPI(homeserver: server, accessToken: nil,
                                   device: ChatmanDevice(deviceID: deviceID, deviceName: deviceName))
            throw client.failure(http, body: data)
        }

        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw .decoding(String(describing: error))
        }
    }

    /// What to tell someone whose pairing didn't work, in the words of the contract.
    public static func message(for error: MatrixError) -> String {
        switch error {
        case .api(let response):
            switch response.errcode {
            case "CHATMAN_PAIRING_INVALID":
                return String(localized: "This code has expired or was already used. Make a new one in Chatman in your browser.", bundle: .module)
            case "CHATMAN_RATE_LIMITED":
                let seconds = response.retryAfterSeconds ?? 60
                return String(localized: "Too many attempts. Try again in \(seconds) seconds.", bundle: .module)
            case "CHATMAN_NOT_ALLOWED":
                return String(localized: "Your Nextcloud account isn't allowed to use Chatman. Ask your administrator.", bundle: .module)
            case "CHATMAN_PAIR_INTERNAL_ONLY":
                return String(localized: "Pairing only works at home or over your VPN. Connect to your home network and scan again.", bundle: .module)
            case "CHATMAN_NO_ACCOUNT":
                return String(localized: "This code no longer works. Open Chatman in your browser.", bundle: .module)
            case "CHATMAN_SETUP":
                return String(localized: "Chatman hasn't been set up yet. Open Chatman in Nextcloud.", bundle: .module)
            case "CHATMAN_STARTING", "CHATMAN_CHECK_UNAVAILABLE":
                return String(localized: "Chatman is starting. One moment.", bundle: .module)
            default:
                return error.localizedDescription
            }
        case .unavailable, .unexpectedStatus, .decoding:
            return String(localized: "Chatman isn't answering on this Nextcloud.", bundle: .module)
        case .network:
            return String(localized: "Can't reach your Nextcloud.", bundle: .module)
        case .invalidHomeserver:
            return String(localized: "That address doesn't look right.", bundle: .module)
        case .notSignedIn:
            return error.localizedDescription
        }
    }

    /// Whether the pairing button should stay off until a new code is scanned or typed.
    ///
    /// After a 401 or a 429 the same code can only fail again, and each failure counts
    /// towards the proxy shutting out this network.
    public static func locksCode(_ error: MatrixError) -> Bool {
        guard case .api(let response) = error else { return false }
        return response.errcode == "CHATMAN_PAIRING_INVALID" || response.errcode == "CHATMAN_RATE_LIMITED"
    }
}

/// The texts for what Chatman Thuis can answer, decided on the code and never on the English
/// sentence that comes with it.
enum ChatmanMessages {
    static func text(for response: MatrixErrorResponse) -> String? {
        switch response.errcode {
        case "CHATMAN_TOKEN_INVALID", "CHATMAN_NO_ACCOUNT":
            return String(localized: "This device was disconnected. Pair again with the QR code in Chatman in your browser.", bundle: .module)
        case "CHATMAN_UNAUTHORIZED":
            return String(localized: "Chatman can't be reached properly. Your administrator needs to check the server.", bundle: .module)
        case "CHATMAN_DEVICE_BLOCKED":
            switch response.reason {
            case "not_in_group":
                return String(localized: "Your account can't use Chatman right now.", bundle: .module)
            case "disabled":
                return String(localized: "This device is paused. Allow it again in Chatman in your browser.", bundle: .module)
            case "check_unavailable":
                return String(localized: "Chatman can't check your account right now.", bundle: .module)
            default:
                return String(localized: "This device is paused.", bundle: .module)
            }
        case "CHATMAN_NOT_ALLOWED":
            return String(localized: "Your account can't use Chatman right now.", bundle: .module)
        case "CHATMAN_EXTERNAL_DISABLED":
            return String(localized: "This device can only connect at home or over your VPN.", bundle: .module)
        case "CHATMAN_EXTERNAL_NOT_ALLOWED":
            return String(localized: "This device can only connect at home or over your VPN. You can turn this on in Chatman in your browser.", bundle: .module)
        case "CHATMAN_SETUP":
            return String(localized: "Open Chatman in Nextcloud to get started.", bundle: .module)
        case "CHATMAN_STARTING":
            return String(localized: "Chatman is starting…", bundle: .module)
        case "CHATMAN_DISABLED":
            return String(localized: "Chatman is switched off on your Nextcloud.", bundle: .module)
        case "CHATMAN_CHECK_UNAVAILABLE":
            return String(localized: "Chatman can't check your account right now.", bundle: .module)
        case "CHATMAN_BRIDGE_ERROR":
            return String(localized: "There's a problem on your Chatman server.", bundle: .module)
        case "CHATMAN_BRIDGE_DISABLED":
            return String(localized: "Your administrator hasn't turned this network on.", bundle: .module)
        case "CHATMAN_TELEGRAM_NEEDS_KEY":
            return String(localized: "Your administrator needs to set up Telegram first.", bundle: .module)
        case "CHATMAN_FEDERATION_NOT_ALLOWED":
            return String(localized: "Chatting with people outside this server is off for your account. Ask your administrator.", bundle: .module)
        case "CHATMAN_RETIRED":
            return String(localized: "Chatman was removed from this Nextcloud. Your messages in WhatsApp and Signal are still on your phone.", bundle: .module)
        case "CHATMAN_TOO_MANY_DEVICES":
            return String(localized: "You already have 20 devices. Remove one in Chatman in your browser.", bundle: .module)
        default:
            return nil
        }
    }
}
