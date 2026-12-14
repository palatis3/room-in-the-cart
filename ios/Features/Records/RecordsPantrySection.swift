import SwiftUI
import RecordArchive

/// Embedded in the existing Records Form. Composition owns workspace admission
/// and the separate recovered-pantry sheet; this surface never activates a store.
struct RecordsPantrySection: View {
    @ObservedObject var model: RecordsPantryToolsModel
    let introFocus: AccessibilityFocusState<RecordsToolsView.Tool?>.Binding
    let reader: ScrollViewProxy
    @State private var privateAcknowledged = false
    @State private var keySaved = false
    @Environment(\.scenePhase) private var scene
    @State private var showKey = false
    @State private var deleteConfirmed = false
    private enum Target: Hashable { case result, importReview, deletionReview }
    @AccessibilityFocusState private var focus: Target?
    @State private var requestedAction = false

    var body: some View {
        Group {
            Section {
                Text(recordsText("Save an encrypted backup of your pantry or import one as a separate copy on this iPhone."))
                    .font(.subheadline.weight(.medium))
                    .id(RecordsToolsView.Tool.pantry).accessibilityFocused(introFocus, equals: .pantry)
                    .accessibilityIdentifier("records.pantry.introduction")
                Text(recordsText("For a new backup, generate a key or use one you saved. To restore a backup, enter its original key."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                Button(recordsText("Generate recovery key")) { model.generateKey() }
                    .disabled(!model.canStart).frame(minHeight: 44)
                    .accessibilityIdentifier("records.pantry.generateKey")
                RecordsKeyInput(title: recordsText("Pantry recovery key"), identifier: "records.pantry.key",
                                revealed: showKey && scene == .active, key: $model.recoveryKey)
                Toggle(recordsText("Show recovery key"), isOn: $showKey).frame(minHeight: 44)
                Toggle(recordsText("I understand this pantry package contains private food and meal records."), isOn: $privateAcknowledged)
                    .frame(minHeight: 44).accessibilityIdentifier("records.pantry.privateAcknowledgement")
                Button(recordsText("Choose pantry package from Files")) {
                    requestedAction = true
                    model.beginImport()
                }
                .disabled(!model.canStart || !model.hasValidKey || !privateAcknowledged).frame(minHeight: 44)
                .accessibilityIdentifier("records.pantry.chooseFile")
            } header: {
                HistoryHeading(recordsText("Pantry recovery"), symbol: "shippingbox")
            }
            Section {
                Text(recordsText("Keep the key somewhere safe. You’ll need the same key to open this backup."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                Toggle(recordsText("I saved this recovery key somewhere safe."), isOn: $keySaved)
                    .frame(minHeight: 44).accessibilityIdentifier("records.pantry.savedKey")
                Button(recordsText("Save current pantry to Files")) {
                    requestedAction = true
                    Task { await model.prepareExport() }
                }
                .disabled(!canExport).frame(minHeight: 44)
                .accessibilityIdentifier("records.pantry.export")
            } header: {
                HistoryHeading(recordsText("Save a pantry backup"), symbol: "lock.doc")
            }
            if model.busy || model.cleaning { ProgressView(recordsText("Working…")) }
            if let message {
                Text(message)
                    .font(.body.weight(.medium))
                    .foregroundStyle(model.error == nil ? Theme.ink : Theme.error)
                    .id(Target.result).accessibilityFocused($focus, equals: .result)
                    .accessibilityIdentifier("records.pantry.status")
            }
            if let review = model.importReview {
                Section {
                    Text(disposition(review.registry.disposition))
                        .font(.headline)
                        .foregroundStyle(review.registry.canApply ? Theme.ink : Theme.error)
                        .id(Target.importReview).accessibilityFocused($focus, equals: .importReview)
                        .accessibilityIdentifier("records.pantry.importReview")
                    LabeledContent(recordsText("Food batches"), value: review.handle.lotCount.formatted())
                    LabeledContent(recordsText("Meal reservations"), value: review.handle.reservationCount.formatted())
                    LabeledContent(recordsText("Saved revision"), value: review.handle.descriptor.inventoryRevision.formatted())
                    Text(recordsText("Pending changes in this backup are kept as history in the recovered copy."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    Button(recordsText("Apply pantry import")) { Task { await model.applyImport() } }
                        .disabled(model.busy || !review.registry.canApply).frame(minHeight: 44)
                    cancelReview
                } header: {
                    HistoryHeading(recordsText("Review pantry import"), symbol: "doc.text.magnifyingglass")
                }
            }
            Section {
                Button(recordsText("Refresh recovered pantries")) {
                    requestedAction = true
                    Task { await model.reload() }
                }
                .disabled(!model.canRefresh).frame(minHeight: 44)
                if model.copies.isEmpty { Text(recordsText("No recovered pantry copies.")) }
                ForEach(model.copies) { copy in
                    VStack(alignment: .leading, spacing: 8) {
                        copyIdentity(copy)
                        Button(recordsText("Open recovered pantry")) {
                            requestedAction = true
                            Task { await model.open(copy) }
                        }
                        .disabled(!model.canStart).frame(minHeight: 44)
                        .accessibilityValue(String(copy.id.uuidString.suffix(8)))
                        if case .ready = copy.materialization {
                            Button(recordsText("Save this edited copy to Files")) {
                                requestedAction = true
                                Task { await model.prepareExport(copy: copy) }
                            }
                            .disabled(!canExport).frame(minHeight: 44)
                            .accessibilityValue(String(copy.id.uuidString.suffix(8)))
                        } else {
                            Text(recordsText("Open this recovered pantry before exporting its current contents."))
                                .font(.footnote).foregroundStyle(Theme.secondary)
                        }
                        Button(recordsText("Review deletion of this copy"), role: .destructive) {
                            requestedAction = true
                            Task { await model.reviewDeletion(copy) }
                        }
                        .disabled(!model.canStart).frame(minHeight: 44)
                        .accessibilityValue(String(copy.id.uuidString.suffix(8)))
                    }
                    .buttonStyle(.borderless)
                    .multilineTextAlignment(.leading)
                }
            } header: {
                HistoryHeading(recordsText("Recovered pantries on this iPhone"), symbol: "tray.full")
            }
            if let review = model.deletionReview {
                Section {
                    Text(recordsText("This permanently deletes the selected recovered copy from this iPhone. You’ll keep your current pantry and any files already exported."))
                        .id(Target.deletionReview).accessibilityFocused($focus, equals: .deletionReview)
                        .accessibilityIdentifier("records.pantry.deletionReview")
                    ForEach(review.copies) { copy in
                        copyIdentity(copy)
                    }
                    Toggle(recordsText("I reviewed this recovered copy for deletion."), isOn: $deleteConfirmed)
                        .frame(minHeight: 44)
                    Button(recordsText("Delete this recovered copy"), role: .destructive) { Task { await model.applyDeletion() } }
                        .disabled(model.busy || !deleteConfirmed).frame(minHeight: 44)
                    cancelReview
                } header: {
                    HistoryHeading(recordsText("Delete recovered pantry copy"), symbol: "trash")
                }
            }
        }
        .privacySensitive()
        .task { await model.reload() }
        .onDisappear { showKey = false }
        .onChange(of: scene) { _, phase in if phase != .active { showKey = false } }
        .onChange(of: model.recoveryKey) { _, _ in keySaved = false }
        .onChange(of: model.deletionReview?.copies.map(\.id)) { _, _ in deleteConfirmed = false }
        .onChange(of: target) { _, value in
            guard let value, requestedAction else { return }
            focus = nil
            Task { @MainActor in
                await Task.yield()
                guard value == target else { return }
                reader.scrollTo(value, anchor: .top)
                await Task.yield()
                if value == target { focus = value }
            }
        }
        .sheet(item: Binding(get: { model.picker }, set: { _ in })) { presentation in
            if model.picker?.id == presentation.id {
                RecordsPantryFilePicker(operationID: presentation.id, mode: presentation.mode,
                    didPresent: { model.pickerDidPresent(operationID: $0) },
                    didDismiss: { await model.pickerDidDismiss(operationID: $0) },
                    willComplete: { model.pickerWillComplete(operationID: $0) },
                    completion: { await model.completePicker(operationID: $0, outcome: $1) })
            }
        }
    }
    private var target: Target? {
        if message != nil { return .result }
        if model.importReview != nil { return .importReview }
        if model.deletionReview != nil { return .deletionReview }
        return nil
    }
    private var cancelReview: some View {
        Button(recordsText("Cancel pantry review"), role: .cancel) { model.cancelAction() }
            .disabled(model.busy).frame(minHeight: 44)
    }
    private func copyIdentity(_ copy: RecoveredPantryCopy) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(recordsText("Recovered pantry") + " · " + copy.id.uuidString.suffix(8)).font(.headline)
            Text(Date(timeIntervalSince1970: Double(copy.recoveredAtMilliseconds) / 1000),
                 format: .dateTime.year().month().day().hour().minute())
        }
        .accessibilityElement(children: .combine)
    }

    private var canExport: Bool { model.canStart && model.hasValidKey && privateAcknowledged && keySaved }
    private var message: String? {
        if let error = model.error {
            switch error {
            case .invalidKey: return recordsText("Enter a valid pantry recovery key before using Files.")
            case .unavailable, .stale: return recordsText("Pantry access or records changed. Unlock and refresh before reviewing again.")
            case .failed: return recordsText("Couldn’t finish this action. Refresh the recovered pantries and try again.")
            }
        }
        switch model.status {
        case .imported: return recordsText("Pantry import saved as a separate local copy.")
        case .opened: return recordsText("Recovered pantry opened.")
        case .exported: return recordsText("Encrypted pantry package saved to Files.")
        case .deleted: return recordsText("Recovered pantry copy deleted from this iPhone.")
        case .cancelled: return recordsText("File selection cancelled.")
        case nil: return nil
        }
    }
    private func disposition(_ value: RecoveryDisposition) -> String {
        switch value {
        case .absent: return recordsText("This package can become a separate recovered pantry.")
        case .identical: return recordsText("This exact pantry package is already recovered here.")
        case .sibling: return recordsText("Another version is recovered here. This package will remain a separate copy.")
        case .quarantined: return recordsText("This package conflicts with a recovered identity and cannot be applied.")
        case .erased: return recordsText("This pantry package was removed locally and cannot be recovered again.")
        }
    }
}
