import Foundation
import ChatmanKit

/// The two kinds of `chatman://` link the app answers.
///
/// - `chatman://pair?…`: the QR code from the browser, opened with the Camera app.
/// - `chatman://room/<room>?event=<event>`: a notification, or the browser's "open in the app".
enum ChatmanLinks {

    @MainActor
    static func handle(_ url: URL, in session: ChatSession) {
        guard url.scheme?.lowercased() == "chatman" else { return }

        switch url.host()?.lowercased() {
        case "pair":
            // Only from the pairing screen. A device already in use isn't re-paired by a link
            // that happens to be opened.
            guard session.credentials == nil else { return }
            session.incomingPairLink = url

        case "room":
            // The room ID was percent-encoded as a whole; the first path segment is all of it.
            let encoded = url.path(percentEncoded: true).split(separator: "/").first.map(String.init)
            guard let room = encoded?.removingPercentEncoding, room.hasPrefix("!") else { return }
            session.open(conversationID: room)

        default:
            break
        }
    }
}
