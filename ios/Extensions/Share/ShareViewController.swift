import UIKit
import UniformTypeIdentifiers
import SwiftUI
import DeviceSurfaces
import CoreDomain

final class ShareViewController: UIViewController {
    private let model = ShareComposerModel()
    private var generation = UUID()
    override func viewDidLoad() {
        super.viewDidLoad()
        model.onCancel = { [weak self] in
            self?.generation = UUID()
            self?.extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
        }
        model.onSaved = { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) }
        let hosted = UIHostingController(rootView: ShareComposerView(model: model))
        addChild(hosted); hosted.view.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(hosted.view)
        NSLayoutConstraint.activate([hosted.view.leadingAnchor.constraint(equalTo: view.leadingAnchor), hosted.view.trailingAnchor.constraint(equalTo: view.trailingAnchor), hosted.view.topAnchor.constraint(equalTo: view.topAnchor), hosted.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)])
        hosted.didMove(toParent: self)
        loadSelection()
    }
    private func loadSelection() {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem], items.count == 1 else { model.reject(); return }
        let expected = generation
        let item = items[0]
        let providers = item.attachments ?? []
        if providers.count == 1, let provider = providers.first {
            let type: UTType?
            if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) { type = .pdf }
            else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) { type = .image }
            else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
                    provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                type = .plainText
            } else { type = nil }
            if let type {
                loadReceipt(provider, type: type, generation: expected)
                return
            }
        }
        let urls = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }
        if !urls.isEmpty {
            let companions = providers.filter { !$0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }
            guard urls.count == 1, let provider = urls.first, companions.count <= 1,
                  companions.allSatisfy({ $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) })
            else { model.rejectLink(); return }
            if let text = item.attributedContentText?.string,
               SelectedTextInbox.fitsEnvelope(original: text), !text.contains("\0"),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                model.alternativeText = text
            } else if let textProvider = companions.first {
                SelectedTextInbox.loadPlainText(from: textProvider) { [weak self] result in
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == expected, self.model.completion == nil, case .success(let text) = result else { return }
                        self.model.alternativeText = text
                    }
                }
            }
            SharedCaptureEnvelope.loadRecipeURL(from: provider) { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == expected else { return }
                    switch result {
                    case .success(let link): self.model.accept(link)
                    case .failure: self.model.rejectLink()
                    }
                }
            }
            return
        }
        SelectedTextInbox.loadSelectedText(from: item) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, self.generation == expected else { return }
                switch result {
                case .success(let text): self.model.accept(text)
                case .failure(.capacity):
                    if let text = item.attributedContentText?.string, text.utf8.count <= SharedReceiptDescriptor.maximumBytes {
                        self.model.acceptReceipt(.success(Data(text.utf8)), kind: .text)
                    } else if providers.count == 1, let provider = providers.first,
                              provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                        self.loadReceipt(provider, type: .plainText, generation: expected)
                    } else { self.model.rejectSize() }
                case .failure: self.model.reject()
                }
            }
        }
    }
    private func loadReceipt(_ provider: NSItemProvider, type requested: UTType, generation expected: UUID) {
        let type = requested == .plainText ? provider.registeredTypeIdentifiers.compactMap { UTType($0) }
            .first { $0.conforms(to: .plainText) } ?? .plainText : requested
        let kind: SharedReceiptDescriptor.Kind = type == .pdf ? .pdf : type.conforms(to: .plainText) ? .text : .image
        let suppliedName = provider.suggestedName
        provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { [weak self] url, _ in
            let result = Result { () throws -> Data in
                guard let url else { throw SurfaceError.unavailable }
                return try readRegularFile(at: url, maximumBytes: SharedReceiptDescriptor.maximumBytes)
            }
            Task { @MainActor [weak self] in
                guard let self, self.generation == expected else { return }
                self.model.acceptReceipt(result, kind: kind, type: type, suggestedName: suppliedName)
            }
        }
    }

}

@MainActor private final class ShareComposerModel: ObservableObject {
    struct Completion: Equatable {
        let title: String
        let instructions: String
        let displayName: String?
        let expiresAt: Date
    }
    @Published private(set) var completion: Completion?
    private(set) var receiptName: String?
    @Published var receiptData: Data?
    private var receiptType: UTType?
    var receiptKind: SharedReceiptDescriptor.Kind = .text
    var fileForReceiptReview: Data? { original.isEmpty ? receiptData : nil }
    @Published var link: SharedCaptureEnvelope?
    @Published var alternativeText: String?
    private let operationID = UUID()
    @Published var original = ""
    @Published var edited = ""
    @Published var loading = true
    @Published var saving = false
    @Published var error: String?
    @Published var saveError: String?
    var onCancel: (() -> Void)?
    var onSaved: (() -> Void)?
    private let session = SelectedTextSession()
    func accept(_ link: SharedCaptureEnvelope) {
        self.link = link
        loading = false
    }
    func rejectLink() {
        loading = false
        error = SurfaceCopy.text("Choose one HTTPS recipe page, or share a plain-text shopping list.")
    }
    func chooseAlternativeText() {
        guard let alternativeText else { return }
        link = nil
        error = nil
        self.alternativeText = nil
        accept(alternativeText)
    }
    func acceptReceipt(_ result: Result<Data, Error>, kind: SharedReceiptDescriptor.Kind, type: UTType? = nil, suggestedName: String? = nil) {
        loading = false
        do {
            let bytes = try result.get()
            if let suggestedName {
                let name = (suggestedName as NSString).lastPathComponent
                    .components(separatedBy: .controlCharacters).joined()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty && name != "." && name != ".." && name != "/" {
                    receiptName = String(name.prefix(120))
                }
            }
            receiptData = bytes
            receiptKind = kind
            receiptType = type
            if let type, type.conforms(to: .plainText),
               let text = try? SelectedTextInbox.decodePlainText(bytes, type: type),
               (try? StagedListImport.validateSourceText(text, maximumLines: SelectedTextInbox.maximumLines)) != nil {
                alternativeText = text
            }
        } catch { self.error = SurfaceCopy.text("Choose one readable receipt file up to 10 MB.") }
    }

    func saveReceipt(_ data: Data, kind: SharedReceiptDescriptor.Kind) {
        guard !saving, completion == nil else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                let inbox: SharedCaptureInbox
                #if DEBUG && targetEnvironment(simulator)
                inbox = try ReceiptShareSystemFixture.registeredInbox(for: data, now: Date()) ?? IOSSurfaceContainers.sharedCaptures()
                #else
                inbox = try IOSSurfaceContainers.sharedCaptures()
                #endif
                let saved = try await inbox.stageReceipt(data, kind: kind, id: operationID, now: Date(), type: receiptType)
                guard saved.disposition == .pending else { throw SurfaceError.stale }
                complete(title: SurfaceCopy.text("Receipt ready to review"), instructions: SurfaceCopy.text("In Room in the Cart, open My Pantry → Add a receipt → Read a receipt file → Shared receipt files. Review the lines before adding food to your pantry."),
                         displayName: receiptName, receipt: saved)
            } catch {
                saveError = SurfaceCopy.text("Could not stage this receipt. Open the private pantry to remove an older shared file, then try again.")
            }
        }
    }
    func saveLink() {
        guard let link, !saving, completion == nil else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                let inbox = try IOSSurfaceContainers.sharedCaptures()
                let receipt = try await inbox.stage(link, id: operationID, now: Date())
                guard receipt.disposition == .pending else { throw SurfaceError.stale }
                complete(title: SurfaceCopy.text("Recipe link ready to review"), instructions: SurfaceCopy.text("In Room in the Cart, open Import and use recipes in Dinners. Choose Import a recipe link, then Choose a shared recipe link. Review the recipe before saving it."),
                         displayName: URL(string: link.value)?.host, receipt: receipt)
            } catch {
                saveError = SurfaceCopy.text("Could not save this link. In Import a recipe link, paste the address or remove an older shared link and try again.")
            }
        }
    }
    private func complete(title: String, instructions: String, displayName: String?, receipt: InboxReceipt) {
        completion = Completion(title: title, instructions: instructions, displayName: displayName, expiresAt: receipt.expiresAt)
        receiptData = nil; receiptName = nil; link = nil; alternativeText = nil
        original = ""; edited = ""
    }
    func accept(_ text: String) {
        original = text; edited = text; loading = false
    }
    private var sizeMessage: String {
        SurfaceCopy.text("Share up to 500 lines and 64 KiB of plain text, including edits. Choose a smaller selection or shorten the edit.")
    }
    func rejectSize() {
        loading = false
        error = sizeMessage
    }
    func reject() { loading = false; error = SurfaceCopy.text("Select a shorter plain-text list and try again.") }
    func cancel() {
        guard !saving, completion == nil else { return }
        saving = true
        Task { try? await session.cancel(); onCancel?() }
    }
    func save() {
        guard !saving, !loading, !original.isEmpty else { return }
        // Canonically equivalent spellings can fall on opposite sides of the UTF-8 limit.
        let reviewEdit = edited.utf8.elementsEqual(original.utf8) ? nil : edited
        guard SelectedTextInbox.fitsEnvelope(original: original, edited: reviewEdit) else { saveError = sizeMessage; return }
        do {
            try StagedListImport.validateSourceText(reviewEdit ?? original, maximumLines: SelectedTextInbox.maximumLines)
        } catch ImportTextLimit.originalLineBytes(let item) {
            let format = SurfaceCopy.text("Shorten item %lld to %lld UTF-8 bytes or less.")
            saveError = String(format: format, locale: Locale.current, Int64(item), Int64(StagedListImport.maximumOriginalLineBytes))
            return
        } catch {
            saveError = sizeMessage
            return
        }
        saving = true; error = nil
        Task {
            defer { saving = false }
            do {
                let inbox = try IOSSurfaceContainers.inbox()
                let result = try await session.save(original: original, edited: reviewEdit, now: Date(), inbox: inbox)
                guard result.disposition == .pending else { throw SurfaceError.stale }
                complete(title: SurfaceCopy.text("Grocery draft ready to review"), instructions: SurfaceCopy.text("In Room in the Cart, open Shop → Shared grocery drafts and choose the list to receive these groceries."),
                         displayName: nil, receipt: result)
            } catch SelectedTextInbox.ReviewLimit.tooManyItems {
                self.saveError = sizeMessage
            } catch SelectedTextInbox.ReviewLimit.receiptLimitReached {
                self.saveError = SurfaceCopy.text("This device has reached its limit for shared lists. Open your shopping list in Room in the Cart and paste the text there.")
            } catch SurfaceError.capacity {
                self.saveError = SurfaceCopy.text("The share inbox is full. Open Shared grocery drafts in Shop to review or discard a draft.")
            } catch { self.saveError = SurfaceCopy.text("Could not save for review. Try again or cancel; your shopping list is unchanged.") }
        }
    }
}
private struct ShareComposerView: View {
    @ObservedObject var model: ShareComposerModel
    @State private var showingOriginal = false
    @AccessibilityFocusState private var completionFocused: Bool
    @FocusState private var editing: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass

    private var pinsSave: Bool {
        !typeSize.isAccessibilitySize && heightClass != .compact && !editing && !model.loading && model.error == nil && model.completion == nil
    }

    private var title: String {
        if model.fileForReceiptReview != nil { return SurfaceCopy.text("Receipt file") }
        if model.link != nil { return SurfaceCopy.text("Recipe link") }
        return SurfaceCopy.text("Selected text")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let saved = model.completion {
                        Text(saved.title)
                            .font(.system(.title, design: .serif, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityFocused($completionFocused)
                            .accessibilityIdentifier("share.review.ready")
                        if let name = saved.displayName {
                            Text(verbatim: name).font(.headline).privacySensitive()
                        }
                        Text(saved.instructions)
                        LabeledContent(SurfaceCopy.text("Available to review until")) {
                            Text(saved.expiresAt, format: .dateTime.month().day().hour().minute())
                        }
                        saveButton("Done") { model.onSaved?() }
                    } else if model.loading {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Text(title)
                            .font(.system(.largeTitle, design: .serif, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                        Divider()
                        introduction
                        if !model.original.isEmpty { textReview }
                        if !pinsSave { primaryAction }
                        alternateActions
                    }
                }
                .padding(20)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if pinsSave {
                    primaryAction
                        .padding(.horizontal, 20)
                        .padding(.vertical, 8)
                        .frame(maxWidth: 560)
                        .frame(maxWidth: .infinity)
                        .background(Color("surface"))
                        .overlay(alignment: .top) {
                            Rectangle().fill(Color("divider")).frame(height: 1).accessibilityHidden(true)
                        }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .foregroundStyle(Color("ink"))
            .background(Color("surface"))
            .disabled(model.saving)
            .alert(model.fileForReceiptReview != nil ? SurfaceCopy.text("Receipt file") : model.link == nil ? SurfaceCopy.text("Could not save selected text") : SurfaceCopy.text("Could not save recipe link"), isPresented: Binding(
                get: { model.saveError != nil },
                set: { if !$0 { model.saveError = nil } }
            ), presenting: model.saveError) { _ in
                Button(SurfaceCopy.text("OK")) { model.saveError = nil }
            } message: { Text($0) }
            .navigationTitle(Text(verbatim: "Room in the Cart"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model.completion == nil {
                        Button(SurfaceCopy.text("Cancel")) { model.cancel() }.disabled(model.saving)
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    if editing {
                        Spacer()
                        Button(SurfaceCopy.text("Done")) { editing = false }
                    }
                }
            }
            .onChange(of: model.completion) { _, saved in
                if saved != nil { editing = false; completionFocused = true }
            }
            .interactiveDismissDisabled(model.saving || model.completion != nil)
        }
        .tint(Color("accent"))
    }

    @ViewBuilder private var introduction: some View {
        if let error = model.error {
            Label(error, systemImage: "exclamationmark.circle")
                .foregroundStyle(Color("error")).accessibilityAddTraits(.updatesFrequently)
        } else if model.fileForReceiptReview != nil {
            if let name = model.receiptName { Text(verbatim: name).font(.headline).privacySensitive() }
            Text(SurfaceCopy.text("Open Read a receipt file in My Pantry to review within seven days. Sharing keeps the file on this device until review, discard or expiry."))
        } else if let link = model.link {
            Text(verbatim: link.value)
                .font(.body.monospaced())
                .textSelection(.enabled)
                .privacySensitive()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color("canvas"), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text(SurfaceCopy.text("Open Import a recipe link in Room in the Cart to review this link within seven days."))
        } else {
            Text(SurfaceCopy.text("Open Shop, then Shared grocery drafts, within seven days. Choose a shopping list and review the text before adding groceries."))
        }
    }

    private var textReview: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(SurfaceCopy.text("Review text")).font(.subheadline.weight(.semibold))
                .foregroundStyle(Color("secondary"))
                .accessibilityHidden(true)
            TextEditor(text: $model.edited)
                .focused($editing)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 120)
                .background(Color("surface"), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color(editing ? "focus" : "control_edge"), lineWidth: editing ? 2 : 1)
                        .allowsHitTesting(false)
                }
                .accessibilityLabel(SurfaceCopy.text("Review text"))
            DisclosureGroup(isExpanded: $showingOriginal) {
                Text(verbatim: model.original)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text(SurfaceCopy.text("Original text")).frame(minHeight: 44)
            }
        }
        .privacySensitive()
    }

    @ViewBuilder private var primaryAction: some View {
        if let bytes = model.fileForReceiptReview {
            saveButton("Save receipt file for review") { model.saveReceipt(bytes, kind: model.receiptKind) }
        } else if model.link != nil {
            saveButton("Save recipe link for review") { model.saveLink() }
        } else if !model.original.isEmpty {
            saveButton("Save for review") { model.save() }
                .disabled(!model.edited.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) })
        }
    }

    @ViewBuilder private var alternateActions: some View {
        if !model.original.isEmpty && model.fileForReceiptReview == nil && model.link == nil {
            secondaryButton("Save original text as a receipt") {
                model.saveReceipt(model.receiptData ?? Data(model.original.utf8), kind: .text)
            }
        }
        if model.alternativeText != nil {
            secondaryButton("Use the selected text as a shopping list") { model.chooseAlternativeText() }
        }
    }

    private func secondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(SurfaceCopy.text(title))
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .foregroundStyle(Color("accent"))
    }

    private func saveButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(SurfaceCopy.text(title))
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(Color("on_accent"))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.roundedRectangle(radius: 12))
    }
}
