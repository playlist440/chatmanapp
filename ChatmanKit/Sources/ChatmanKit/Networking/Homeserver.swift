import Foundation

/// The address of a Matrix homeserver.
///
/// Chatman talks to exactly one server — the one running your bridges — so this is a plain
/// value rather than something that needs discovering at runtime. Well-known delegation is
/// supported at sign-in only, to resolve `@you:example.com` to the server that actually
/// answers for it.
public struct Homeserver: Sendable, Hashable, Codable {

    /// The base URL, without a trailing slash, e.g. `https://matrix.example.com`.
    public let url: URL

    /// What goes in front of every path. Empty for a Matrix server of your own; for Chatman
    /// Thuis it is the `base_path` the server gave when this device was paired, such as
    /// `/exapps/chatman/app`, because everything there lives under the Nextcloud app.
    public let pathPrefix: String

    public init(url: URL, pathPrefix: String = "") {
        self.url = url
        self.pathPrefix = pathPrefix
    }

    /// The same server, reached at another address. Used when the home address and the one
    /// from outside are tried in turn: the path prefix stays, only the origin changes.
    public func at(_ origin: URL) -> Homeserver {
        Homeserver(url: origin, pathPrefix: pathPrefix)
    }

    enum CodingKeys: String, CodingKey { case url, pathPrefix }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = try container.decode(URL.self, forKey: .url)
        // Absent in everything saved before Chatman Thuis existed.
        pathPrefix = try container.decodeIfPresent(String.self, forKey: .pathPrefix) ?? ""
    }

    /// Creates a homeserver from user input, filling in `https` when no scheme is given.
    ///
    /// People type `matrix.example.com`, not `https://matrix.example.com`, and getting that
    /// wrong is the most common reason a sign-in fails for no visible reason.
    public init?(string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"

        guard var components = URLComponents(string: withScheme),
              let host = components.host, !host.isEmpty
        else { return nil }

        // Strip anything after the authority: a base URL is all this needs to be.
        components.path = ""
        components.query = nil
        components.fragment = nil

        guard let url = components.url else { return nil }
        self.url = url
        self.pathPrefix = ""
    }

    /// The host, for display in the interface.
    ///
    /// The port is included when there is one, because leaving it out turns a working address
    /// into one that isn't: a server reachable only on 8443 reads as plain `example.com`, and
    /// anyone copying that from the settings screen ends up somewhere that never answers.
    public var displayName: String {
        guard let host = url.host() else { return url.absoluteString }
        guard let port = url.port else { return host }
        return "\(host):\(port)"
    }

    /// Builds a URL for an endpoint path, with optional query items.
    ///
    /// The path arrives already percent-encoded, because Matrix identifiers live inside it and
    /// `!room:server` has to survive intact. Assigning to `path` would encode it a second time
    /// — `%21` becomes `%2521` — and the server then looks for a room that doesn't exist. It
    /// fails quietly, as a 404 on an endpoint that plainly exists.
    ///
    /// A path that isn't validly encoded gives `nil`, which every caller already turns into an
    /// error. It has to be checked here first: `percentEncodedPath` doesn't refuse such a path,
    /// it stops the app on the spot. That is how one space typed into the bridge path in the
    /// settings could crash Chatman on every launch — the list asks the bridges as it opens,
    /// before the setting that caused it can be reached to put it right.
    func endpoint(_ path: String, query: [URLQueryItem] = []) -> URL? {
        let fullPath = pathPrefix + path
        guard Self.isEncodedPath(fullPath),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }

        components.percentEncodedPath = fullPath
        components.queryItems = query.isEmpty ? nil : query

        return components.url
    }

    /// Whether a path holds only what may stand in a URL path as it is: the characters allowed
    /// there, and `%` followed by two hex digits.
    ///
    /// The same test `percentEncodedPath` applies before it traps, asked in a way that can
    /// answer no.
    ///
    /// A segment that is only `.` or `..`, written plainly or encoded, is refused as well. It
    /// can only come from an identifier somebody else chose, it would point the request
    /// somewhere else, and a reverse proxy in front of Chatman Thuis counts it against the
    /// network the request came from.
    static func isEncodedPath(_ path: String) -> Bool {
        for segment in path.split(separator: "/", omittingEmptySubsequences: false) {
            let decoded = String(segment).removingPercentEncoding ?? String(segment)
            if decoded == "." || decoded == ".." { return false }
        }

        var scalars = path.unicodeScalars.makeIterator()

        while let scalar = scalars.next() {
            if scalar == "%" {
                guard let high = scalars.next(), high.properties.isASCIIHexDigit,
                      let low = scalars.next(), low.properties.isASCIIHexDigit
                else { return false }
            } else if !CharacterSet.urlPathAllowed.contains(scalar) {
                return false
            }
        }

        return true
    }
}
