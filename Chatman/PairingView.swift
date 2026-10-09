import SwiftUI
import ChatmanKit

/// The first screen without a session: pair with Chatman Thuis, or sign in to a Matrix server
/// of your own.
///
/// Pairing is what almost everyone does, so it gets the two big buttons; the code from the
/// browser can be scanned or typed. Matrix stays one tap away for whoever runs their own.
struct PairingView: View {
    @Environment(ChatSession.self) private var session

    @State private var path: [PairingStep] = []
    @State private var isScanning = false

    /// Only for the design preview: a step to open on.
    var initialPath: [PairingStep] = []

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                Spacer()

                VStack(spacing: 16) {
                    ChatmanMark()
                        .foregroundStyle(.tint)
                        .frame(width: 104, height: 104)
                        .accessibilityHidden(true)

                    Text(verbatim: "Chatman")
                        .chatmanFont(size: 34, weight: .bold, relativeTo: .largeTitle)

                    if let notice = session.chatmanNotice {
                        NoticeLabel(notice: notice)
                            .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 32)

                Spacer()

                VStack(spacing: 12) {
                    Button {
                        isScanning = true
                    } label: {
                        Label("Scan QR code", systemImage: "qrcode.viewfinder")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    NavigationLink(value: PairingStep.code) {
                        Label("Enter code", systemImage: "keyboard")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    NavigationLink(value: PairingStep.matrix) {
                        Text("Sign in with Matrix")
                            .font(.subheadline)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }
                .controlSize(.large)
                .buttonBorderShape(.capsule)
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
            }
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
            .navigationDestination(for: PairingStep.self) { step in
                switch step {
                case .code:
                    CodeEntryView(path: $path)
                case .matrix:
                    SignInView()
                case .connect(let request):
                    PairingProgressView(request: request, path: $path, isScanning: $isScanning)
                }
            }
        }
        .fullScreenCover(isPresented: $isScanning) {
            QRScannerScreen { link in
                isScanning = false
                path = [.connect(.link(link))]
            } onEnterCode: {
                isScanning = false
                path = [.code]
            }
        }
        .onAppear {
            if path.isEmpty, !initialPath.isEmpty { path = initialPath }
        }
        .onChange(of: session.incomingPairLink, initial: true) { _, url in
            guard let url else { return }
            session.incomingPairLink = nil
            isScanning = false
            do throws(ChatmanPairing.LinkError) {
                path = [.connect(.link(try ChatmanPairing.parse(url)))]
            } catch {
                path = [.connect(.invalid(error))]
            }
        }
    }
}

/// Where the pairing stack can go.
enum PairingStep: Hashable {
    case code
    case matrix
    case connect(PairingRequest)
}

/// One attempt at pairing, and what it was started from.
enum PairingRequest: Hashable {
    case link(ChatmanPairing.Link)
    case code(address: URL, code: String)
    /// A link that didn't hold up; shown as the error it is.
    case invalid(ChatmanPairing.LinkError)

    var serverName: String {
        switch self {
        case .link(let link): link.serverName
        case .code(let address, _): address.host() ?? address.absoluteString
        case .invalid: ""
        }
    }
}

/// Why the pairing screen is back, in one line under the name.
private struct NoticeLabel: View {
    let notice: ChatmanNotice

    var body: some View {
        Text(notice == .retired
             ? "Chatman was removed from this Nextcloud. Your messages in WhatsApp and Signal are still on your phone."
             : "This device was disconnected. Pair again with the QR code in Chatman in your browser.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Typing the code

/// The address of your Nextcloud and the code from the browser.
struct CodeEntryView: View {
    @Binding var path: [PairingStep]

    @State private var address = ""
    @State private var code = ""
    @FocusState private var focused: Field?

    /// Only for the design preview.
    var preset: (address: String, code: String)?

    private enum Field { case address, code }

    private var server: Homeserver? { Homeserver(string: address) }
    private var normalized: String? { ChatmanPairing.normalizedCode(code) }

    /// Wrong as soon as it can be seen to be wrong: a letter that is never in a code, or eight
    /// characters that don't make one. Said before anything is sent.
    private var codeIsWrong: Bool {
        !ChatmanPairing.couldBeCode(code)
            || (code.filter { $0 != "-" }.count >= 8 && normalized == nil)
    }

    var body: some View {
        Form {
            Section("Nextcloud") {
                TextField(text: $address, prompt: Text(verbatim: "cloud.example.com")) {
                    Text("Nextcloud")
                }
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focused, equals: .address)
                .submitLabel(.next)
                .onSubmit { focused = .code }
            }

            Section {
                TextField(text: $code, prompt: Text(verbatim: "K7PX-9MQ2")) {
                    Text("Code")
                }
                .font(.title3.monospaced())
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .focused($focused, equals: .code)
                .submitLabel(.go)
                .onSubmit(connect)
                .onChange(of: code) { _, typed in
                    let shaped = ChatmanPairing.formatted(typed)
                    if shaped != typed { code = shaped }
                }
            } header: {
                Text("Code")
            } footer: {
                if codeIsWrong {
                    Label("This code isn't right. A code has 8 characters, without 0, O, 1 or I.",
                          systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                }
            }

            Section {
                Button(action: connect) {
                    Text("Connect")
                        .frame(maxWidth: .infinity)
                }
                .disabled(server == nil || normalized == nil)
            }
        }
        .navigationTitle("Enter code")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let preset {
                address = preset.address
                code = preset.code
            } else {
                focused = address.isEmpty ? .address : .code
            }
        }
    }

    private func connect() {
        guard let server, let normalized else { return }
        focused = nil
        path.append(.connect(.code(address: server.url, code: normalized)))
    }
}

// MARK: - Connecting

/// Asks for the local network first, once, then pairs, and says plainly what happened.
struct PairingProgressView: View {
    @Environment(ChatSession.self) private var session
    @Environment(\.openURL) private var openURL

    let request: PairingRequest
    @Binding var path: [PairingStep]
    @Binding var isScanning: Bool

    @AppStorage("chatman.localNetworkExplained") private var explained = false
    @State private var phase: Phase = .idle

    /// Only for the design preview.
    var presetPhase: Phase?

    enum Phase: Equatable {
        case idle
        case connecting
        case failed(String, canRetry: Bool, isNetwork: Bool)
    }

    var body: some View {
        Group {
            switch (phase, explained) {
            case (.failed(let message, let canRetry, let isNetwork), _):
                failure(message, canRetry: canRetry, isNetwork: isNetwork)
            case (_, false) where presetPhase == nil:
                primer
            default:
                connecting
            }
        }
        .navigationTitle(request.serverName)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if let presetPhase { phase = presetPhase; return }
            if case .invalid(let error) = request {
                phase = .failed(error == .needsUpdate
                                ? String(localized: "Update Chatman to pair this device.")
                                : String(localized: "This QR code isn't from Chatman."),
                                canRetry: false, isNetwork: false)
                return
            }
            if explained { await pair() }
        }
    }

    /// Before iOS asks about the local network: what to choose.
    private var primer: some View {
        ContentUnavailableView {
            Label("Local network", systemImage: "wifi")
        } description: {
            Text("Choose Allow so Chatman can reach your Nextcloud at home.")
        } actions: {
            Button {
                explained = true
                Task { await pair() }
            } label: {
                Text("Continue")
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var connecting: some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
            Text("Connecting…")
                .chatmanFont(size: 17, weight: .semibold, relativeTo: .headline)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func failure(_ message: String, canRetry: Bool, isNetwork: Bool) -> some View {
        ContentUnavailableView {
            Label("Couldn't pair",
                  systemImage: isNetwork ? "antenna.radiowaves.left.and.right.slash" : "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            VStack(spacing: 12) {
                if canRetry {
                    Button {
                        Task { await pair() }
                    } label: {
                        Text("Try again")
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button {
                        startOver()
                    } label: {
                        Text(isCode ? "Enter code" : "Scan again")
                    }
                    .buttonStyle(.borderedProminent)
                }

                if isNetwork {
                    // Most often the local network was refused: the one setting that can't
                    // be asked for again from inside the app.
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
            }
        }
    }

    private var isCode: Bool {
        if case .code = request { return true }
        return false
    }

    private func startOver() {
        if isCode {
            path.removeLast()
        } else {
            path = []
            isScanning = true
        }
    }

    private func pair() async {
        phase = .connecting

        let proof: ChatmanPairing.Proof
        let addresses: [URL]
        let prefix: String

        switch request {
        case .link(let link):
            proof = .secret(link.secret)
            addresses = link.addresses
            prefix = link.prefix
        case .code(let address, let code):
            proof = .code(code)
            addresses = [address]
            prefix = ChatmanPairing.defaultPrefix
        case .invalid:
            return
        }

        do throws(MatrixError) {
            try await session.pair(proof, addresses: addresses, prefix: prefix)
            // The session takes over from here: the root shows the conversations arriving.
        } catch {
            var isNetwork = false
            if case .network = error { isNetwork = true }
            // A used or rate-limited code can only fail again, and each attempt counts
            // against this network. Only a new code gets another go.
            phase = .failed(ChatmanPairing.message(for: error),
                            canRetry: !ChatmanPairing.locksCode(error), isNetwork: isNetwork)
        }
    }
}
