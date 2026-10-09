import Foundation
#if canImport(UserNotifications)
import UserNotifications

// Like PushEnvelope.swift, compiled into the notification extension on its own as well, so
// nothing here reaches into the rest of ChatmanKit.

/// Turns an opened notification into what the lock screen shows, and tidies up after it.
public enum ChatmanNotifications {

    #if SWIFT_PACKAGE
    private static let strings = Bundle.module
    #else
    private static let strings = Bundle.main
    #endif

    /// What stands when nothing better can be shown: the block couldn't be opened, the key
    /// wasn't there before the first unlock, or time ran out.
    public static var fallbackBody: String {
        String(localized: "New message", bundle: strings)
    }

    /// Fills in `content` from an opened envelope. Returns `false` when nothing should be
    /// shown at all, as for a read marker.
    public static func fill(_ content: UNMutableNotificationContent, from envelope: PushEnvelope) -> Bool {
        switch envelope.kind {
        case "read":
            return false

        case "ping":
            // Nothing in it: no room, no time, no count. One notification, always the same,
            // and a tap opens the list.
            content.title = "Chatman"
            content.body = String(localized: "There's a new message", bundle: strings)
            content.threadIdentifier = ""
            content.userInfo["chatman_link"] = "chatman://list"
            return true

        default:
            if let title = envelope.title, !title.isEmpty { content.title = title }
            content.body = envelope.body.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackBody
            if let room = envelope.room {
                content.threadIdentifier = PushEnvelope.thread(for: room)
            }
            if let count = envelope.count {
                content.badge = NSNumber(value: count)
            }
            if let link = envelope.link {
                content.userInfo["chatman_link"] = link.absoluteString
            }
            return true
        }
    }

    /// Takes away what a new notification replaces, or what a read marker cleared: the
    /// earlier ones of the same chat, every Chatman one for a ping or "all read".
    public static func tidy(after envelope: PushEnvelope) async {
        let centre = UNUserNotificationCenter.current()
        let delivered = await centre.deliveredNotifications()

        let wholeSlate = envelope.isPing || (envelope.kind == "read" && envelope.room == nil)
        let thread = envelope.room.map(PushEnvelope.thread(for:))

        let stale = delivered.filter { notification in
            wholeSlate || notification.request.content.threadIdentifier == thread
        }.map(\.request.identifier)

        if !stale.isEmpty {
            centre.removeDeliveredNotifications(withIdentifiers: stale)
        }

        #if os(iOS)
        if envelope.kind == "read", envelope.room == nil {
            try? await centre.setBadgeCount(0)
        }
        #endif
    }
}
#endif
