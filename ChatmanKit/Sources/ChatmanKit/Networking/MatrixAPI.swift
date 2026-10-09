import Foundation

/// A thin, stateless client for the Matrix client-server API.
///
/// Only the endpoints Chatman actually uses are implemented. That's a deliberate limit: the
/// app exists to talk to bridged Signal and WhatsApp conversations, so spaces, threads,
/// voice rooms, widgets and the rest of Matrix's surface area stay out. Less code means a
/// smaller watch binary and fewer ways to be slow.
///
/// The type is a value: it holds no mutable state, so it's safe to pass anywhere. When
/// credentials change, make a new one.
public struct MatrixAPI: Sendable {

    public let homeserver: Homeserver
    /// The Matrix access token, or for Chatman Thuis the device key (`cmt_…`).
    public let accessToken: String?

    /// Set when this is a device paired with Chatman Thuis. Decides how every request is
    /// signed: see ``authorize(_:)``.
    public let device: ChatmanDevice?

    /// The home and outside addresses of a Chatman Thuis server. `nil` for a Matrix server.
    public let route: ChatmanRoute?

    let urlSession: URLSession

    /// The connection used for everything, unless a caller supplies its own.
    ///
    /// Not `URLSession.shared`, because the defaults are wrong for a watch away from its
    /// phone. On cellular the radio is often asleep when a request goes out: the shared
    /// session fails immediately, while this one waits for the connection to come up. And a
    /// watch on a metered link is exactly the case `allowsExpensiveNetworkAccess` refuses by
    /// default — refusing it here would mean the app simply never works outdoors, which is
    /// the whole reason it exists.
    public static let connection: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = true
        configuration.allowsExpensiveNetworkAccess = true
        configuration.allowsConstrainedNetworkAccess = true
        configuration.timeoutIntervalForRequest = 45
        // With `waitsForConnectivity` this is also the cap on how long a request may sit
        // waiting for a network that never comes. It's the difference between an app that
        // says "not connected" within the minute and one that shows "Updating…" for several
        // — which is what a watch with no usable data connection did.
        configuration.timeoutIntervalForResource = 60
        configuration.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: configuration)
    }()

    /// The connection used for photos and other attachments.
    ///
    /// Separate from ``connection`` because the two want opposite things. A sync that can't
    /// get through should give up quickly and say so; a photo someone has just tapped is
    /// worth several megabytes and a long wait on a slow cellular link, and giving up on it
    /// early only means they tap again.
    public static let download: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = true
        configuration.allowsExpensiveNetworkAccess = true
        configuration.allowsConstrainedNetworkAccess = true
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 180
        configuration.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: configuration)
    }()

    /// The connection for small pictures: faces, and the thumbnails in a conversation.
    ///
    /// Apart from ``download`` because it gives up much sooner. That one allows three minutes,
    /// which is right for an original of several megabytes on a slow link and wrong for a
    /// thumbnail of a few kilobytes: on a watch, one that stalled kept its spinner turning
    /// for all of that time, which looks the same as for ever. A thumbnail that hasn't come
    /// in three quarters of a minute isn't coming, and saying "unavailable" lets the next look
    /// try again. Its own connections, too, so it never waits behind an original.
    public static let preview: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = true
        configuration.allowsExpensiveNetworkAccess = true
        configuration.allowsConstrainedNetworkAccess = true
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 45
        configuration.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: configuration)
    }()

    /// The connection for requests that are meant to take minutes: uploads, and a bridge
    /// waiting for a code to be scanned.
    ///
    /// Those set a long timeout of their own, and on ``connection`` it did nothing. A request's
    /// timeout only governs how long it may sit silent; the minute ``connection`` allows for a
    /// whole request is a separate limit, and the shorter of the two wins. So a film that took
    /// longer than a minute to upload failed as "Not sent", and a bridge login gave up on its
    /// code after one minute instead of four and started again with a new one.
    ///
    /// Ten minutes, because that is the longest any request here asks for.
    static let longRunning: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = true
        configuration.allowsExpensiveNetworkAccess = true
        configuration.allowsConstrainedNetworkAccess = true
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 600
        configuration.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: configuration)
    }()

    /// The session that will actually let a request run as long as it asks to.
    ///
    /// The ordinary one whenever it can, so everything that doesn't ask for more — the long
    /// poll included — keeps the quick failure it was given. A session a caller supplied is
    /// only passed over when its own limit is too short as well.
    func session(allowing timeout: TimeInterval?) -> URLSession {
        guard let timeout,
              timeout > urlSession.configuration.timeoutIntervalForResource
        else { return urlSession }

        return Self.longRunning
    }

    public init(
        homeserver: Homeserver,
        accessToken: String? = nil,
        device: ChatmanDevice? = nil,
        route: ChatmanRoute? = nil,
        urlSession: URLSession = MatrixAPI.connection
    ) {
        self.homeserver = homeserver
        self.accessToken = accessToken
        self.device = device
        self.route = route
        self.urlSession = urlSession
    }

    /// The client for a saved session, whichever kind of server it belongs to.
    public init(credentials: Credentials) {
        if let link = credentials.chatman {
            let route = ChatmanRoute.forPairing(
                home: link.internalURL, outside: link.usableExternalURL,
                deviceID: credentials.deviceID
            )
            self.init(
                homeserver: credentials.homeserver,
                accessToken: credentials.accessToken,
                device: ChatmanDevice(deviceID: credentials.deviceID, deviceName: link.deviceName),
                route: route
            )
        } else {
            self.init(homeserver: credentials.homeserver, accessToken: credentials.accessToken)
        }
    }

    /// Returns a copy carrying the given access token.
    public func authenticated(with token: String) -> MatrixAPI {
        MatrixAPI(homeserver: homeserver, accessToken: token, device: device, route: route,
                  urlSession: urlSession)
    }

    /// Whether this client talks to Chatman Thuis rather than straight to a Matrix server.
    public var isChatman: Bool { device != nil }

    // MARK: - Addresses and signing

    /// The server at the address to try first.
    var currentServer: Homeserver {
        route.map { homeserver.at($0.current) } ?? homeserver
    }

    /// Builds a URL for an endpoint path on the address to try first.
    func endpoint(_ path: String, query: [URLQueryItem] = []) -> URL? {
        currentServer.endpoint(path, query: query)
    }

    /// Signs a request. The one place where that happens, for every kind of request: API
    /// calls, media, uploads and the reachability check alike.
    ///
    /// For a Matrix server that's the bearer token. For Chatman Thuis it's the three
    /// `X-Chatman-` headers, and never `Authorization` or a cookie in any form: the server
    /// refuses a request that carries either, and a Nextcloud cookie would make the proxy in
    /// front of it ask Nextcloud who is calling on every single request.
    public func authorize(_ request: inout URLRequest) throws {
        guard let accessToken else { throw MatrixError.notSignedIn }

        guard let device else {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            return
        }

        request.setValue(nil, forHTTPHeaderField: "Authorization")
        request.setValue(nil, forHTTPHeaderField: "Cookie")
        request.httpShouldHandleCookies = false
        request.setValue(accessToken, forHTTPHeaderField: "X-Chatman-Token")
        request.setValue(device.deviceID, forHTTPHeaderField: "X-Chatman-Device")
        if let name = ChatmanDevice.headerValue(for: device.deviceName) {
            request.setValue(name, forHTTPHeaderField: "X-Chatman-Device-Name")
        }
    }

    /// The error for an answer outside 2xx.
    ///
    /// A structured body is the server's own answer. Without one, behind Chatman Thuis, the
    /// answer came from the proxy in front of it: Chatman being updated, restarted or switched
    /// off for a moment. That is never a reason to call the device disconnected.
    func failure(_ http: HTTPURLResponse, body: Data) -> MatrixError {
        if var apiError = try? JSONDecoder().decode(MatrixErrorResponse.self, from: body) {
            apiError.status = http.statusCode
            if let header = http.value(forHTTPHeaderField: "Retry-After"), let seconds = Int(header) {
                apiError.retryAfterSeconds = seconds
            }
            return .api(apiError)
        }
        return isChatman ? .unavailable(http.statusCode) : .unexpectedStatus(http.statusCode)
    }

    // MARK: - Request machinery

    enum Method: String {
        case get = "GET"
        case post = "POST"
        case put = "PUT"
        case delete = "DELETE"
    }

    /// Performs a request and decodes the response.
    ///
    /// - Parameter timeout: Overrides the request timeout. Sync uses this to hold a long poll
    ///   open; everything else should leave it alone.
    func send<Response: Decodable>(
        _ method: Method,
        path: String,
        query: [URLQueryItem] = [],
        body: (any Encodable)? = nil,
        rawBody: Data? = nil,
        requiresAuth: Bool = true,
        timeout: TimeInterval? = nil,
        as responseType: Response.Type = Response.self
    ) async throws -> Response {
        let data = try await sendReturningData(
            method, path: path, query: query, body: body, rawBody: rawBody,
            requiresAuth: requiresAuth, timeout: timeout
        )

        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw MatrixError.decoding(String(describing: error))
        }
    }

    /// Performs a request, ignoring the response body.
    func send(
        _ method: Method,
        path: String,
        query: [URLQueryItem] = [],
        body: (any Encodable)? = nil,
        requiresAuth: Bool = true
    ) async throws {
        _ = try await sendReturningData(
            method, path: path, query: query, body: body,
            requiresAuth: requiresAuth, timeout: nil
        )
    }

    func sendReturningData(
        _ method: Method,
        path: String,
        query: [URLQueryItem] = [],
        body: (any Encodable)? = nil,
        rawBody: Data? = nil,
        requiresAuth: Bool = true,
        timeout: TimeInterval? = nil
    ) async throws -> Data {
        var encodedBody: Data?
        if let body {
            do {
                encodedBody = try JSONEncoder().encode(body)
            } catch {
                throw MatrixError.decoding(String(describing: error))
            }
        } else {
            encodedBody = rawBody
        }

        // A Matrix server has one address. Chatman Thuis may have two, and a request that
        // can't get through to the first is tried once at the other.
        var origins = [currentServer]
        if let route, let other = route.alternate {
            origins.append(homeserver.at(other))
        }

        var lastError: MatrixError = .invalidHomeserver

        for (index, server) in origins.enumerated() {
            let isLast = index == origins.count - 1

            guard let url = server.endpoint(path, query: query) else {
                throw MatrixError.invalidHomeserver
            }

            var request = URLRequest(url: url)
            request.httpMethod = method.rawValue

            if let timeout {
                request.timeoutInterval = timeout
            }

            if requiresAuth {
                try authorize(&request)
            } else if isChatman {
                request.httpShouldHandleCookies = false
            }

            if let encodedBody {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = encodedBody
            }

            let data: Data
            let response: URLResponse

            do {
                (data, response) = try await perform(request, timeout: timeout)
            } catch let error as URLError {
                lastError = .network(error)
                // Only a failure to get there at all is worth the other address. A long poll
                // that ran its course, or a phone with no network, is not.
                if !isLast, Self.suggestsOtherAddress(error, longPoll: timeout != nil) { continue }
                throw lastError
            }

            guard let http = response as? HTTPURLResponse else {
                throw MatrixError.unexpectedStatus(-1)
            }

            if (200..<300).contains(http.statusCode) {
                route?.noteWorked(server.url)
                return data
            }

            let error = failure(http, body: data)

            if let route {
                switch error {
                case .unavailable(404) where !isLast:
                    // Nobody home at this address: Chatman isn't routed here, or this one
                    // is the wrong side of the house. Try the other once.
                    lastError = error
                    continue
                case .api(let answer) where answer.errcode == "CHATMAN_EXTERNAL_DISABLED"
                    || answer.errcode == "CHATMAN_EXTERNAL_NOT_ALLOWED":
                    route.refuseExternal()
                    if !isLast { lastError = error; continue }
                default:
                    // The server answered. Another address wouldn't change what it said.
                    route.noteWorked(server.url)
                }
            }

            throw error
        }

        throw lastError
    }

    /// Sends one request, once more on the same address if a kept-alive connection turned
    /// out to be dead.
    ///
    /// Proxies close a quiet connection after half a minute or so, and the first request after
    /// that can land on it. That is neither an outage nor a block. Only for requests that can
    /// safely be sent twice: everything here is idempotent or carries a transaction ID, apart
    /// from a long poll, which has its own retry.
    private func perform(_ request: URLRequest, timeout: TimeInterval?) async throws -> (Data, URLResponse) {
        let session = session(allowing: timeout)
        do {
            return try await session.data(for: request)
        } catch let error as URLError where error.code == .networkConnectionLost && isChatman {
            return try await session.data(for: request)
        }
    }

    /// Whether a network failure means "try the other address".
    static func suggestsOtherAddress(_ error: URLError, longPoll: Bool) -> Bool {
        switch error.code {
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .networkConnectionLost,
             .secureConnectionFailed:
            return true
        case .timedOut:
            return !longPoll
        default:
            return false
        }
    }

    /// A transaction ID for requests that must not be applied twice.
    ///
    /// The server deduplicates on this, so a retried send after a dropped connection doesn't
    /// post the message twice — which on a watch drifting between networks is a real risk.
    public static func transactionID() -> String {
        "chatman.\(UUID().uuidString)"
    }
}
