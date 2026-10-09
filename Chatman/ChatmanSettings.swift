import SwiftUI
import ChatmanKit

/// Settings that only exist for a device paired with Chatman Thuis: this device, its watch,
/// and the names for the browser.
struct ChatmanDeviceSection: View {
    @Environment(ChatSession.self) private var session

    @State private var isConfirmingNames = false
    @State private var isConfirmingDelete = false
    @State private var isSending = false
    @State private var problem: String?

    var body: some View {
        Section {
            if let expiry = session.chatmanStatus?.device?.expiry {
                LabeledContent("Expires") {
                    Text(expiry, format: .dateTime.day().month().year())
                }
            }

            watchRow
        } header: {
            Text("Chatman Thuis")
        } footer: {
            if case .failed(let reason) = session.watchLink {
                Text(reason)
            }
        }

        Section {
            Button {
                isConfirmingNames = true
            } label: {
                HStack {
                    Label("Send names to browser", systemImage: "person.crop.rectangle.stack")
                    Spacer()
                    if isSending { ProgressView() }
                }
            }
            .disabled(isSending)
            .confirmationDialog(
                "Send names to the browser?",
                isPresented: $isConfirmingNames,
                titleVisibility: .visible
            ) {
                Button("Send names") { send() }
            } message: {
                Text("Contact names of the people you chat with go to your own server, without phone numbers. Its administrator could read them.")
            }

            if session.namesSentAt != nil {
                Button("Delete names in browser", role: .destructive) {
                    isConfirmingDelete = true
                }
                .confirmationDialog(
                    "Delete the names in the browser?",
                    isPresented: $isConfirmingDelete,
                    titleVisibility: .visible
                ) {
                    Button("Delete names", role: .destructive) { delete() }
                }
            }
        } footer: {
            if let problem {
                Text(problem).foregroundStyle(.red)
            } else if let sent = session.namesSentAt {
                Text("Last sent \(sent.formatted(date: .abbreviated, time: .shortened))")
            }
        }
    }

    @ViewBuilder
    private var watchRow: some View {
        switch session.watchLink {
        case nil:
            EmptyView()
        case .connected:
            LabeledContent("Apple Watch") {
                Label("Connected", systemImage: "checkmark.circle.fill")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(.green)
            }
        case .waiting:
            LabeledContent("Apple Watch") {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for your watch…")
                }
            }
        case .notInstalled:
            LabeledContent("Apple Watch", value: String(localized: "Install Chatman on your Apple Watch"))
        case .failed:
            Button {
                Task { await session.provisionWatch(force: true) }
            } label: {
                LabeledContent("Apple Watch") {
                    Label("Try again", systemImage: "arrow.clockwise")
                }
            }
        }
    }

    private func send() {
        isSending = true
        problem = nil
        Task {
            defer { isSending = false }
            do {
                try await session.sendNamesToBrowser()
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func delete() {
        problem = nil
        Task {
            do {
                try await session.deleteNamesInBrowser()
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

/// Which way notifications come: Chatman's own, through the Nextcloud app, or none.
struct ChatmanNotificationSection: View {
    @Environment(ChatSession.self) private var session
    @State private var channel: PushChannel = .nextcloud

    var body: some View {
        let unavailable = session.chatmanPushUnavailableReason

        Section {
            Picker("Notifications", selection: $channel) {
                Text("Chatman").tag(PushChannel.chatman)
                    .foregroundStyle(unavailable == nil ? .primary : .tertiary)
                    .disabled(unavailable != nil)
                Text("Nextcloud app").tag(PushChannel.nextcloud)
                Text("Off").tag(PushChannel.none)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("Notifications")
        } footer: {
            if let unavailable {
                Text(unavailable)
            }
        }
        .onAppear { channel = effective(session.pushChannel, unavailable: unavailable) }
        .onChange(of: channel) { _, chosen in
            guard chosen != session.pushChannel else { return }
            if chosen == .chatman, unavailable != nil {
                channel = effective(session.pushChannel, unavailable: unavailable)
                return
            }
            Task {
                await session.choosePushChannel(chosen)
                if chosen == .chatman { await PushRegistrar.enable() }
            }
        }
    }

    /// Chatman's own can't be the choice while it's unavailable; the Nextcloud app is what
    /// actually delivers then.
    private func effective(_ chosen: PushChannel, unavailable: String?) -> PushChannel {
        chosen == .chatman && unavailable != nil ? .nextcloud : chosen
    }
}
