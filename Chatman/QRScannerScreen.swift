import SwiftUI
import AVFoundation
import ChatmanKit

/// The camera, looking for the QR code Chatman shows in the browser.
///
/// Only Chatman's own codes are taken. Anything else gets one line saying so, and the camera
/// keeps looking: pointing at the wrong code is a moment, not an error to dismiss.
struct QRScannerScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    let onLink: (ChatmanPairing.Link) -> Void
    /// No camera to scan with: the code is the other way in.
    var onEnterCode: () -> Void = {}

    @State private var access: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var complaint: String?
    @State private var complaintID = 0

    /// Only for the design preview, where there is no camera.
    var presetComplaint: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                switch access {
                case .authorized where QRCameraView.isAvailable:
                    QRCameraView(onCode: handle)
                        .ignoresSafeArea()
                    viewfinder
                case .notDetermined:
                    ProgressView()
                        .tint(.white)
                        .task {
                            _ = await AVCaptureDevice.requestAccess(for: .video)
                            access = AVCaptureDevice.authorizationStatus(for: .video)
                        }
                default:
                    unavailable
                }

                if let complaint {
                    VStack {
                        Spacer()
                        Label(complaint, systemImage: "qrcode")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .glassEffect(.regular, in: .capsule)
                            .padding(.bottom, 32)
                            .padding(.horizontal, 24)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                            .id(complaintID)
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
        }
        // Always dark, whatever presents it: the camera picture is the background.
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .onAppear { if let presetComplaint { complaint = presetComplaint } }
    }

    /// A square to aim with. Drawn, not required: the whole picture is searched.
    private var viewfinder: some View {
        RoundedRectangle(cornerRadius: 28, style: .continuous)
            .strokeBorder(.white.opacity(0.9), lineWidth: 3)
            .frame(width: 240, height: 240)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var unavailable: some View {
        if QRCameraView.isAvailable {
            ContentUnavailableView {
                Label("Camera off", systemImage: "camera.fill")
            } description: {
                Text("Allow Chatman to use the camera to scan the code.")
            } actions: {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView {
                Label("No camera", systemImage: "video.slash")
            } actions: {
                Button("Enter code", action: onEnterCode)
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func handle(_ string: String) {
        guard let url = URL(string: string) else { return complain(.notChatman) }
        do throws(ChatmanPairing.LinkError) {
            let link = try ChatmanPairing.parse(url)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onLink(link)
        } catch {
            complain(error)
        }
    }

    private func complain(_ error: ChatmanPairing.LinkError) {
        let text = error == .needsUpdate
            ? String(localized: "Update Chatman to pair this device.")
            : String(localized: "This QR code isn't from Chatman.")
        guard complaint != text else { return }
        withAnimation(.snappy) {
            complaint = text
            complaintID += 1
        }
    }
}

/// The capture session, as a view.
private struct QRCameraView: UIViewRepresentable {
    let onCode: (String) -> Void

    static var isAvailable: Bool {
        AVCaptureDevice.default(for: .video) != nil
    }

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        let session = AVCaptureSession()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill

        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input)
        else { return view }
        session.addInput(input)

        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return view }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(context.coordinator, queue: .main)
        output.metadataObjectTypes = [.qr]

        context.coordinator.session = session
        DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}

    static func dismantleUIView(_ uiView: PreviewView, coordinator: Coordinator) {
        let session = coordinator.session
        DispatchQueue.global(qos: .userInitiated).async { session?.stopRunning() }
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        let onCode: (String) -> Void
        nonisolated(unsafe) var session: AVCaptureSession?
        private var last: String?

        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func metadataOutput(
            _ output: AVCaptureMetadataOutput,
            didOutput objects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            guard let code = objects.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first,
                  code != last
            else { return }
            last = code
            onCode(code)
        }
    }
}
