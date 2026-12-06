import CoreDomain
import SwiftUI

/// A stock commit publishes its lot before Pickup finishes refreshing the authorized read.
struct PantryShelfEdit {
    let session: PantryShelfCount
    let adding: Bool
    let scope: PantryDigestScope
    let lotID: UUID
    let revision: Int64
    let observationID: UUID

    init(session: PantryShelfCount, adding: Bool, scope: PantryDigestScope, proposed: InventoryLot) {
        self.session = session
        self.adding = adding
        self.scope = scope
        lotID = proposed.id
        revision = proposed.revision
        observationID = proposed.observationID
    }

    @MainActor func ready(model: PantryModel, access: PantryDigestAccess?) -> Bool {
        guard model.savedLotID == lotID, !model.busy, model.pending == nil, model.phase == .ready,
              model.snapshot?.state.workspaceID == scope.origin,
              let access, access.scope == scope, access.authorized() else { return false }
        return true
    }

    enum Progress: Equatable { case recorded, elsewhere, changed, full }

    @MainActor private func committedLot(in model: PantryModel) -> InventoryLot? {
        model.snapshot?.lots.first {
            $0.id == lotID && $0.source.originID == scope.origin && $0.revision == revision && $0.observationID == observationID
        }
    }

    @discardableResult
    @MainActor func record(model: PantryModel, access: PantryDigestAccess, store: PantryDigestStore) throws -> Progress {
        guard ready(model: model, access: access) else { throw PantryDigestFailure.changed }
        // A replay may already include another person's later edit. Never certify that newer count.
        guard let lot = committedLot(in: model) else { return .changed }
        guard session.includes(lot) else { return .elsewhere }
        let original = try store.document(scope).shelf
        guard var next = original, next.id == session.id, next.location == session.location,
              next.exactPlace == session.exactPlace else { return .changed }
        // A write can have landed before its final file protection step reported an error.
        if next.answer(for: lot) == .recounted { return .recorded }
        if adding && next.isFull { return .full }
        guard next.markSaved(lot, from: session, adding: adding) else { return .changed }
        try store.updateShelf(original, next: next, access: access)
        return .recorded
    }

    /// Recheck the durable observation after an interruption. Never submit another inventory command.
    @MainActor func retryCount(model: PantryModel, access: PantryDigestAccess, store: PantryDigestStore) async throws -> Progress {
        guard ready(model: model, access: access), let lot = committedLot(in: model) else { return .changed }
        do { try await model.verifyDigestLot(lot, origin: scope.origin) }
        catch PantryDigestFailure.changed { return .changed }
        try Task.checkCancellation()
        return try record(model: model, access: access, store: store)
    }
}

struct PantryShelfView: View {
    @ObservedObject var model: PantryModel
    let openingAccess: PantryDigestAccess
    private var scope: PantryDigestScope { openingAccess.scope }
    @Environment(\.scenePhase) private var scene
    @Environment(\.pantryDigestAccess) private var currentAccess
    @ObservedObject private var store = PantryDigestStore.shared
    @State private var filter = PantryShelfFilter.storage(.cupboard)
    @State private var choosingPlace = false
    @State private var name = ""
    @State private var sheet: PantrySheet?
    @State private var editingLot: UUID?
    @State private var adding = false
    @State private var editingSession: PantryShelfCount?
    @State private var reviewedEdit: PantryShelfEdit?
    private enum SavedFood {
        case retry(PantryShelfEdit, failedAgain: Bool)
        case status(PantryShelfEdit.Progress)
    }
    @State private var savedFood: SavedFood?
    @State private var retrying = false
    @State private var error = false
    @State private var selected = Set<UUID>()

    private var access: PantryDigestAccess? {
        guard let currentAccess, currentAccess.scope == scope, currentAccess.authorized(),
              model.snapshot?.state.workspaceID == scope.origin else { return nil }
        return currentAccess
    }

    // Keep the editor mounted while its own write refreshes the pantry snapshot.
    // The returned access still denies stock reads and actions during that refresh.
    @MainActor static func editorAccess(opened: PantryDigestAccess, current: PantryDigestAccess?, scene: ScenePhase,
                                        workspace: UUID?, saving: Bool) -> PantryDigestAccess? {
        guard opened.scope.origin == workspace else { return nil }
        return opened.forPackReview(current: current, scene: scene, saving: saving)
    }

    var body: some View {
        let presentation = Self.editorAccess(opened: openingAccess, current: currentAccess, scene: scene,
                                            workspace: model.snapshot?.state.workspaceID, saving: model.busy)
        JournalList {
            if let reviewedEdit, model.savedLotID == reviewedEdit.lotID, presentation != nil {
                ProgressView(pantryText("Saving your change…"))
            } else if let access, let savedFood {
                savedFoodNotice(savedFood, access: access)
            } else if let access, let doc = try? store.document(scope), let snapshot = model.snapshot {
                if let session = doc.shelf {
                    let byID = Dictionary(uniqueKeysWithValues: snapshot.lots.map { ($0.id, $0) })
                    let shelf = session.batches.compactMap { byID[$0.id] }.filter(session.includes)
                    let remaining = shelf.filter { session.answer(for: $0) == nil }
                    let answered = shelf.filter { session.answer(for: $0) != nil }
                    Section {
                        if let lot = remaining.first {
                            shelfLot(lot, session: session, snapshot: snapshot, access: access)
                        }
                        if remaining.count > 1 {
                            DisclosureGroup(pantryText("Other batches to check")) {
                                ForEach(remaining.dropFirst()) { lot in
                                    shelfLot(lot, session: session, snapshot: snapshot, access: access)
                                }
                            }
                            .disclosureGroupStyle(LabeledFormDisclosureStyle(label: pantryText("Other batches to check"),
                                                                            identifier: "pantry.shelf.otherBatches"))
                        }
                        if !answered.isEmpty {
                            DisclosureGroup(pantryText("Reviewed batches")) {
                                ForEach(answered) { lot in
                                    shelfLot(lot, session: session, snapshot: snapshot, access: access)
                                }
                            }
                            .disclosureGroupStyle(LabeledFormDisclosureStyle(label: pantryText("Reviewed batches"),
                                                                            identifier: "pantry.shelf.reviewedBatches"))
                        }
                        if session.isFull {
                            Text(pantryText("This count has 128 batches. Finish it before adding more food."))
                        } else {
                            Button(pantryText("Add a found item")) { editingSession = session; adding = true; editingLot = nil; sheet = .found(session) }
                        }
                    } header: {
                        if !session.name.isEmpty { Text(verbatim: session.name) }
                        if let place = session.exactPlace {
                            Text(verbatim: place.path)
                        } else if session.name.isEmpty {
                            Text(pantryStorageTypeName(session.location))
                        }
                    } footer: {
                        Text(pantryText("Leave this screen to resume your count later."))
                    }
                    Button(pantryText("Finish shelf count")) {
                        do {
                            try store.updateShelf(session, next: nil, access: access)
                            selected.removeAll()
                            filter = .storage(session.location)
                            name = ""
                            error = false
                        } catch { self.error = true }
                    }
                } else {
                    countSetup(snapshot)
                }
                if error { Text(pantryText("Food or reservations changed. Refresh and review again before saving.")) }
            } else { Text(pantryText("Unlock the authorized private workspace to view pantry food.")) }
        }
        .navigationTitle(pantryText("Count one shelf"))
        .privacySensitive()
        .onChange(of: filter) { _, _ in
            selected.removeAll()
            error = false
        }
        .onChange(of: model.generation) { _, _ in
            savedFood = nil
            retrying = false
            reviewedEdit = nil
            editingSession = nil
            choosingPlace = false
            selected.removeAll()
            name = ""
            filter = .storage(.cupboard)
        }
        .accessibilityHidden(sheet != nil)
        .onChange(of: model.review?.command.id) { _, _ in
            guard let review = model.review, sheet != nil, let editingSession,
                  adding || editingLot == review.proposedLot.id else { return }
            reviewedEdit = PantryShelfEdit(session: editingSession, adding: adding, scope: scope, proposed: review.proposedLot)
        }
        .onChange(of: reviewedEdit?.ready(model: model, access: scene == .active ? presentation : nil)) { _, ready in
            guard ready == true, let reviewedEdit, let access = presentation else { return }
            defer { self.reviewedEdit = nil; editingSession = nil; editingLot = nil; adding = false }
            error = false
            do {
                let result = try reviewedEdit.record(model: model, access: access, store: store)
                if result != .recorded { savedFood = .status(result) }
            } catch { savedFood = .retry(reviewedEdit, failedAgain: false) }
        }
        .onChange(of: sheet?.id) { _, id in
            if id == nil && model.savedLotID == nil && model.pending == nil {
                reviewedEdit = nil
                editingSession = nil
            }
        }
        .modifier(PantryEntryPresentation(model: model, accessAllowed: presentation != nil, sheet: $sheet, handlesReview: sheet != nil))
        .environment(\.pantryDigestAccess, presentation)
    }

    @ViewBuilder private func savedFoodNotice(_ notice: SavedFood, access: PantryDigestAccess) -> some View {
        // Show this independently of reading the digest. That read can itself be the failed step.
        Section {
            switch notice {
            case .retry(let edit, let failedAgain):
                if retrying {
                    ProgressView(pantryText("Updating the shelf count…"))
                } else if failedAgain {
                    Text(pantryText("The count still couldn’t be updated. Your food is saved."))
                } else {
                    Text(pantryText("Food saved. We couldn’t confirm the shelf count."))
                }
                Button(pantryText("Retry shelf count only")) {
                    guard !retrying else { return }
                    retrying = true
                    let generation = model.generation
                    Task {
                        defer { if model.generation == generation { retrying = false } }
                        do {
                            let result = try await edit.retryCount(model: model, access: access, store: store)
                            guard generation == model.generation, access.authorized() else { return }
                            savedFood = .status(result)
                        } catch {
                            guard generation == model.generation, access.authorized() else { return }
                            savedFood = .retry(edit, failedAgain: true)
                        }
                    }
                }
                .accessibilityIdentifier("pantry.shelf.retryCount")
                .buttonStyle(PrimaryAction())
                Button(pantryText("Continue without retrying")) { savedFood = nil }
            case .status(let progress):
                switch progress {
                case .recorded: Text(pantryText("Food saved and shelf count updated."))
                case .elsewhere: Text(pantryText("Food saved in the other location. This shelf count hasn’t changed."))
                case .changed: Text(pantryText("The food was saved. Review the shelf count again."))
                case .full: Text(pantryText("Food saved. This count already has 128 batches."))
                }
                Button(pantryText("Done")) { savedFood = nil }
            }
        }
        .disabled(retrying)
    }

    @ViewBuilder private func countSetup(_ snapshot: PantryRepository.Snapshot) -> some View {
        let options = PantryShelfCountOptions(filter: filter, lots: snapshot.lots, origin: scope.origin)
        let candidates = options.candidates
        let names = Dictionary(grouping: candidates) { $0.name.lowercased() }
        Section {
            Button { choosingPlace = true } label: {
                HStack {
                    WorkingRouteLabel(pantryText("Filter by location"), detail: filter.title)
                    Image(systemName: "chevron.up.chevron.down").foregroundStyle(Theme.action)
                        .accessibilityHidden(true)
                }.contentShape(Rectangle())
            }
            .accessibilityLabel(pantryText("Filter by location"))
            .accessibilityValue(Text(verbatim: filter.title))
            .accessibilityIdentifier("pantry.shelf.location")
            .sheet(isPresented: $choosingPlace) {
                if access != nil, let current = model.snapshot {
                    let choices = PantryShelfCountOptions(filter: filter, lots: current.lots, origin: scope.origin)
                    PantryShelfSelection(selected: $filter, lots: choices.available, allowsAllLocations: false)
                }
            }
            TextField(pantryText("Shelf name (optional)"), text: $name)
        } footer: {
            Text(pantryText("The shelf name is only for this count. It won’t change where food is stored."))
        }
        Section(pantryText("Choose batches to check")) {
            if candidates.isEmpty {
                Text(pantryText("No batches to check here."))
            }
            ForEach(candidates) { lot in
                Toggle(isOn: Binding(get: { selected.contains(lot.id) }, set: { on in
                    if on { selected.insert(lot.id) } else { selected.remove(lot.id) }
                })) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: lot.name)
                        Text(verbatim: pantryPlacePath(lot.location, lot.namedPlace))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                        if names[lot.name.lowercased(), default: []].count > 1 {
                            Text(pantryFormat("Batch %@", String(lot.id.uuidString.suffix(8))))
                                .font(.footnote).foregroundStyle(Theme.secondary)
                        }
                    }.fixedSize(horizontal: false, vertical: true)
                }.accessibilityIdentifier("pantry.shelf.batch." + lot.id.uuidString)
            }
        }
        .onChange(of: candidates.map(\.id)) { _, ids in selected.formIntersection(ids) }
        Button(pantryText("Start shelf count")) {
            guard let access, model.snapshot?.state == snapshot.state else { error = true; return }
            do {
                let count = try options.start(name: name, selected: selected)
                try store.updateShelf(nil, next: count, access: access)
                error = false
            } catch { self.error = true }
        }
        .buttonStyle(PrimaryAction())
        .accessibilityIdentifier("pantry.shelf.start")
        .disabled(name.utf8.count > 128 || selected.count > PantryShelfCount.capacity || options.placeUnavailable)
    }

    private func shelfLot(_ lot: InventoryLot, session: PantryShelfCount, snapshot: PantryRepository.Snapshot, access: PantryDigestAccess) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(lot.name).font(.title3.weight(.semibold))
            Text(verbatim: pantryPlacePath(lot.location, lot.namedPlace))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            Text(pantryCount(lot.count, estimate: lot.countWording)).monospacedDigit()
            LabeledContent(pantryText("Reserved"), value: pantryQuantity(snapshot.availability.lots.first { $0.id == lot.id }?.held))
            Text(pantryFormat("Batch %@", String(lot.id.uuidString.suffix(8)))).font(.footnote).foregroundStyle(Theme.secondary)
            if let answer = session.answer(for: lot) {
                Label(pantryText(answer == .skipped ? "Skipped" : answer == .present ? "Still here" : "Recounted"),
                      systemImage: answer == .skipped ? "forward" : "checkmark.circle")
                    .foregroundStyle(Theme.ink)
            } else {
                if session.batches.first(where: { $0.id == lot.id })?.revision != lot.revision {
                    Text(pantryText("This batch changed. Check it again.")).foregroundStyle(Theme.warning)
                }
                Button(pantryText("Still here")) { record(.present, lot, session, access) }
                    .buttonStyle(PrimaryAction())
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { shelfActions(lot, session: session, access: access) }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 2) { shelfActions(lot, session: session, access: access) }
                }
            }
        }.buttonStyle(.borderless).padding(.vertical, 4)
    }

    @ViewBuilder private func shelfActions(_ lot: InventoryLot, session: PantryShelfCount, access: PantryDigestAccess) -> some View {
        Button(pantryText("Recount food")) {
            editingSession = session; editingLot = lot.id; adding = false; sheet = .recount(lot.id)
        }.frame(minHeight: 44)
        Button(pantryText("Some left")) {
            editingSession = session; editingLot = lot.id; adding = false; sheet = .review
            Task { await model.prepare(lotID: lot.id, action: .someLeft) }
        }.frame(minHeight: 44)
        Button(pantryText("Skip")) { record(.skipped, lot, session, access) }.frame(minHeight: 44)
    }

    private func record(_ answer: PantryShelfCount.Answer, _ lot: InventoryLot, _ session: PantryShelfCount, _ access: PantryDigestAccess) {
        Task {
            do {
                try await model.verifyDigestLot(lot, origin: scope.origin)
                var next = session
                guard session.includes(lot), let index = next.batches.firstIndex(where: { $0.id == lot.id }) else { return }
                next.batches[index] = .init(id: lot.id, revision: lot.revision, answer: answer)
                try store.updateShelf(session, next: next, sighting: answer == .present ? lot.id : nil, access: access)
                error = false
            } catch { self.error = true; await model.load() }
        }
    }
}
