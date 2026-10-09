import Foundation

/// An `mxc://` URI, checked before it becomes part of a request path.
///
/// These come from other people: bridged contacts, federated servers, avatars. Taken as they
/// are, `mxc://../../api/admin/x` or a malformed server name would turn into a request on a
/// route that was never meant — and behind Chatman Thuis, a request the proxy counts against
/// the whole network the phone is on. So anything that isn't a server name and a media ID by
/// the letter of the Matrix spec gives `nil`, and the picture shows its placeholder instead.
public struct MXC: Equatable, Sendable {
    public let server: String
    public let mediaID: String

    // Matrix spec, "Server Name": IPv6 literal, IPv4 or DNS name, optional port.
    private static let serverPattern = #"^(\[[0-9A-Fa-f:.]{2,45}\]|[A-Za-z0-9.-]{1,255})(:[0-9]{1,5})?$"#
    // Matrix spec, "Matrix Content (mxc://) URIs": the media ID is [A-Za-z0-9_-]+.
    private static let mediaIDPattern = #"^[A-Za-z0-9_-]+$"#
    // Unreserved characters only; ":" of a port and the brackets of IPv6 get encoded.
    private static let segment = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    public init?(_ uri: String) {
        guard uri.hasPrefix("mxc://"), uri.utf8.count <= 512 else { return nil }
        let rest = uri.dropFirst("mxc://".count)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let server = String(rest[..<slash])
        let mediaID = String(rest[rest.index(after: slash)...])
        guard server.range(of: Self.serverPattern, options: .regularExpression) != nil,
              mediaID.range(of: Self.mediaIDPattern, options: .regularExpression) != nil,
              !server.hasPrefix("."), !server.hasSuffix("."), !server.contains("..")
        else { return nil }
        if let colon = server.lastIndex(of: ":"), !server.hasSuffix("]"),
           let port = Int(server[server.index(after: colon)...]), port > 65535 { return nil }
        self.server = server
        self.mediaID = mediaID
    }

    /// `<server>/<mediaID>`, each segment percent-encoded, for `…/media/{download,thumbnail}/`.
    public var pathSuffix: String {
        let s = server.addingPercentEncoding(withAllowedCharacters: Self.segment) ?? ""
        let m = mediaID.addingPercentEncoding(withAllowedCharacters: Self.segment) ?? ""
        return "\(s)/\(m)"
    }
}
