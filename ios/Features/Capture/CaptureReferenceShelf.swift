import SwiftUI

/// Host supplies a live private target and authorization. Merely decoding a reference cannot open this shelf.
@MainActor struct CaptureReferenceShelf: View {
    @EnvironmentObject private var household: HouseholdModel
    let target: CaptureTarget
    let initialLabel: String
    var photoOwner: PackageRowPhoto.Owner? = nil
    let authorize: @MainActor @Sendable () -> Bool
    var makePantry: (@MainActor () -> PantryModel?)? = nil
    var packageLedger: LedgerModel? = nil
    private struct ReceiptReview: Identifiable {
        let source: SourceMediaRecord
        let pantry: PantryModel
        var id: UUID { source.id }
    }
    @FocusState private var focusedPackageCue: UUID?
    @State private var receiptReview: ReceiptReview?
    @State private var entries: [SourceMediaRecord] = []
    @State private var mode: Mode?
    @State private var pending: SourceMediaRecord?
    @State private var removing: SourceMediaRecord?
    @State private var saving = false
    @State private var failed = false
    @State private var generation = UUID()
    private struct Mode: Identifiable { let kind: ScanKind; var id: String { kind.rawValue } }

    var body: some View {
        WorkingForm {
            if authorize() {
                HistoryPanel(initialLabel, detail: captureText("References are private source evidence. They do not change quantities, prices, payments or arrivals."),
                    pose: entries.isEmpty ? .search : .book, tint: DinnerTint.lavender)
            }
            Section {
                Text(captureText("Saved references stay on this device until removed or their saved pickup or grocery workspace is deleted. You can choose references separately for an encrypted recovery file in History."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                if target.kind == .receiptEvidence {
                    ReceiptPhotoShortcuts(target: target, authorize: { authorize() && !saving && pending == nil }, reviewsPrivateReceipt: true, reviewed: save)
                }
                Button {
                    mode = Mode(kind: target.kind == .receiptEvidence ? .receipt : .packageReference)
                } label: {
                    HistoryRouteLabel(captureText("Add a source photo or typed reference"), symbol: "photo.badge.plus", tint: DinnerTint.sage)
                }.disabled(!authorize() || saving || pending != nil)
                if target.kind == .packageReference {
                    Button { mode = Mode(kind: .barcode) } label: {
                        HistoryRouteLabel(captureText("Scan a code and match it manually"), symbol: "barcode.viewfinder", tint: DinnerTint.honey)
                    }.disabled(!authorize() || saving || pending != nil)
                }
            }
            if target.kind == .packageReference, let photoOwner, let packageLedger, authorize() {
                NavigationLink {
                    EarlierPackageCueView(ledger: packageLedger, target: target, owner: photoOwner, authorize: authorize)
                } label: {
                    WorkingRouteLabel(packagePhotoText("Use a package cue from another trip"), systemImage: "clock.arrow.circlepath")
                }.accessibilityIdentifier("privatePackagePhoto.previous")
            }
            if saving {
                ProgressView(captureText("Saving reference…"))
            } else if let pending {
                Section {
                    Text(captureText("This reference still needs a save check. Retry, or remove this draft and any saved copy."))
                        .foregroundStyle(Theme.warning)
                    Button(captureText("Retry saving reference")) { save(pending) }.disabled(!authorize() || saving)
                    Button(captureText("Discard reference draft"), role: .destructive) {
                        Task { @MainActor in
                            do { try await CaptureMediaStore.shared.remove(pending.reference, target: target, authorize: authorize); self.pending = nil; failed = false; await reload() }
                            catch { failed = true }
                        }
                    }.disabled(saving || !authorize())
                }
            }
            ForEach(entries) { entry in
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.reviewedLabel).marketJournalTitle(.title2)
                        Text(entry.capturedAt, style: .date).font(.subheadline)
                        Text(captureText("Source revision") + ": " + String(entry.target.revision)).font(.footnote).foregroundStyle(Theme.secondary)
                    }
                    if let data = entry.imageJPEG, let image = UIImage(data: data) {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 260)
                            .accessibilityLabel(captureText("Saved reduced-size source reference"))
                    }
                    if target.kind == .packageReference, entry.imageJPEG != nil, let photoOwner {
                        PackagePhotoChoice(entry: entry, owner: photoOwner, focus: $focusedPackageCue, authorize: authorize)
                    }
                    SourceReferenceWording(source: entry)
                    if target.kind == .receiptEvidence, !entry.receiptLines.isEmpty, let makePantry {
                        Button {
                            guard authorize(), let pantry = makePantry() else { failed = true; return }
                            receiptReview = ReceiptReview(source: entry, pantry: pantry)
                        } label: {
                            WorkingRouteLabel(pantryText("Review received food in My Pantry"), systemImage: "basket")
                        }.disabled(!authorize() || saving)
                    }
                    if let barcode = entry.barcode {
                        Text(captureText("Manually matched code") + ": " + barcode.value).textSelection(.enabled)
                    }
                    ForEach(entry.receiptLines) { row in
                        VStack(alignment: .leading, spacing: 8) {
                            ReceiptPaperLine(wording: row.originalText)
                            LabeledContent(captureText("Reviewed line wording"), value: row.reviewedText)
                            if !row.quantityNote.isEmpty { Text(verbatim: row.quantityNote) }
                            if !row.priceNote.isEmpty { Text(verbatim: row.priceNote) }
                        }
                    }
                    Button(captureText("Remove this source reference"), role: .destructive) { removing = entry }
                        .disabled(!authorize() || saving)
                }
            }
            if failed {
                Section {
                    Text(captureText("The reference could not be saved or opened. Typed planning still works. Remove an older reference if this workspace already has twelve."))
                        .foregroundStyle(Theme.error)
                }
            }
        }
        .navigationTitle(captureText("Source references"))
        .privacySensitive()
        .keyboardDoneAction(visible: focusedPackageCue != nil, title: ledgerText("Done"),
                            identifier: "privatePackagePhoto.keyboardDone") { focusedPackageCue = nil }
        .sheet(item: $receiptReview) { review in
            if authorize() {
                NavigationStack {
                    PantryReceiptEntry(model: review.pantry, initialSource: review.source, verifySource: {
                        let current = try await CaptureMediaStore.shared.read(review.source.reference, target: target, authorize: authorize)
                        guard current == review.source else { throw ScanFailure.stale }
                    })
                    .environment(\.livePantryHousehold, household)
                }
            }
        }
        .sheet(item: $mode) { mode in
            NavigationStack {
                ScanReviewView(kind: mode.kind, target: target, initialLabel: initialLabel, authorize: authorize) { reviewed in
                    guard case .evidence(let record) = reviewed else { return }
                    save(record)
                }
            }
        }
        .confirmationDialog(captureText("Remove the saved image and source wording from this device?"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button(captureText("Remove source reference"), role: .destructive) {
                guard let record = removing else { return }; removing = nil
                Task { @MainActor in
                    do { try await CaptureMediaStore.shared.remove(record.reference, target: target, authorize: authorize); await reload() }
                    catch { failed = true }
                }
            }
        }
        .task(id: target) { generation = UUID(); entries = []; pending = nil; await reload() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                if !authorize() { generation = UUID(); mode = nil; entries = []; pending = nil; return }
            }
        }
        .onDisappear { generation = UUID(); entries = []; if !saving { pending = nil } }
    }
    private func save(_ record: SourceMediaRecord) {
        guard !saving, authorize(), record.target == target else { failed = true; return }
        pending = record; saving = true; let attempt = generation
        Task { @MainActor in
            defer { saving = false }
            do {
                _ = try await CaptureMediaStore.shared.save(record, authorize: authorize)
                guard attempt == generation, authorize() else { return }
                pending = nil; failed = false; await reload()
            } catch { if attempt == generation, authorize() { failed = true } }
        }
    }
    private func reload() async {
        let attempt = generation
        do {
            let values = try await CaptureMediaStore.shared.list(target: target, authorize: authorize)
            guard attempt == generation, authorize() else { return }; entries = values; failed = false
        } catch { if attempt == generation, authorize() { entries = []; failed = true } }
    }
}

struct SourceReferenceWording: View {
    let source: SourceMediaRecord
    var originalIdentifier: String? = nil

    var body: some View {
        if let reviewed = source.reviewedText {
            Text(captureText("Reviewed wording")).font(.headline)
            Text(reviewed.isEmpty ? recordsText("Not entered") : reviewed).textSelection(.enabled)
            Text(ledgerText("Original wording")).font(.headline)
        }
        if let readings = source.reviewedImageLines {
            ForEach(readings.keys.sorted(), id: \.self) { index in
                if let reading = readings[index] { ReviewedImageWordingLabel(reading: reading) }
            }
        }
        let original = Text(source.originalText).textSelection(.enabled)
        if let originalIdentifier {
            original.accessibilityIdentifier(originalIdentifier)
        } else {
            original
        }
    }
}
