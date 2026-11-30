import SwiftUI
import Vision
import VisionKit

struct LivePackageResult {
    struct Action {
        let label: String
        let run: () -> Void
    }
    let title: String
    var details: [String] = []
    var review: Action?
}

enum LivePackageDestination {
    case lookup((CapturedBarcode) -> Void)
    case batch((CapturedBarcode) -> LivePackageResult)
}

struct LivePackageButton: View {
    let workspaceID: UUID?
    let authorized: () -> Bool
    var acceptsTypedLabel = false
    var scanNext = false
    let typeBarcode: () -> Void
    let destination: LivePackageDestination
    private enum CameraResult { case barcode(CapturedBarcode), review(LivePackageResult.Action), typeBarcode, unavailable }
    @State private var result: LivePackageResult?
    @State private var cameraRound = UUID()
    @State private var collected = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var resultFocused: Bool
    @State private var pending: CameraResult?
    @Environment(\.scenePhase) private var scene
    @Environment(\.pantryDigestPermissionPrompt) private var permissionPrompt
    @State private var scanning = false
    @State private var status: String?
    @State private var requesting = false

    #if DEBUG && targetEnvironment(simulator)
    private var testCamera: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--ui-testing") && arguments.contains("--test-package-camera")
    }
    #endif

    var body: some View {
        Button {
            Task {
                guard scene == .active, authorized(), !requesting else { return }
                #if DEBUG && targetEnvironment(simulator)
                if testCamera { startSession(); return }
                #endif
                guard DataScannerViewController.isSupported else { unavailable(); return }
                requesting = true
                defer { requesting = false }
                do {
                    try await CameraCapturePermission.request(presenting: permissionPrompt?.presenter(for: workspaceID))
                    guard scene == .active, authorized() else { return }
                    guard DataScannerViewController.isAvailable else { unavailable(); return }
                    startSession()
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
                    Group {
                        if typeSize.isAccessibilitySize, let result {
                            ScrollView { resultPanel(result) }
                        } else {
                            camera.safeAreaInset(edge: .bottom) {
                                if let result { resultPanel(result).background(.regularMaterial) }
                                else { typeInCamera }
                            }
                        }
                    }
                    .navigationTitle(pantryText("Scan a live barcode"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(pantryText(collected ? "Done" : "Cancel")) { scanning = false }
                        }
                    }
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
    private func startSession() {
        status = nil
        pending = nil
        result = nil
        collected = false
        cameraRound = UUID()
        scanning = true
    }

    @ViewBuilder private var camera: some View {
        let round = cameraRound
        #if DEBUG && targetEnvironment(simulator)
        if testCamera {
            ZStack {
                Color.black
                if result == nil {
                    Button {
                        decoded(CapturedBarcode(symbology: "EAN-13", value: "4006381333931"), round: round)
                    } label: { Text(verbatim: "Read fixture barcode") }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("productBatch.fixtureRead")
                }
            }
        } else { PackageCamera { decoded($0, round: round) }.id(round) }
        #else
        PackageCamera { decoded($0, round: round) }.id(round)
        #endif
    }

    private func decoded(_ code: CapturedBarcode?, round: UUID) {
        guard scanning, scene == .active, authorized(), round == cameraRound, result == nil else { return }
        guard let code else { pending = .unavailable; scanning = false; return }
        switch destination {
        case .lookup:
            pending = .barcode(code)
            scanning = false
        case .batch(let stage):
            result = stage(code)
            collected = true
            resultFocused = true
        }
    }

    private var typeInCamera: some View {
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

    private func resultPanel(_ result: LivePackageResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(result.title).font(.headline)
                ForEach(result.details.indices, id: \.self) { index in
                    Text(verbatim: result.details[index]).font(.subheadline)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityFocused($resultFocused)
            .accessibilityIdentifier("productBatch.cameraResult")
            if let review = result.review {
                Button {
                    pending = .review(review)
                    scanning = false
                } label: { Text(review.label).frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.bordered).accessibilityIdentifier("productBatch.cameraReview")
            }
            Button {
                self.result = nil
                resultFocused = false
                cameraRound = UUID()
            } label: {
                Label(pantryText("Scan next barcode"), systemImage: "barcode.viewfinder")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent).accessibilityIdentifier("productBatch.cameraNext")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding()
    }

    private func completeScan() {
        defer { pending = nil; result = nil }
        guard scene == .active, authorized() else { return }
        switch pending {
        case .barcode(let code):
            if case .lookup(let resolve) = destination { resolve(code) }
        case .review(let action): action.run()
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
