import UserNotifications

/// Opens a notification from Chatman Thuis on the device itself.
///
/// What arrives from Apple is only a sealed block: no name, no text, no room. This opens it
/// with the key the app made and keeps in the keychain it shares with this extension, fills
/// in the notification, and takes away the older ones it replaces. Nothing goes over the
/// network here; everything is in the block.
///
/// Built from three files only: this one, and `PushEnvelope.swift` and
/// `PushPresentation.swift` from ChatmanKit, compiled straight in. Not ChatmanKit as a whole:
/// an extension has a small memory budget.
final class NotificationService: UNNotificationServiceExtension {

    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var fallback: UNMutableNotificationContent?

    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        self.contentHandler = contentHandler

        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            contentHandler(request.content)
            return
        }
        content.body = ChatmanNotifications.fallbackBody
        fallback = content

        let envelope: PushEnvelope
        do {
            envelope = try PushEnvelope.open(userInfo: request.content.userInfo, keys: Self.keys())
        } catch {
            // Before the first unlock the key can't be read, or the block didn't open:
            // "New message" stays.
            contentHandler(content)
            return
        }

        Task {
            await ChatmanNotifications.tidy(after: envelope)
            if ChatmanNotifications.fill(content, from: envelope) {
                contentHandler(content)
            } else {
                // A read marker: nothing to show. Without the filtering entitlement iOS still
                // shows what it was given, so the server sends these silently instead.
                contentHandler(UNNotificationContent())
            }
        }
    }

    override func serviceExtensionTimeWillExpire() {
        if let contentHandler, let fallback {
            contentHandler(fallback)
        }
    }

    /// The keys from the keychain shared with the app: the newest first.
    private static func keys() -> [Data] {
        let group = Bundle.main.object(forInfoDictionaryKey: "ChatmanKeychainGroup") as? String
        return ["pushKey", "pushKeyPrevious"].compactMap { account in
            var query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "com.example.Chatman.thuis",
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            if let group, !group.isEmpty, !group.hasPrefix("$(") {
                query[kSecAttrAccessGroup as String] = group
            }
            var result: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
            return result as? Data
        }
    }
}
