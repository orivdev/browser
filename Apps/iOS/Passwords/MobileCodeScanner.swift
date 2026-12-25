import AVFoundation
import SwiftUI
import VisionKit

/// The camera, reading QR codes only. Nothing is recorded and no picture is kept.
struct MobileCodeScanner: UIViewControllerRepresentable {
    enum Access { case asking, allowed, denied, unavailable }

    let found: (String) -> Void
    let unavailable: () -> Void

    /// Asks for the camera the first time. Simulators have none.
    static func access() async -> Access {
        guard DataScannerViewController.isSupported else { return .unavailable }
        guard await AVCaptureDevice.requestAccess(for: .video) else { return .denied }
        return DataScannerViewController.isAvailable ? .allowed : .unavailable
    }

    func makeCoordinator() -> Coordinator { Coordinator(found: found, unavailable: unavailable) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        // Google Authenticator's codes are dense, so detail matters more than speed.
        let controller = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .accurate,
                                                   recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false,
                                                   isGuidanceEnabled: true, isHighlightingEnabled: true)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        context.coordinator.found = found
        if !controller.isScanning { context.coordinator.start { try controller.startScanning() } }
    }

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
        controller.delegate = nil
    }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var found: (String) -> Void
        private var unavailable: (() -> Void)?

        init(found: @escaping (String) -> Void, unavailable: @escaping () -> Void) {
            self.found = found
            self.unavailable = unavailable
        }

        func start(_ scan: () throws -> Void) {
            guard unavailable != nil else { return }
            do { try scan() } catch { failed() }
        }

        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            failed()
        }

        private func failed() {
            let notify = unavailable
            unavailable = nil
            notify?()
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            report(addedItems)
        }

        // A dense code is often seen before it can be read; the text comes with an update.
        func dataScanner(_ dataScanner: DataScannerViewController, didUpdate updatedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            report(updatedItems)
        }

        private func report(_ items: [RecognizedItem]) {
            for case .barcode(let code) in items {
                if let text = code.payloadStringValue { found(text) }
            }
        }
    }
}

/// The camera with what it needs around it: permission, and what to do without one.
struct MobileCodeCamera: View {
    @Environment(\.browserTheme) private var theme
    @State private var access = MobileCodeScanner.Access.asking
    let found: (String) -> Void

    var body: some View {
        Group {
            switch access {
            case .allowed:
                MobileCodeScanner(found: found) {
                    // Starting the scanner can fail during a SwiftUI update.
                    Task { @MainActor in access = .unavailable }
                }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Camera")
                    .accessibilityHint("Point it at the QR code")
            case .asking:
                theme.fill.overlay { ProgressView().accessibilityLabel("Starting the camera") }
            case .denied, .unavailable:
                VStack(spacing: OrivSpacing.medium) {
                    Image(systemName: access == .denied ? "video.slash" : "qrcode").font(OrivType.windowTitle)
                        .foregroundStyle(theme.textSecondary).accessibilityHidden(true)
                    Text(access == .denied ? PasswordsCodeSetupText.cameraOff : "Choose a picture of the QR code.")
                        .font(OrivType.detail).foregroundStyle(theme.textSecondary)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    if access == .denied {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                        .orivButton(.secondary)
                    }
                }
                .padding(OrivSpacing.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.fill)
            }
        }
        .task { access = await MobileCodeScanner.access() }
    }
}

/// The camera on its own, for one login's code. Closes with the first QR code it reads.
struct MobileCodeCameraSheet: View {
    @Environment(\.dismiss) private var dismiss
    let theme: Theme
    let found: (String) -> Void
    @State private var finished = false

    var body: some View {
        NavigationStack {
            MobileCodeCamera { text in
                guard !finished else { return }
                finished = true
                found(text)
            }
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle("Scan QR Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .environment(\.browserTheme, theme)
        .presentationDetents([.medium, .large])
    }
}
