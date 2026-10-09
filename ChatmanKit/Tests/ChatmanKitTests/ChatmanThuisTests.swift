import Testing
import Foundation
import CryptoKit
@testable import ChatmanKit

/// Chatman Thuis: pairing, the headers on every request, media addresses and notifications.
@Suite("Chatman Thuis")
struct ChatmanThuisTests {

    // MARK: - mxc://

    @Test("A well-formed mxc address becomes an encoded path")
    func mxcValid() {
        #expect(MXC("mxc://example.com/AbC-d_9")?.pathSuffix == "example.com/AbC-d_9")
        #expect(MXC("mxc://example.com:8448/abc")?.pathSuffix == "example.com%3A8448/abc")
        #expect(MXC("mxc://[::1]:8448/abc")?.pathSuffix == "%5B%3A%3A1%5D%3A8448/abc")
        #expect(MXC("mxc://192.0.2.10/abc") != nil)
    }

    @Test("An mxc address that would escape its path is refused")
    func mxcRefused() {
        let refused = [
            "mxc://../../../../api/admin/x",
            "mxc://example.com/../../api/admin/x",
            "mxc://example.com/a/b",
            "mxc://example.com/",
            "mxc:///abc",
            "mxc://exa mple.com/abc",
            "mxc://.example.com/abc",
            "mxc://example.com./abc",
            "mxc://exa..mple.com/abc",
            "mxc://example.com:99999/abc",
            "mxc://example.com/ab%2Fc",
            "https://example.com/abc",
            "mxc://example.com/" + String(repeating: "a", count: 600)
        ]
        for uri in refused {
            #expect(MXC(uri) == nil, "\(uri)")
        }
    }

    @Test("Media requests are only made for valid mxc addresses")
    func mediaRequestsValidate() {
        let api = Self.chatmanAPI()
        #expect(api.thumbnailRequest(for: "mxc://example.com/../../api/admin/x", width: 40, height: 40) == nil)
        #expect(api.mediaRequest(for: "mxc://../../api/admin/x") == nil)
        let request = api.mediaRequest(for: "mxc://example.com/abc")
        #expect(request?.url?.absoluteString
                == "https://cloud.example.com/exapps/chatman/app/_matrix/client/v1/media/download/example.com/abc")
        #expect(request?.value(forHTTPHeaderField: "X-Chatman-Token") == "cmt_test")
        #expect(request?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    // MARK: - Paths

    @Test("Every path goes under the base path")
    func pathPrefix() {
        let server = Homeserver(url: URL(string: "https://cloud.example.com")!, pathPrefix: "/exapps/chatman/app")
        #expect(server.endpoint("/api/me")?.absoluteString == "https://cloud.example.com/exapps/chatman/app/api/me")
        #expect(server.endpoint("/bridge/whatsapp/_matrix/provision/v3/whoami")?.path()
                == "/exapps/chatman/app/bridge/whatsapp/_matrix/provision/v3/whoami")
        // And a Matrix server of your own is untouched.
        let plain = Homeserver(string: "matrix.example.com")!
        #expect(plain.endpoint("/_matrix/client/versions")?.absoluteString
                == "https://matrix.example.com/_matrix/client/versions")
    }

    @Test("A segment of only dots is refused, encoded or not")
    func dotSegments() {
        #expect(!Homeserver.isEncodedPath("/_matrix/client/v3/rooms/../x"))
        #expect(!Homeserver.isEncodedPath("/_matrix/client/v3/rooms/%2E%2E/x"))
        #expect(!Homeserver.isEncodedPath("/a/./b"))
        #expect(!Homeserver.isEncodedPath("/a/%2e"))
        #expect(Homeserver.isEncodedPath("/_matrix/client/v3/rooms/%21abc%3Aexample.com/send"))
        #expect(Homeserver.isEncodedPath("/a/.well-known/b"))
    }

    @Test("A Homeserver saved before Chatman Thuis still decodes")
    func oldHomeserverDecodes() throws {
        let data = Data(#"{"url":"https://matrix.example.com"}"#.utf8)
        let server = try JSONDecoder().decode(Homeserver.self, from: data)
        #expect(server.pathPrefix == "")
    }

    // MARK: - Headers

    @Test("Chatman Thuis gets its three headers, never Authorization or cookies")
    func chatmanHeaders() throws {
        let api = Self.chatmanAPI(name: "iPhone van Zoë")
        var request = URLRequest(url: URL(string: "https://cloud.example.com/x")!)
        request.setValue("Bearer leftover", forHTTPHeaderField: "Authorization")
        request.setValue("nc_session=1", forHTTPHeaderField: "Cookie")
        try api.authorize(&request)

        #expect(request.value(forHTTPHeaderField: "X-Chatman-Token") == "cmt_test")
        #expect(request.value(forHTTPHeaderField: "X-Chatman-Device") == "A1b2C3d4E5f6G7h8")
        #expect(request.value(forHTTPHeaderField: "X-Chatman-Device-Name") == "iPhone van Zo%C3%AB")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.httpShouldHandleCookies == false)
    }

    @Test("A Matrix server still gets its bearer token")
    func matrixHeaders() throws {
        let api = MatrixAPI(homeserver: Homeserver(string: "matrix.example.com")!, accessToken: "syt_x")
        var request = URLRequest(url: URL(string: "https://matrix.example.com/x")!)
        try api.authorize(&request)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer syt_x")
        #expect(request.value(forHTTPHeaderField: "X-Chatman-Token") == nil)
    }

    @Test("The device name header is plain ASCII, at most 64 characters")
    func deviceNameHeader() {
        #expect(ChatmanDevice.headerValue(for: "iPhone van Alice") == "iPhone van Alice")
        #expect(ChatmanDevice.headerValue(for: "Zoë") == "Zo%C3%AB")
        #expect(ChatmanDevice.headerValue(for: "100%") == "100%25")
        #expect(ChatmanDevice.headerValue(for: "a\nb\u{7}c") == "abc")
        #expect(ChatmanDevice.headerValue(for: "   ") == nil)
        #expect(ChatmanDevice.headerValue(for: String(repeating: "x", count: 80))?.count == 64)
        let encoded = ChatmanDevice.headerValue(for: "📱 van Zoë") ?? ""
        let ascii = encoded.unicodeScalars.allSatisfy { $0.isASCII }
        #expect(ascii)
        #expect(encoded.removingPercentEncoding == "📱 van Zoë")
    }

    // MARK: - Errors

    @Test("Only a revoked key or a gone account means disconnected")
    func signInCodes() {
        #expect(Self.error("CHATMAN_TOKEN_INVALID", status: 401).requiresSignIn)
        #expect(Self.error("CHATMAN_NO_ACCOUNT", status: 403).requiresSignIn)
        #expect(!Self.error("CHATMAN_UNAUTHORIZED", status: 401).requiresSignIn)
        #expect(!Self.error("CHATMAN_DEVICE_BLOCKED", status: 403).requiresSignIn)
        #expect(!MatrixError.unavailable(404).requiresSignIn)
        #expect(!MatrixError.unavailable(503).requiresSignIn)
        #expect(MatrixError.unavailable(503).isTransient)
        #expect(Self.error("CHATMAN_RETIRED", status: 503).isRetired)
    }

    @Test("A paused device says why, and waits a quarter of an hour")
    func blockedReason() {
        var response = MatrixErrorResponse(errcode: "CHATMAN_DEVICE_BLOCKED", error: "blocked",
                                           retryAfterMilliseconds: nil)
        response.reason = "disabled"
        let error = MatrixError.api(response)
        #expect(error.localizedDescription.contains("paused"))
        #expect(error.retryAfter == .seconds(900))
    }

    @Test("The reason of a pause is read from the body")
    func blockedReasonDecodes() throws {
        let body = Data(#"{"errcode":"CHATMAN_DEVICE_BLOCKED","error":"x","reason":"not_in_group"}"#.utf8)
        let response = try JSONDecoder().decode(MatrixErrorResponse.self, from: body)
        #expect(response.reason == "not_in_group")
    }

    @Test("An answer without JSON is the proxy, not a disconnection")
    func proxyAnswer() {
        let api = Self.chatmanAPI()
        let http = HTTPURLResponse(url: URL(string: "https://cloud.example.com")!, statusCode: 404,
                                   httpVersion: nil, headerFields: ["Content-Type": "text/plain"])!
        let error = api.failure(http, body: Data("404 Not Found".utf8))
        guard case .unavailable(404) = error else {
            Issue.record("expected .unavailable(404), got \(error)")
            return
        }
        #expect(!error.requiresSignIn)
    }

    // MARK: - The QR code

    @Test("The example QR link from the contract reads")
    func parseLink() throws {
        let url = URL(string: "chatman://pair?i=https%3A%2F%2Fcloud.internal.example.com&n=example.com&p=%2Fexapps%2Fchatman&s=EXAMPLEexampleEXAMPLEexampleEXAMPLEexample0&v=1&x=https%3A%2F%2Fcloud.example.com")!
        let link = try ChatmanPairing.parse(url)
        #expect(link.internalAddress?.absoluteString == "https://cloud.internal.example.com")
        #expect(link.externalAddress?.absoluteString == "https://cloud.example.com")
        #expect(link.prefix == "/exapps/chatman")
        #expect(link.serverName == "example.com")
        #expect(link.addresses.first == link.internalAddress)
    }

    @Test("Unknown fields are ignored, a port is kept")
    func parseLinkLenient() throws {
        let url = URL(string: "chatman://pair?v=1&s=EXAMPLEexampleEXAMPLEexampleEXAMPLEexample0&i=https%3A%2F%2Fcloud.example.com%3A9443&p=%2Fexapps%2Fchatman&n=example.com&future=yes")!
        let link = try ChatmanPairing.parse(url)
        #expect(link.internalAddress?.absoluteString == "https://cloud.example.com:9443")
        #expect(link.externalAddress == nil)
    }

    @Test("A newer QR version asks for an update")
    func parseLinkVersion() {
        let url = URL(string: "chatman://pair?v=2&s=x")!
        #expect(throws: ChatmanPairing.LinkError.needsUpdate) { try ChatmanPairing.parse(url) }
    }

    @Test("A QR code pointing anywhere odd isn't Chatman's")
    func parseLinkRefused() {
        let secret = "EXAMPLEexampleEXAMPLEexampleEXAMPLEexample0"
        let bad = [
            "chatman://pair?v=1&s=\(secret)&i=http%3A%2F%2Fcloud.example.com&p=%2Fexapps%2Fchatman&n=e",
            "chatman://pair?v=1&s=\(secret)&i=https%3A%2F%2Fcloud.example.com%2Fevil&p=%2Fexapps%2Fchatman&n=e",
            "chatman://pair?v=1&s=\(secret)&i=https%3A%2F%2Fu%40cloud.example.com&p=%2Fexapps%2Fchatman&n=e",
            "chatman://pair?v=1&s=\(secret)&i=https%3A%2F%2Fcloud.example.com%3Fq%3D1&p=%2Fexapps%2Fchatman&n=e",
            "chatman://pair?v=1&s=\(secret)&p=%2Fexapps%2Fchatman&n=e",
            "chatman://pair?v=1&s=short&i=https%3A%2F%2Fcloud.example.com&p=%2Fexapps%2Fchatman&n=e",
            "chatman://pair?v=1&s=\(secret)&i=https%3A%2F%2Fcloud.example.com&n=e",
            "chatman://room/abc?v=1",
            "https://pair?v=1"
        ]
        for string in bad {
            #expect(throws: ChatmanPairing.LinkError.notChatman, "\(string)") {
                try ChatmanPairing.parse(URL(string: string)!)
            }
        }
    }

    // MARK: - The typed code

    @Test("A typed code is checked before anything is sent")
    func codes() {
        #expect(ChatmanPairing.normalizedCode("K7PX-9MQ2") == "K7PX9MQ2")
        #expect(ChatmanPairing.normalizedCode(" k7px 9mq2 ") == "K7PX9MQ2")
        #expect(ChatmanPairing.normalizedCode("K7PX-9MQ") == nil)
        #expect(ChatmanPairing.normalizedCode("K7PX-9MQ0") == nil)
        #expect(ChatmanPairing.normalizedCode("O7PX-9MQ2") == nil)
        #expect(ChatmanPairing.normalizedCode("K1PX-9MQ2") == nil)
        #expect(ChatmanPairing.normalizedCode("KIPX-9MQ2") == nil)
        #expect(ChatmanPairing.formatted("k7px9m") == "K7PX-9M")
        #expect(ChatmanPairing.formatted("K7PX-9MQ2X") == "K7PX-9MQ2")
        #expect(ChatmanPairing.formatted("k7p") == "K7P")
        #expect(ChatmanPairing.couldBeCode("K7PX-9"))
        #expect(!ChatmanPairing.couldBeCode("K7P0"))
    }

    @Test("A 401 or 429 locks the code; other answers don't")
    func codeLocks() {
        #expect(ChatmanPairing.locksCode(Self.error("CHATMAN_PAIRING_INVALID", status: 401)))
        #expect(ChatmanPairing.locksCode(Self.error("CHATMAN_RATE_LIMITED", status: 429)))
        #expect(!ChatmanPairing.locksCode(Self.error("CHATMAN_PAIR_INTERNAL_ONLY", status: 403)))
        #expect(!ChatmanPairing.locksCode(.unavailable(503)))
    }

    // MARK: - The pairing request

    @Test("The pairing request carries no key, no Authorization and no cookie")
    func pairRequest() async throws {
        let host = "pair-\(UUID().uuidString.prefix(8).lowercased()).example.com"
        StubProtocol.answer(host: host, status: 200, body: """
        {"token":"cmt_abc","device_id":"A1b2C3d4E5f6G7h8",
         "user":{"nc_user_id":"alice","matrix_id":"@alice:example.com","display_name":"Alice"},
         "server":{"name":"example.com","version":"1.0.0"},
         "addresses":{"external":"","internal":"https://\(host)"},
         "base_path":"/exapps/chatman/app","external":false,"client_identity":null}
        """)

        let response = try await ChatmanPairing.pair(
            at: URL(string: "https://\(host)")!, prefix: "/exapps/chatman",
            proof: .code("k7px 9mq2"), deviceID: "A1b2C3d4E5f6G7h8",
            deviceName: "iPhone van Alice", kind: "iphone", appVersion: "2.0.0",
            session: StubProtocol.session
        )
        #expect(response.basePath == "/exapps/chatman/app")
        #expect(response.user.matrixID == "@alice:example.com")

        let sent = try #require(StubProtocol.request(host: host))
        #expect(sent.url?.path() == "/exapps/chatman/pair")
        #expect(sent.httpMethod == "POST")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(sent.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(sent.value(forHTTPHeaderField: "X-Chatman-Token") == nil)

        let body = try #require(StubProtocol.body(host: host))
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["code"] as? String == "K7PX-9MQ2")
        #expect(json["secret"] == nil)
        #expect(json["device_id"] as? String == "A1b2C3d4E5f6G7h8")
        #expect(json["kind"] as? String == "iphone")
    }

    @Test("A refused pairing keeps its code and Retry-After")
    func pairRefused() async throws {
        let host = "pair-\(UUID().uuidString.prefix(8).lowercased()).example.com"
        StubProtocol.answer(host: host, status: 429,
                            body: #"{"errcode":"CHATMAN_RATE_LIMITED","error":"x"}"#,
                            headers: ["Retry-After": "42"])
        do {
            _ = try await ChatmanPairing.pair(
                at: URL(string: "https://\(host)")!, prefix: "/exapps/chatman",
                proof: .secret("EXAMPLEexampleEXAMPLEexampleEXAMPLEexample0"),
                deviceID: "A1b2C3d4E5f6G7h8", deviceName: "iPhone", kind: "iphone",
                appVersion: "2.0.0", session: StubProtocol.session
            )
            Issue.record("expected a refusal")
        } catch {
            guard case .api(let response) = error else {
                Issue.record("expected an API error, got \(error)")
                return
            }
            #expect(response.errcode == "CHATMAN_RATE_LIMITED")
            #expect(response.retryAfterSeconds == 42)
            #expect(ChatmanPairing.message(for: error).contains("42"))
        }
    }

    // MARK: - Saved sessions

    @Test("A Chatman Thuis link keeps its base path and only uses outside when allowed")
    func link() {
        var link = ChatmanLink(internalAddress: "https://cloud.internal.example.com",
                               externalAddress: "https://cloud.example.com", external: false,
                               basePath: "/exapps/chatman/app", serverName: "example.com",
                               deviceName: "iPhone")
        #expect(link.usableExternalURL == nil)
        #expect(link.homeserver?.pathPrefix == "/exapps/chatman/app")
        #expect(link.homeserver?.url.absoluteString == "https://cloud.internal.example.com")
        link.external = true
        #expect(link.usableExternalURL?.absoluteString == "https://cloud.example.com")
    }

    @Test("The route keeps the address that worked, and goes home when outside is refused")
    func route() {
        let home = URL(string: "https://cloud.internal.example.com")!
        let outside = URL(string: "https://cloud.example.com")!
        let route = ChatmanRoute(home: home, outside: outside, storageKey: "test-\(UUID())")
        #expect(route.current == home)
        #expect(route.alternate == outside)
        route.noteWorked(outside)
        #expect(route.current == outside)
        #expect(route.alternate == home)
        route.refuseExternal()
        #expect(route.current == home)
        #expect(route.alternate == nil)
        route.preferInternal()
        #expect(route.alternate == outside)
    }

    @Test("A device ID has the shape the server accepts")
    func deviceIDShape() {
        let id = ChatmanKeychain.randomID()
        #expect(ChatmanKeychain.isDeviceID(id))
        #expect(id.count == 16)
        #expect(!ChatmanKeychain.isDeviceID("short"))
        #expect(!ChatmanKeychain.isDeviceID("has space in it"))
    }

    // MARK: - Notifications

    struct Vectors: Decodable {
        struct Vector: Decodable {
            let name: String
            let key: String
            let nonce: String
            let json: String
            let paddedSize: Int
            let c: String
            enum CodingKeys: String, CodingKey {
                case name, key, nonce, json, c
                case paddedSize = "padded_size"
            }
        }
        let v: Int
        let vectors: [Vector]
    }

    static func vectors() throws -> Vectors {
        let url = try #require(Bundle.module.url(forResource: "push-vectors", withExtension: "json"))
        return try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
    }

    @Test("Every shared test vector opens to the server's own block")
    func pushVectorsOpen() throws {
        let all = try Self.vectors()
        #expect(all.v == PushEnvelope.version)
        #expect(all.vectors.count >= 16)

        for vector in all.vectors {
            let key = try #require(Data(base64Encoded: vector.key))
            let combined = try #require(Data(base64Encoded: vector.c))
            let plain = try PushEnvelope.openBlock(combined, key: key)

            // Exactly the JSON, padded with spaces to one of the three sizes.
            #expect(plain.count == vector.paddedSize, "\(vector.name)")
            let padded = Data(vector.json.utf8) + Data(repeating: 0x20, count: vector.paddedSize - vector.json.utf8.count)
            #expect(plain == padded, "\(vector.name)")

            let envelope = try PushEnvelope.open(vector.c, version: 1, keys: [key])
            let expected = try JSONDecoder().decode(PushEnvelope.self, from: Data(vector.json.utf8))
            #expect(envelope == expected, "\(vector.name)")
        }
    }

    @Test("CryptoKit seals exactly as the server does")
    func pushVectorsSeal() throws {
        for vector in try Self.vectors().vectors {
            let key = SymmetricKey(data: try #require(Data(base64Encoded: vector.key)))
            let nonce = try AES.GCM.Nonce(data: try #require(Data(base64Encoded: vector.nonce)))
            let padded = Data(vector.json.utf8) + Data(repeating: 0x20, count: vector.paddedSize - vector.json.utf8.count)
            let sealed = try AES.GCM.seal(padded, using: key, nonce: nonce)
            #expect(sealed.combined?.base64EncodedString() == vector.c, "\(vector.name)")
        }
    }

    @Test("The fields of a message land where they should")
    func pushFields() throws {
        let vector = try #require(try Self.vectors().vectors.first { $0.name == "msg-512" })
        let envelope = try PushEnvelope.open(vector.c, version: 1, keys: [Data(base64Encoded: vector.key)!])
        #expect(envelope.kind == "msg")
        #expect(envelope.room == "!kitchen:example.org")
        #expect(envelope.event == "$ev1-AbC")
        #expect(envelope.title == "Alice")
        #expect(envelope.count == 3)
        #expect(envelope.link?.absoluteString == "chatman://room/%21kitchen%3Aexample.org?event=%24ev1-AbC")
        #expect(PushEnvelope.thread(for: "!kitchen:example.org") == PushEnvelope.thread(for: "!kitchen:example.org"))
        #expect(!PushEnvelope.thread(for: "!kitchen:example.org").contains("kitchen"))
    }

    @Test("A ping carries nothing at all")
    func pushPing() throws {
        let vector = try #require(try Self.vectors().vectors.first { $0.name == "ping-512" })
        let envelope = try PushEnvelope.open(vector.c, version: 1, keys: [Data(base64Encoded: vector.key)!])
        #expect(envelope.isPing)
        #expect(envelope.room == nil && envelope.title == nil && envelope.body == nil && envelope.count == nil)
    }

    @Test("The previous key still opens; a wrong key or version doesn't")
    func pushKeys() throws {
        let vector = try #require(try Self.vectors().vectors.first { $0.name == "read-512" })
        let right = try #require(Data(base64Encoded: vector.key))
        let wrong = Data(repeating: 7, count: 32)

        let envelope = try PushEnvelope.open(vector.c, version: 1, keys: [wrong, right])
        #expect(envelope.clearsRoom)

        #expect(throws: PushEnvelope.OpenError.noKeyFits) {
            try PushEnvelope.open(vector.c, version: 1, keys: [wrong])
        }
        #expect(throws: PushEnvelope.OpenError.unknownVersion) {
            try PushEnvelope.open(vector.c, version: 2, keys: [right])
        }
        #expect(throws: PushEnvelope.OpenError.notBase64) {
            try PushEnvelope.open("not base64!", version: 1, keys: [right])
        }
    }

    @Test("A registration sends the token as lower-case hex and the key as base64")
    func pushRegistration() throws {
        let key = Data(repeating: 0xAB, count: 32)
        let registration = MatrixAPI.PushRegistration(
            env: "sandbox", appID: "com.example.chatman", token: Data([0x0A, 0xFF, 0x10]), key: key
        )
        let json = try #require(try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(registration)) as? [String: String])
        #expect(json["token"] == "0aff10")
        #expect(json["key"] == key.base64EncodedString())
        #expect(json["channel"] == "apns")
        #expect(json["env"] == "sandbox")
        #expect(json["app_id"] == "com.example.chatman")
    }

    // MARK: - Helpers

    static func chatmanAPI(name: String = "iPhone") -> MatrixAPI {
        MatrixAPI(
            homeserver: Homeserver(url: URL(string: "https://cloud.example.com")!,
                                   pathPrefix: "/exapps/chatman/app"),
            accessToken: "cmt_test",
            device: ChatmanDevice(deviceID: "A1b2C3d4E5f6G7h8", deviceName: name)
        )
    }

    static func error(_ code: String, status: Int) -> MatrixError {
        var response = MatrixErrorResponse(errcode: code, error: nil, retryAfterMilliseconds: nil)
        response.status = status
        return .api(response)
    }
}

/// Answers requests without a network, and remembers what was asked, per host.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    private struct Canned { let status: Int; let body: Data; let headers: [String: String] }

    nonisolated(unsafe) private static var canned: [String: Canned] = [:]
    nonisolated(unsafe) private static var seen: [String: (URLRequest, Data?)] = [:]
    private static let lock = NSLock()

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }()

    static func answer(host: String, status: Int, body: String, headers: [String: String] = [:]) {
        lock.withLock {
            canned[host] = Canned(status: status, body: Data(body.utf8),
                                  headers: headers.merging(["Content-Type": "application/json"]) { a, _ in a })
        }
    }

    static func request(host: String) -> URLRequest? { lock.withLock { seen[host]?.0 } }
    static func body(host: String) -> Data? { lock.withLock { seen[host]?.1 } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host() ?? ""
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            stream.close()
            body = data
        }
        let answer: Canned? = Self.lock.withLock {
            Self.seen[host] = (request, body)
            return Self.canned[host]
        }
        guard let answer, let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: answer.status,
                                             httpVersion: "HTTP/1.1", headerFields: answer.headers)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
