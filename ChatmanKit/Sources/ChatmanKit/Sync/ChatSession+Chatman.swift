import Foundation
import SwiftData
#if canImport(UIKit)
import UIKit
#endif

/// Why the pairing screen is showing instead of the conversations.
public enum ChatmanNotice: Equatable, Sendable {
    /// The server no longer knows this device's key: revoked, expired, or the account erased.
    case disconnected
    /// The administrator removed Chatman from this Nextcloud.
    case retired
}

/// Where the watch stands with its own Chatman Thuis key.
public enum WatchLinkState: Equatable, Sendable {
    /// No watch, or Chatman isn't on it.
    case notInstalled
    /// The key is sent; the watch hasn't said it works yet.
    case waiting
    case connected
    case failed(String)
}

/// Which way notifications reach this device behind Chatman Thuis.
public enum PushChannel: String, CaseIterable, Sendable {
    /// Chatman's own, straight to this app.
    case chatman
    /// Through the Nextcloud app.
    case nextcloud
    case none
}

/// Pairing with Chatman Thuis, and everything that only exists there.
extension ChatSession {

    /// Whether this session belongs to Chatman Thuis.
    public var isChatman: Bool { credentials?.chatman != nil }

    // MARK: - Pairing

    /// Pairs this device and starts syncing.
    ///
    /// Tries the addresses in the order given, home first. Only a failure to reach one, or an
    /// answer that didn't come from Chatman itself, moves on to the next: once Chatman has
    /// answered, another address wouldn't change what it said. Never repeated automatically,
    /// because every refused attempt counts against this network.
    public func pair(
        _ proof: ChatmanPairing.Proof, addresses: [URL], prefix: String
    ) async throws(MatrixError) {
        let deviceID = ChatmanKeychain.deviceID()
        let deviceName = Self.thisDeviceName
        let kind = Self.thisDeviceKind
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"

        var lastError: MatrixError = .invalidHomeserver
        var answer: (ChatmanPairing.Response, URL)?

        for address in addresses {
            do {
                answer = (try await ChatmanPairing.pair(
                    at: address, prefix: prefix, proof: proof, deviceID: deviceID,
                    deviceName: deviceName, kind: kind, appVersion: version
                ), address)
                break
            } catch {
                lastError = error
                if case .api(let response) = error,
                   response.errcode == "CHATMAN_STARTING" || response.errcode == "CHATMAN_CHECK_UNAVAILABLE" {
                    // Starting up: once more after five seconds, and no more.
                    try? await Task.sleep(for: .seconds(5))
                    do {
                        answer = (try await ChatmanPairing.pair(
                            at: address, prefix: prefix, proof: proof, deviceID: deviceID,
                            deviceName: deviceName, kind: kind, appVersion: version
                        ), address)
                        break
                    } catch {
                        throw error
                    }
                }
                switch error {
                case .network, .unavailable, .unexpectedStatus, .decoding:
                    continue
                default:
                    throw error
                }
            }
        }

        guard let (response, reached) = answer else { throw lastError }

        // The server knows its addresses best; they replace the ones from the QR code.
        let home = response.addresses.internal.flatMap(ChatmanPairing.origin)
            ?? reached
        let outside = response.addresses.external.flatMap(ChatmanPairing.origin)
        guard response.basePath.hasPrefix("/"), Homeserver.isEncodedPath(response.basePath),
              response.token.hasPrefix("cmt_")
        else { throw .decoding("pairing answer") }

        let link = ChatmanLink(
            internalAddress: home.absoluteString,
            externalAddress: outside?.absoluteString,
            external: response.external ?? false,
            basePath: response.basePath,
            serverName: response.server.name,
            deviceName: deviceName
        )
        guard let homeserver = link.homeserver else { throw .invalidHomeserver }

        let credentials = Credentials(
            userID: response.user.matrixID, deviceID: deviceID, accessToken: response.token,
            homeserver: homeserver, chatman: link
        )

        // Whatever was here belonged to another account or an older key.
        stopSyncing()
        clearLocalSession()

        CredentialStore.save(credentials)
        self.credentials = credentials
        self.api = MatrixAPI(credentials: credentials)
        chatmanNotice = nil
        filterIDs = [:]
        state = .firstSync
        if profile == .phone { api?.route?.followNetworkChanges() }

        #if canImport(WatchConnectivity)
        SessionLink.shared.share(credentials)
        #endif

        startSyncing()

        Task {
            await refreshChatmanStatus()
            await provisionWatch()
        }
    }

    /// What this device is called in the list of devices.
    static var thisDeviceName: String {
        #if os(iOS)
        return UIDevice.current.name
        #elseif os(watchOS)
        return "Apple Watch"
        #else
        return "Chatman"
        #endif
    }

    static var thisDeviceKind: String {
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        #else
        return "iphone"
        #endif
    }

    /// The server no longer accepts this device, or Chatman is gone from it. Stops at once,
    /// forgets everything of this pairing, and says why on the pairing screen.
    func chatmanDisconnected(retired: Bool) {
        let deviceID = credentials?.deviceID

        #if canImport(WatchConnectivity)
        if profile == .phone {
            SessionLink.shared.share(nil)
        } else if let deviceID {
            // The phone may have a new key ready; if the phone itself is fine it makes one.
            SessionLink.shared.requestWatchKey(deviceID)
        }
        #endif

        forgetChatmanLocally()
        clearLocalSession()
        chatmanNotice = retired ? .retired : .disconnected
    }

    /// Everything this device kept for Chatman Thuis besides the session itself.
    func forgetChatmanLocally() {
        ChatmanKeychain.forgetPairing()
        chatmanStatus = nil
        watchLink = nil
        filterIDs = [:]
        namesSentAt = nil
        defaults.removeObject(forKey: "chatman.namesSentAt")
        defaults.removeObject(forKey: "chatman.watchConfirmed")
    }

    /// The `filter` parameter for a sync: the JSON itself for a Matrix server, an ID stored on
    /// the server for Chatman Thuis.
    func syncFilterParameter(_ json: String, api: MatrixAPI) async throws -> String {
        guard api.isChatman, let userID = credentials?.userID else { return json }
        if let known = filterIDs[json] { return known }
        let id = try await api.uploadFilter(json, for: userID)
        filterIDs[json] = id
        return id
    }

    /// Asks the server how things stand. Chatman being removed is acted on at once.
    public func refreshChatmanStatus() async {
        guard isChatman, let api else { return }
        do {
            let status = try await api.chatmanMe()
            chatmanStatus = status
            if status.state == "retired" { chatmanDisconnected(retired: true) }
        } catch let error as MatrixError {
            if error.requiresSignIn || error.isRetired {
                chatmanDisconnected(retired: error.isRetired)
            }
        } catch {}
    }

    /// For the design preview only: a paired session with nothing behind it, so the settings
    /// of Chatman Thuis can be looked at without a server. Saves nothing and starts nothing.
    public func designPreviewPairing() {
        let link = ChatmanLink(internalAddress: "https://cloud.example.com", externalAddress: nil,
                               external: false, basePath: "/exapps/chatman/app",
                               serverName: "example.com", deviceName: "iPhone")
        credentials = Credentials(userID: "@alice:example.com", deviceID: "A1b2C3d4E5f6G7h8",
                                  accessToken: "cmt_preview", homeserver: link.homeserver!,
                                  chatman: link)
        watchLink = .connected
        namesSentAt = Date(timeIntervalSince1970: 1_796_650_000)
    }

    // MARK: - The watch

    /// Makes the watch a key of its own and hands it over, once.
    ///
    /// Not at every launch: each new key revokes the watch's previous one. Again only when the
    /// watch says its key was refused, or `force` says the person asked.
    public func provisionWatch(force: Bool = false) async {
        #if os(iOS) && canImport(WatchConnectivity)
        guard profile == .phone, isChatman, let api, let credentials, let link = credentials.chatman
        else { return }

        guard SessionLink.shared.watchIsReady else {
            watchLink = .notInstalled
            return
        }

        if !force, let stored = ChatmanKeychain.watchPackage,
           let package = try? JSONDecoder().decode(WatchPackage.self, from: stored) {
            SessionLink.shared.shareWatchPackage(package)
            watchLink = defaults.bool(forKey: "chatman.watchConfirmed") ? .connected : .waiting
            return
        }

        let watchID = ChatmanKeychain.watchDeviceID()
        let name = String(localized: "Apple Watch", bundle: .module)

        do {
            let key = try await api.createWatchKey(deviceID: watchID, deviceName: name)
            let package = WatchPackage(
                token: key.token, deviceID: key.deviceID, deviceName: name,
                internalAddress: link.internalAddress ?? "",
                externalAddress: link.externalAddress ?? "",
                basePath: link.basePath, serverName: link.serverName,
                matrixID: credentials.userID,
                // A watch has no VPN; whether it may come in from outside is the server's
                // call, and it answers that per request.
                external: true
            )
            ChatmanKeychain.watchPackage = try? JSONEncoder().encode(package)
            defaults.set(false, forKey: "chatman.watchConfirmed")
            SessionLink.shared.shareWatchPackage(package)
            watchLink = .waiting
        } catch {
            watchLink = .failed(error.localizedDescription)
        }
        #endif
    }

    func watchConfirmedKey(_ deviceID: String) {
        guard isChatman, deviceID == ChatmanKeychain.watchDeviceID() else { return }
        defaults.set(true, forKey: "chatman.watchConfirmed")
        watchLink = .connected
    }

    func watchRefusedKey(_ deviceID: String) {
        guard isChatman, deviceID == ChatmanKeychain.watchDeviceID() else { return }
        if let last = lastWatchKeyRequest, Date.now.timeIntervalSince(last) < 60 { return }
        lastWatchKeyRequest = .now
        Task { await provisionWatch(force: true) }
    }

    // MARK: - Names for the browser

    /// The pairs of bridged account and name this phone knows for the people you chat with.
    /// No phone numbers, no other fields, nobody you don't chat with.
    public var namesForBrowser: [MatrixAPI.GhostName] {
        contactNamesByAccount
            .merging(customAccountNames) { _, chosen in chosen }
            .filter { account, name in
                account.hasPrefix("@") && account.contains(":") && !isSelf(account)
                    && !name.trimmingCharacters(in: .whitespaces).isEmpty
            }
            .sorted { $0.key < $1.key }
            .prefix(5000)
            .map { MatrixAPI.GhostName(ghost: $0.key, name: String($0.value.prefix(128))) }
    }

    /// Sends the names to the browser, replacing whatever was sent before.
    public func sendNamesToBrowser() async throws {
        guard let api, isChatman else { return }
        try await api.sendNamesToBrowser(namesForBrowser)
        namesSentAt = .now
        defaults.set(namesSentAt, forKey: "chatman.namesSentAt")
    }

    public func deleteNamesInBrowser() async throws {
        guard let api, isChatman else { return }
        try await api.deleteNamesInBrowser()
        namesSentAt = nil
        defaults.removeObject(forKey: "chatman.namesSentAt")
    }

    // MARK: - Notifications

    /// Whether this build can receive notifications of its own at all. Only a build signed
    /// with a paid developer account can: see `ChatmanPushCapable` in the Info.plist.
    public static var buildCanPush: Bool {
        (Bundle.main.object(forInfoDictionaryKey: "ChatmanPushCapable") as? String) == "YES"
    }

    /// `sandbox` for a build run from Xcode, `production` for TestFlight and the App Store.
    /// Set per build configuration, never guessed from `DEBUG`.
    public static var pushEnvironment: String {
        let value = Bundle.main.object(forInfoDictionaryKey: "ChatmanPushEnvironment") as? String
        return value == "production" ? "production" : "sandbox"
    }

    /// Which way notifications come, as chosen on this device.
    public var pushChannel: PushChannel {
        get {
            defaults.string(forKey: "chatman.pushChannel").flatMap(PushChannel.init(rawValue:))
                ?? (Self.buildCanPush ? .chatman : .nextcloud)
        }
        set { defaults.set(newValue.rawValue, forKey: "chatman.pushChannel") }
    }

    /// Why Chatman's own notifications can't be chosen, or `nil` when they can.
    public var chatmanPushUnavailableReason: String? {
        if !Self.buildCanPush {
            return String(localized: "This version of Chatman can't receive its own notifications.", bundle: .module)
        }
        if chatmanStatus?.notify?.chatmanPush?.allowed == false {
            return String(localized: "Your administrator hasn't turned on Chatman notifications.", bundle: .module)
        }
        return chatmanPushProblem
    }

    /// Switches channel. Leaving Chatman's own tells the server to stop.
    public func choosePushChannel(_ channel: PushChannel) async {
        let previous = pushChannel
        pushChannel = channel
        guard channel != .chatman, previous == .chatman, let api, isChatman else { return }
        try? await api.unregisterChatmanPush()
    }

    /// Registers with Chatman Thuis for its own notifications, with a new key every time.
    ///
    /// The previous key stays until the server has the new one: a notification already on its
    /// way was sealed with it.
    public func registerChatmanPush(token: Data, appID: String) async {
        guard let api, isChatman, pushChannel == .chatman else { return }
        let key = ChatmanKeychain.makePushKey()
        do {
            _ = try await api.registerChatmanPush(.init(
                env: Self.pushEnvironment, appID: appID, token: token, key: key
            ))
            ChatmanKeychain.confirmPushKey()
            chatmanPushProblem = nil
            pushState = .on
        } catch let error as MatrixError {
            switch error.chatmanCode {
            case "CHATMAN_PUSH_NOT_ALLOWED", "CHATMAN_PUSH_GATEWAY_UNKNOWN":
                chatmanPushProblem = String(localized: "Your administrator hasn't turned on Chatman notifications.", bundle: .module)
            case "CHATMAN_BAD_REQUEST":
                chatmanPushProblem = String(localized: "This version of Chatman doesn't match your administrator's settings.", bundle: .module)
            default:
                chatmanPushProblem = error.localizedDescription
            }
            // Not repeated until the next launch; notifications come through Nextcloud.
            pushChannel = .nextcloud
            pushState = .failed(chatmanPushProblem ?? "")
        } catch {
            pushState = .failed(error.localizedDescription)
        }
    }
}
