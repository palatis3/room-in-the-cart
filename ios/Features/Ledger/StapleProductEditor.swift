import PhotosUI
import SwiftUI

struct StapleProductEditor: View {
    private struct Opening {
        let name: String
        let session: StapleProductSession
        let original: StapleProduct?
    }

    @State private var opening: Opening
    @State private var preferred: StapleProduct.Choice
    @State private var backup: StapleProduct.Choice
    @State private var hasBackup: Bool
    @State private var ask: Bool
    @State private var processing = false
    @State private var confirmRemoval = false
    @State private var error: String?
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss

    init(name: String, session: StapleProductSession, original: StapleProduct?) {
        _opening = State(initialValue: Opening(name: name, session: session, original: original))
        _preferred = State(initialValue: original?.preferred ?? .init())
        _backup = State(initialValue: original?.backup ?? .init())
        _hasBackup = State(initialValue: original?.backup != nil)
        _ask = State(initialValue: original?.ask ?? false)
    }

    private var current: Bool {
        scene != .background && StapleProductSession.current(ledger, access, household, child: child) == opening.session
    }

    private func authorized() -> Bool {
        current && scene == .active && UIApplication.shared.applicationState == .active
    }

    private var draft: StapleProduct {
        func identified(_ choice: StapleProduct.Choice) -> StapleProduct.Choice {
            var value = choice.trimmed
            if value.detail.isEmpty, value.photo != nil || !value.barcode.isEmpty {
                value.detail = opening.name
            }
            return value
        }
        return StapleProduct(scope: opening.session.scope, name: opening.name, preferred: identified(preferred),
                             backup: hasBackup ? identified(backup) : nil, ask: ask)
    }

    var body: some View {
        WorkingForm {
            if current {
                ShopHeading(opening.name,
                    detail: stapleProductText("Show these choices on this iPhone whenever this grocery name appears on a list."),
                    pose: .basket)
                StapleProductFields(choice: $preferred, processing: $processing, isBackup: false, authorized: authorized)
                if hasBackup {
                    StapleProductFields(choice: $backup, processing: $processing, isBackup: true, authorized: authorized)
                    Button(stapleProductText("Remove backup"), role: .destructive) { hasBackup = false }
                } else {
                    Button { hasBackup = true } label: {
                        ShopActionLabel(stapleProductText("Add an acceptable backup"), systemImage: "plus.circle")
                    }.accessibilityIdentifier("stapleProduct.addBackup")
                }
                Section {
                    Toggle(stapleProductText("Ask before replacing"), isOn: $ask)
                        .accessibilityIdentifier("stapleProduct.ask")
                    if ask {
                        Text(stapleProductText("Ask before buying any replacement, including the backup."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                } footer: {
                    Text(stapleProductText("Photos stay on this device. You can include the names and barcodes when you prepare helper instructions."))
                }
                actions
            } else {
                Text(captureText("Unlock your private workspace to review this source."))
            }
        }
        .disabled(processing)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(stapleProductText("Product and backup"))
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .confirmationDialog(stapleProductText("Remove these choices from all lists?"),
                            isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button(stapleProductText("Unpin product"), role: .destructive) { save(nil) }
        }
    }

    @ViewBuilder private var actions: some View {
        let pin = draft
        let valid = (try? pin.validate()) != nil
        Section {
            if valid {
                StapleProductLabel(pin: pin)
            } else if pin.backup?.sameProduct(as: pin.preferred) == true {
                Text(stapleProductText("Choose a different backup.")).foregroundStyle(Theme.warning)
            } else if pin.preferred.photo == nil, pin.preferred.barcode.isEmpty,
                      pin.preferred.detail.isEmpty || StapleProduct.key(pin.preferred.detail) == StapleProduct.key(pin.name) {
                Text(stapleProductText("Add a photo, barcode or distinguishing detail.")).foregroundStyle(Theme.secondary)
            }
            if let error { Text(error).foregroundStyle(Theme.error) }
            Button(stapleProductText("Save choices")) { save(pin) }
                .buttonStyle(PrimaryAction(journal: true))
                .disabled(!valid)
                .accessibilityIdentifier("stapleProduct.save")
            if opening.original != nil {
                Button(stapleProductText("Unpin product"), role: .destructive) { confirmRemoval = true }
            }
        }
    }

    private func save(_ product: StapleProduct?) {
        guard !processing, authorized() else { return }
        processing = true
        Task {
            defer { processing = false }
            do {
                try await CaptureMediaStore.shared.changeStapleProduct(product, replacing: opening.original) { authorized() }
                if authorized() { dismiss() }
            } catch ScanFailure.tooLarge {
                self.error = stapleProductText("No room for another product. Remove an older pin or photo and try again.")
            } catch {
                self.error = stapleProductText("Couldn’t save these choices. Reopen the item and try again.")
            }
        }
    }
}

private struct StapleProductFields: View {
    @Binding var choice: StapleProduct.Choice
    @Binding var processing: Bool
    let isBackup: Bool
    let authorized: @MainActor () -> Bool
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.pantryDigestPermissionPrompt) private var prompt
    @StateObject private var scanner = LivePackageSession()
    @State private var camera = false
    @State private var selection: PhotosPickerItem?
    @State private var issue: String?
    @FocusState private var editingBarcode: Bool

    private var title: String { stapleProductText(isBackup ? "Backup" : "First choice") }
    private var prefix: String { isBackup ? "stapleProduct.backup" : "stapleProduct.preferred" }

    var body: some View {
        Section {
            WorkingField(stapleProductText("Brand, size or label detail")) {
                TextField("", text: $choice.detail).textFieldStyle(WorkingInputStyle())
                    .accessibilityIdentifier(prefix + ".detail")
            }
            if !choice.trimmed.detail.isEmpty && !choice.trimmed.validDetail {
                Text(stapleProductText("Enter a detail up to 100 characters."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
            photoActions
            WorkingField(ledgerText("Barcode")) {
                TextField("", text: $choice.barcode).textFieldStyle(WorkingInputStyle())
                    .keyboardType(.numberPad).focused($editingBarcode)
                    .accessibilityIdentifier(prefix + ".barcode")
            }
            if !choice.trimmed.validBarcode {
                Text(stapleProductText("Check the barcode digits, including the last digit."))
                    .font(.footnote).foregroundStyle(Theme.warning)
            }
            LivePackageButton(session: scanner, workspaceID: pickup.sourceWorkspaceID, authorized: authorized,
                              typeBarcode: { editingBarcode = true })
            if let issue { Text(issue).foregroundStyle(Theme.warning) }
        } header: {
            Text(title).marketJournalTitle(.title3)
        }
        .modifier(LivePackagePresentation(session: scanner, authorized: authorized,
            typeBarcode: { editingBarcode = true }, destination: .lookup { code in
                guard let digits = code.packageGTIN else {
                    issue = stapleProductText("Couldn’t read a product barcode. Try typing the digits.")
                    return
                }
                choice.barcode = digits
                issue = nil
            }))
        .fullScreenCover(isPresented: $camera) {
            CameraCaptureView(authorize: authorized) { result in
                camera = false
                guard let result, authorized() else { return }
                preparePhoto { try result.get() }
            }.ignoresSafeArea()
        }
    }

    @ViewBuilder private var photoActions: some View {
        if let data = choice.photo, let image = UIImage(data: data) {
            Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 144)
                .accessibilityLabel(title)
            Button(stapleProductText("Remove photo"), role: .destructive) { choice.photo = nil }
        }
        PhotosPicker(selection: $selection, matching: .images, preferredItemEncoding: .current) {
            ShopActionLabel(shelfPhotoText("Choose a photo"), systemImage: "photo")
        }
        .accessibilityIdentifier(prefix + ".choose")
        .onChange(of: selection) { _, item in
            guard let item else { return }
            selection = nil
            preparePhoto {
                guard let file = try await item.loadTransferable(type: SelectedPhotoTransfer.self) else {
                    throw ScanFailure.invalidImage
                }
                return try file.data
            }
        }
        if CameraCapturePermission.canOfferCapture {
            Button { requestCamera() } label: {
                ShopActionLabel(shelfPhotoText("Take a photo"), systemImage: "camera")
            }.accessibilityIdentifier(prefix + ".camera")
        }
    }

    private func requestCamera() {
        guard authorized(), !processing else { return }
        processing = true
        Task {
            defer { processing = false }
            do {
                try await CameraCapturePermission.request(presenting: prompt?.presenter(for: pickup.sourceWorkspaceID))
                if authorized() { camera = true }
            } catch { issue = shelfPhotoText("Camera unavailable. Choose a photo instead.") }
        }
    }

    private func preparePhoto(_ load: @escaping @MainActor () async throws -> Data) {
        guard authorized(), !processing else { return }
        processing = true
        issue = nil
        Task {
            defer { processing = false }
            do {
                let data = try await load()
                guard authorized() else { return }
                let thumbnail = try await Task.detached(priority: .userInitiated) {
                    try PackageRowPhoto.makeThumbnail(ScanImageNormalizer.normalize(data))
                }.value
                if authorized() { choice.photo = thumbnail }
            } catch { issue = shelfPhotoText("Couldn’t read this photo. Try another image.") }
        }
    }
}
