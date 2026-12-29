import CoreDomain
import LocalStore
import SwiftUI

/// The cook receipt is historical. Resolve the current batch before preparing a label.
struct CookLeftoverLabelButton: View {
    @ObservedObject var pickup: PickupModel
    let origin: UUID
    let lotID: UUID
    let authorized: @MainActor () -> Bool
    @State private var reading = false
    @State private var failed = false
    @State private var opened: Preview?

    private struct Preview: Identifiable {
        let model: PantryModel
        let label: LeftoverLabel
        var id: UUID { label.id }
    }

    var body: some View {
        Button {
            Task { await open() }
        } label: {
            JournalActionLabel(leftoverLabelText("Create container label"), systemImage: "tag")
        }
        .buttonStyle(.plain).disabled(reading || !authorized())
        .accessibilityIdentifier("cook.containerLabel." + lotID.uuidString)
        .sheet(item: $opened) { preview in
            if authorized() {
                LeftoverLabelSheet(model: preview.model, label: preview.label, allowsClaim: false)
            }
        }
        if reading { ProgressView() }
        if failed {
            Text(leftoverLabelText("Check the remaining portions and reservations in My Pantry before making a label."))
                .font(.subheadline).foregroundStyle(Theme.warning)
        }
    }

    private func open() async {
        guard !reading, authorized() else { return }
        reading = true
        failed = false
        defer { reading = false }
        guard pickup.sourceWorkspaceID == origin, let model = pickup.makePantryModel() else { failed = true; return }
        await model.loadDigestReview(waitForShelfRead: true, authorized: authorized)
        guard let labels = try? await model.leftoverLabels(), let label = labels.first(where: { $0.id == lotID }),
              model.permitsLeftoverLabels(in: origin), authorized(), !Task.isCancelled else { failed = true; return }
        opened = Preview(model: model, label: label)
    }
}

struct LeftoverLabelsLink: View {
    @ObservedObject var model: PantryModel
    let origin: UUID

    var body: some View {
        NavigationLink {
            LeftoverLabelsView(model: model, origin: origin)
        } label: {
            PantryRouteLabel(leftoverLabelText("Leftover labels"),
                detail: leftoverLabelText("Make a label or scan one to claim a serving."), systemImage: "qrcode")
        }
        .disabled(!model.canEdit)
        .accessibilityIdentifier("pantry.leftoverLabels")
    }
}

private struct LeftoverLabelsView: View {
    @ObservedObject var model: PantryModel
    let origin: UUID
    @Environment(\.scenePhase) private var scene
    @StateObject private var scanner = LivePackageSession()
    @FocusState private var typing: Bool
    @State private var code = ""
    @State private var noMatch = false
    @State private var failed = false
    @State private var loaded: (basis: InventoryState, labels: [LeftoverLabel])?
    @State private var selected: LeftoverLabel?

    private var basis: InventoryState? {
        guard scene == .active, model.canEdit, model.permitsLeftoverLabels(in: origin) else { return nil }
        return model.snapshot?.state
    }

    private var current: [LeftoverLabel]? {
        guard let loaded, loaded.basis == basis else { return nil }
        return loaded.labels
    }

    var body: some View {
        JournalList(sectionSpacing: 14) {
            if let current {
                Section {
                    PantryJournalHeading(title: leftoverLabelText("Leftover labels"),
                        privacy: leftoverLabelText("This pantry only"))
                        .listRowInsets(EdgeInsets())
                    LivePackageButton(session: scanner, workspaceID: origin, authorized: { basis != nil },
                                      typeBarcode: { typing = true })
                    TextField(leftoverLabelText("Private code"), text: $code)
                        .font(.body.monospaced())
                        .textFieldStyle(WorkingInputStyle())
                        .focused($typing).keyboardType(.asciiCapable).textInputAutocapitalization(.characters)
                        .autocorrectionDisabled().submitLabel(.go)
                        .onSubmit { open(code) }
                        .onChange(of: code) { _, _ in noMatch = false }
                        .accessibilityIdentifier("leftovers.code")
                    Button { open(code) } label: {
                        JournalActionLabel(leftoverLabelText("Open label"), systemImage: "qrcode.viewfinder")
                    }
                    .buttonStyle(.plain).disabled(code.isEmpty)
                    .accessibilityIdentifier("leftovers.open")
                    if noMatch {
                        Text(leftoverLabelText("No counted leftovers match that code here. Check the code and the batch in My Pantry."))
                            .foregroundStyle(Theme.warning)
                            .accessibilityIdentifier("leftovers.noMatch")
                    }
                }
                Section {
                    if current.isEmpty {
                        Text(leftoverLabelText("Count the portions left after cooking to make your first label."))
                    }
                    ForEach(current) { label in
                        Button { selected = label } label: {
                            let amounts = leftoverMealText("Available") + " " + pantryBatchAmount(label.available) +
                                " · " + leftoverLabelText("Reserved") + " " + pantryBatchAmount(label.reserved)
                            let cooked = cookCompletionText("Cooked at") + " " +
                                label.cookedAt.formatted(date: .abbreviated, time: .shortened)
                            PantryRouteLabel(label.name, detail: [amounts, cooked, pantryLocationName(label.location) + " · " +
                                label.code.text].joined(separator: "\n"), systemImage: label.location.batchSymbol)
                        }
                        .accessibilityIdentifier("leftovers.batch." + label.id.uuidString)
                    }
                } header: {
                    Text(cookCompletionText("Confirmed leftovers")).marketJournalTitle(.title3)
                } footer: {
                    Text(leftoverLabelText("Only batches with a confirmed count and known reservations appear here."))
                }
            } else if model.pending != nil && !model.busy {
                Text(leftoverLabelText("Return to Pantry tools to review the pending save."))
            } else if failed || (!model.busy && basis == nil) {
                Text(pantryNotice(.stale))
                Button(pantryText("Refresh pantry")) { Task { await refresh() } }.disabled(!model.canEdit)
            } else {
                ProgressView(pantryText("Working…"))
            }
        }
        .navigationTitle(pantryText("My Pantry"))
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .modifier(LivePackagePresentation(session: scanner, authorized: { basis != nil },
            typeBarcode: { typing = true }, destination: .lookup { open($0.value) }))
        .task(id: basis) {
            // Dismissing the full-screen scanner can remount the list just as
            // its result arrives. Keep the verified rows for this exact revision.
            guard let basis else { loaded = nil; return }
            guard loaded?.basis != basis else { return }
            loaded = nil
            failed = false
            do {
                let labels = try await model.leftoverLabels()
                guard !Task.isCancelled, self.basis == basis else { return }
                loaded = (basis, labels)
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .refreshable { await refresh() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await refresh() }
                } label: {
                    Label(pantryText("Refresh pantry"), systemImage: "arrow.clockwise")
                }.disabled(basis == nil)
            }
        }
        .sheet(item: $selected) { label in
            LeftoverLabelSheet(model: model, label: label, allowsClaim: true)
        }
        .onChange(of: scene) { _, phase in
            if phase == .background { clearPrivateReview() }
        }
        .onChange(of: model.generation) { _, _ in clearPrivateReview() }
    }

    private func clearPrivateReview() {
        code = ""
        selected = nil
        noMatch = false
        loaded = nil
    }

    private func refresh() async {
        guard basis != nil, selected == nil else { return }
        noMatch = false
        await model.load()
    }

    private func open(_ input: String) {
        typing = false
        guard let current, let label = LeftoverLabel.resolve(input, in: current) else { noMatch = true; return }
        code = ""
        noMatch = false
        selected = label
    }
}

private struct LeftoverLabelSheet: View {
    @ObservedObject var model: PantryModel
    let label: LeftoverLabel
    let allowsClaim: Bool
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = false
    @State private var saving = false
    @State private var saved = false
    @State private var failed = false

    private var current: Bool {
        scene == .active && model.permitsLeftoverLabels(in: label.basis.workspaceID)
    }

    var body: some View {
        NavigationStack {
            JournalList(sectionSpacing: 14) {
                if saving {
                    ProgressView(ledgerText("Saving…"))
                } else if !current {
                    Text(pantryText("Unlock the authorized private workspace to view pantry food."))
                } else if saved {
                    Section {
                        Label(leftoverLabelText("One serving claimed"), systemImage: "checkmark.circle.fill")
                            .font(.headline).foregroundStyle(Theme.onSelection)
                            .accessibilityIdentifier("leftovers.saved")
                        Text(verbatim: label.name).marketJournalTitle(.title2)
                        if let remaining = model.snapshot?.lots.first(where: { $0.id == label.id })?.count.quantity {
                            LabeledContent(leftoverLabelText("Portions left"), value: pantryBatchAmount(remaining.amount))
                        }
                    }.listRowBackground(Theme.selection)
                } else if model.pending != nil {
                    Text(leftoverLabelText("Return to Pantry tools to review the pending save."))
                } else if failed || model.snapshot?.state != label.basis || !model.canEdit {
                    Text(leftoverLabelText("Close this label and refresh My Pantry to check the latest count and reservations."))
                        .foregroundStyle(Theme.warning)
                } else {
                    Section {
                        LeftoverLabelCard(label: label)
                            .listRowInsets(EdgeInsets())
                    }
                    if allowsClaim {
                        claimSection
                        if label.available > .zero { LeftoverMealSection(model: model, label: label) }
                    }
                    LeftoverLabelActions(label: label)
                }
            }
            .privacySensitive()
            .navigationTitle(leftoverLabelText("Container label"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(ledgerText("Done")) { dismiss() }.disabled(saving)
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private var claimSection: some View {
        Section {
            if label.canClaim {
                Button(leftoverLabelText("Claim 1 serving")) { confirming = true }
                    .buttonStyle(PrimaryAction())
                    .accessibilityIdentifier("leftovers.claim")
                    .confirmationDialog(leftoverLabelText("Take one serving from this batch?"),
                                        isPresented: $confirming, titleVisibility: .visible) {
                        Button(leftoverLabelText("Confirm serving")) { Task { await claim() } }
                        Button(cookCompletionText("Cancel"), role: .cancel) {}
                    } message: {
                        Text(verbatim: label.name + " · " + pantryLocationName(label.location))
                    }
            } else {
                Label(leftoverLabelText("There isn’t a whole serving free after reservations."), systemImage: "bookmark")
                    .foregroundStyle(Theme.warning)
                    .accessibilityIdentifier("leftovers.held")
            }
        } footer: {
            Text(leftoverLabelText("My Pantry checks reservations again before subtracting one serving."))
        }
    }

    private func claim() async {
        guard current, allowsClaim, !saving, !saved, !failed else { return }
        saving = true
        defer { saving = false }
        do {
            try await model.claimLeftover(label)
            saved = true
        } catch { failed = true }
    }
}
