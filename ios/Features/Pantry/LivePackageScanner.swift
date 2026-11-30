import SwiftUI
import Vision
import VisionKit

struct LivePackageButton: View {
    let workspaceID: UUID?
    let authorized: () -> Bool
    var acceptsTypedLabel = false
    var scanNext = false
    let typeBarcode: () -> Void
    let receive: (CapturedBarcode) -> Void
    private enum CameraResult { case barcode(CapturedBarcode), typeBarcode, unavailable }
    @State private var pending: CameraResult?
    @Environment(\.scenePhase) private var scene
    @Environment(\.pantryDigestPermissionPrompt) private var permissionPrompt
    @State private var scanning = false
    @State private var status: String?
    @State private var requesting = false

    var body: some View {
        Button {
            Task {
                guard scene == .active, authorized(), !requesting else { return }
                guard DataScannerViewController.isSupported else { unavailable(); return }
                requesting = true
                defer { requesting = false }
                do {
                    try await CameraCapturePermission.request(presenting: permissionPrompt?.presenter(for: workspaceID))
                    guard scene == .active, authorized() else { return }
                    guard DataScannerViewController.isAvailable else { unavailable(); return }
                    status = nil
                    pending = nil
                    scanning = true
                } catch {
                    if scene == .active && authorized() { unavailable() }
                }
            }
        } label: {
            Label(pantryText(scanNext ? "Scan next barcode" : "Scan a live barcode"), systemImage: "barcode.viewfinder")
                .font(.headline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .disabled(requesting)
        .accessibilityIdentifier("productBatch.live")
        .fullScreenCover(isPresented: $scanning, onDismiss: completeScan) {
            NavigationStack {
                if authorized(), scene == .active {
                    PackageCamera { code in
                        guard scanning, scene == .active, authorized() else { return }
                        pending = code.map(CameraResult.barcode) ?? .unavailable
                        scanning = false
                    }
                    .navigationTitle(pantryText("Scan a live barcode"))
                    .navigationBarTitleDisplayMode(.inline)
                    .safeAreaInset(edge: .bottom) {
                        Button {
                            pending = .typeBarcode
                            scanning = false
                        } label: {
                            Label(pantryText("Type barcode"), systemImage: "keyboard")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered).padding().background(.regularMaterial)
                        .accessibilityIdentifier("productBatch.cameraTypeBarcode")
                    }
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(pantryText("Cancel")) { scanning = false } } }
                }
            }
        }
        .onChange(of: scene) { _, phase in if phase == .background { pending = nil; scanning = false } }
        .onChange(of: authorized()) { _, allowed in if !allowed { pending = nil; scanning = false } }
        if let status {
            Text(status).foregroundStyle(Theme.secondary)
            Button(pantryText("Type barcode"), action: typeBarcode)
                .frame(minHeight: 44).accessibilityIdentifier("productBatch.typeAfterCamera")
        }
    }
    private func completeScan() {
        defer { pending = nil }
        guard scene == .active, authorized() else { return }
        switch pending {
        case .barcode(let code): receive(code)
        case .typeBarcode: typeBarcode()
        case .unavailable: unavailable()
        case nil: break
        }
    }
    private func unavailable() {
        scanning = false
        status = pantryText(acceptsTypedLabel ? "Live scanning is unavailable. Choose a photo, or type the product name, label or code." :
                            "Live scanning is unavailable. Choose a photo or type the code.")
    }
}

private struct PackageCamera: UIViewControllerRepresentable {
    let finished: (CapturedBarcode?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(finished) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let types: [VNBarcodeSymbology] = [.ean8, .ean13, .upce, .code128, .qr, .dataMatrix, .gs1DataBarExpanded]
        let controller = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: types)], qualityLevel: .balanced,
            recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false, isHighlightingEnabled: true)
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        guard !controller.isScanning, !context.coordinator.resolved else { return }
        do { try controller.startScanning() } catch { Task { @MainActor in context.coordinator.finish(nil) } }
    }
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
        controller.delegate = nil
    }
    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let finished: (CapturedBarcode?) -> Void
        private(set) var resolved = false
        init(_ finished: @escaping (CapturedBarcode?) -> Void) { self.finished = finished }
        func finish(_ code: CapturedBarcode?) {
            guard !resolved else { return }
            resolved = true
            finished(code)
        }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                guard case .barcode(let barcode) = item, let raw = barcode.payloadStringValue else { continue }
                let code = CapturedBarcode(symbology: barcode.observation.symbology.rawValue, value: raw,
                                           isGS1: barcode.observation.isGS1DataCarrier ? true : nil)
                if (try? code.validate()) != nil { dataScanner.stopScanning(); finish(code); return }
            }
        }
        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            finish(nil)
        }
    }
}
