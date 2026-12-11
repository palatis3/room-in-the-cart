import SwiftUI
import Vision
import VisionKit

struct LivePackageResult {
    struct Action {
        let label: String
        let run: () -> Void
    }
    struct CountControls {
        let count: String
        let alternateCount: String
        let canIncrement: Bool
        let canUndo: Bool
        let update: (_ undo: Bool) -> LivePackageResult?
    }
    let title: String
    var details: [String] = []
    var review: Action?
    var counting: CountControls?
    var separate: Action?
    var rejectNewRead: (() -> Bool)?
}

struct PackageCountActions: View {
    let controls: LivePackageResult.CountControls
    let inCamera: Bool
    let updated: (LivePackageResult) -> Void
    var body: some View {
        Button {
            if let next = controls.update(false) { updated(next) }
        } label: {
            Label(pantryText("Count one more package"), systemImage: "plus.circle")
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(PrimaryAction())
        .disabled(!controls.canIncrement)
        .accessibilityValue(controls.count)
        .accessibilityIdentifier(inCamera ? "productBatch.cameraCountOneMore" : "productBatch.countOneMore")
        Button {
            if let next = controls.update(true) { updated(next) }
        } label: {
            Label(pantryText("Undo last package"), systemImage: "arrow.uturn.backward")
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(PrimaryAction())
        .disabled(!controls.canUndo)
        .accessibilityIdentifier(inCamera ? "productBatch.cameraUndoOneMore" : "productBatch.undoOneMore")
    }
}

enum LivePackageDestination {
    case lookup((CapturedBarcode) -> Void)
    case batch((CapturedBarcode) -> LivePackageResult)
}

/// The host owns this session independently of the editable or virtualized Form rows.
@MainActor final class LivePackageSession: ObservableObject {
    fileprivate enum Completion { case barcode(CapturedBarcode), review(LivePackageResult.Action), typeBarcode, unavailable }
    @Published fileprivate(set) var presented = false
    @Published fileprivate(set) var unavailable = false
    fileprivate var pending: Completion?
    #if DEBUG && targetEnvironment(simulator)
    static var testCamera: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--ui-testing") && arguments.contains("--test-package-camera")
    }
    #endif
    fileprivate func start() { pending = nil; unavailable = false; presented = true }
    fileprivate func finish(_ completion: Completion? = nil) { pending = completion; presented = false }
    fileprivate func reportUnavailable() { unavailable = true }
}

struct LivePackageButton: View {
    @ObservedObject var session: LivePackageSession
    let workspaceID: UUID?
    let authorized: () -> Bool
    var acceptsTypedLabel = false
    var scanNext = false
    let typeBarcode: () -> Void
    @Environment(\.scenePhase) private var scene
    @Environment(\.pantryDigestPermissionPrompt) private var permissionPrompt
    @State private var requesting = false
    var body: some View {
        let scan = Button {
            Task {
                guard scene == .active, authorized(), !requesting else { return }
                #if DEBUG && targetEnvironment(simulator)
                if LivePackageSession.testCamera { session.start(); return }
                #endif
                guard DataScannerViewController.isSupported else { session.reportUnavailable(); return }
                requesting = true
                defer { requesting = false }
                do {
                    try await CameraCapturePermission.request(presenting: permissionPrompt?.presenter(for: workspaceID))
                    guard scene == .active, authorized() else { return }
                    guard DataScannerViewController.isAvailable else { session.reportUnavailable(); return }
                    session.start()
                } catch {
                    if scene == .active && authorized() { session.reportUnavailable() }
                }
            }
        } label: {
            Label(pantryText(scanNext ? "Scan next barcode" : "Scan a live barcode"), systemImage: "barcode.viewfinder")
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 32)
                .contentShape(Rectangle())
        }
        .disabled(requesting)
        .accessibilityIdentifier("productBatch.live")
        if scanNext || session.unavailable {
            scan.buttonStyle(.bordered).controlSize(.large)
        } else {
            scan.buttonStyle(PrimaryAction())
        }
        if session.unavailable {
            Text(pantryText(acceptsTypedLabel ? "Live scanning is unavailable. Choose a photo, or type the product name, label or code." :
                                "Live scanning is unavailable. Choose a photo or type the code."))
                .foregroundStyle(Theme.secondary)
            Button(pantryText("Type barcode"), action: typeBarcode)
                .frame(minHeight: 44).accessibilityIdentifier("productBatch.typeAfterCamera")
        }
    }
}

struct LivePackagePresentation: ViewModifier {
    @ObservedObject var session: LivePackageSession
    let authorized: () -> Bool
    let typeBarcode: () -> Void
    let destination: LivePackageDestination
    @Environment(\.scenePhase) private var scene

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: Binding(get: { session.presented }, set: { showing in
                if !showing && session.presented { session.finish() }
            }), onDismiss: completeScan) {
                LivePackageCapture(session: session, authorized: authorized, destination: destination)
            }
            .onChange(of: scene) { _, phase in if phase == .background { session.finish() } }
            .onChange(of: authorized()) { _, allowed in if !allowed { session.finish() } }
    }
    private func completeScan() {
        defer { session.pending = nil }
        guard scene == .active, authorized() else { return }
        switch session.pending {
        case .barcode(let code):
            if case .lookup(let resolve) = destination { resolve(code) }
        case .review(let action): action.run()
        case .typeBarcode: typeBarcode()
        case .unavailable: session.reportUnavailable()
        case nil: break
        }
    }
}

private struct LivePackageCapture: View {
    @ObservedObject var session: LivePackageSession
    let authorized: () -> Bool
    let destination: LivePackageDestination
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @AccessibilityFocusState private var resultFocused: Bool
    @State private var result: LivePackageResult?
    @State private var cameraRound = UUID()
    @State private var collected = false
    @State private var rejectedRead = false
    @AccessibilityFocusState private var rejectionFocused: Bool

    var body: some View {
        NavigationStack {
            if authorized(), scene == .active {
                Group {
                    if let result, typeSize.isAccessibilitySize || verticalSize == .compact {
                        ScrollView { resultPanel(result) }.background(Theme.canvas)
                    } else {
                        camera.safeAreaInset(edge: .bottom, spacing: 0) {
                            if let result {
                                ViewThatFits(in: .vertical) {
                                    resultPanel(result)
                                    ScrollView { resultPanel(result) }
                                }
                                .background(Theme.canvas)
                            } else {
                                VStack(spacing: 8) {
                                    if rejectedRead {
                                        Text(putawayText("Code removed. Scan the next package."))
                                            .accessibilityFocused($rejectionFocused)
                                    } else if verticalSize != .compact && !typeSize.isAccessibilitySize {
                                        Label(pantryText("Hold one barcode in view."), systemImage: "viewfinder")
                                            .font(.subheadline.weight(.medium))
                                    }
                                    typeInCamera
                                }
                                .foregroundStyle(Theme.ink)
                                .padding(.horizontal).padding(.vertical, 10)
                                .background(Theme.canvas)
                            }
                        }
                    }
                }
                .privacySensitive()
                .navigationTitle(pantryText("Scan a live barcode"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(pantryText(collected ? "Done" : "Cancel")) { session.finish() }
                    }
                }
            }
        }
    }

    @ViewBuilder private var camera: some View {
        let round = cameraRound
        #if DEBUG && targetEnvironment(simulator)
        if LivePackageSession.testCamera {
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
        guard session.presented, scene == .active, authorized(), round == cameraRound, result == nil else { return }
        guard let code else { session.finish(.unavailable); return }
        switch destination {
        case .lookup:
            session.finish(.barcode(code))
        case .batch(let stage):
            rejectedRead = false
            result = stage(code)
            collected = true
            resultFocused = true
        }
    }

    private var typeInCamera: some View {
        Button {
            session.finish(.typeBarcode)
        } label: {
            Label(pantryText("Type barcode"), systemImage: "keyboard")
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("productBatch.cameraTypeBarcode")
    }

    private func resultPanel(_ result: LivePackageResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                if !typeSize.isAccessibilitySize {
                    PantrySectionIcon("barcode")
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(result.title).marketJournalTitle(.title2)
                    ForEach(result.details.indices, id: \.self) { index in
                        let detail = result.details[index]
                        let isCount = detail == result.counting?.count
                        ZStack(alignment: .leading) {
                            if isCount, let counting = result.counting {
                                // Reserve both line wraps so the controls stay in place for Undo.
                                Text(verbatim: counting.alternateCount).hidden().accessibilityHidden(true)
                            }
                            Text(verbatim: detail)
                        }
                        .font(isCount ? .headline : .subheadline)
                        .monospacedDigit()
                        .foregroundStyle(isCount ? Theme.action : Theme.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .pantryPaper()
            .accessibilityElement(children: .combine)
            .accessibilityFocused($resultFocused)
            .accessibilityIdentifier("productBatch.cameraResult")
            if let counting = result.counting {
                PackageCountActions(controls: counting, inCamera: true) { self.result = $0 }
            }
            if let separate = result.separate {
                Button {
                    session.finish(.review(separate))
                } label: { Label(separate.label, systemImage: "square.split.2x1").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.bordered).accessibilityIdentifier("productBatch.cameraSeparate")
            }
            if let review = result.review {
                Button {
                    session.finish(.review(review))
                } label: { Label(review.label, systemImage: "pencil").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.bordered).accessibilityIdentifier("productBatch.cameraReview")
            }
            if let reject = result.rejectNewRead {
                let round = cameraRound
                Button(putawayText("Wrong code · scan again")) {
                    guard session.presented, scene == .active, authorized(), round == cameraRound else { return }
                    if reject() {
                        self.result = nil
                        rejectedRead = true
                        cameraRound = UUID()
                        rejectionFocused = true
                    } else {
                        self.result = LivePackageResult(title: putawayText("The scan changed. Review the current batch."))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityIdentifier("productBatch.cameraReject")
            }
            let scanNext = Button {
                self.result = nil
                resultFocused = false
                cameraRound = UUID()
            } label: {
                Label(pantryText("Scan next barcode"), systemImage: "barcode.viewfinder")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .accessibilityIdentifier("productBatch.cameraNext")
            if result.counting == nil { scanNext.buttonStyle(PrimaryAction()) }
            else { scanNext.buttonStyle(.bordered) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding()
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
