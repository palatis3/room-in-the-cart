import CoreDomain
import SwiftUI

/// Private, editable text review. The document contains recognized text and geometry, never source media.
struct ReceiptLineDraft: Codable, Equatable {
    typealias Position = ExtractedReceiptDocument.Selection
    let workspaceID: UUID
    let document: ExtractedReceiptDocument
    let merchant: String
    let stage: ReceiptAcquisition.DocumentLine.Stage
    let selection: Set<Position>
    let linkedAmountItems: Set<Position>
    let reviewedWording: [Position: String]
    let omittedLines: Set<Position>

    var receiptID: UUID { ReceiptAcquisition.identity(["document", document.digest.base64EncodedString()]) }

    func validate() throws {
        guard document.digest.count == 32, document.firstSectionDigest.map({ $0.count == 32 }) != false,
              (1...20).contains(document.pages.count), merchant.utf8.count <= 2048, !merchant.contains("\0"),
              selection.count <= 200, linkedAmountItems.isSubset(of: selection) else { throw PantryReceiptError.invalid }
        var positions = Set<Position>()
        var characters = 0
        for (index, page) in document.pages.enumerated() {
            guard page.id == index + 1, page.lines.count <= 200 else { throw PantryReceiptError.invalid }
            for line in page.lines {
                characters += line.text.count
                guard (1...200).contains(line.id), positions.insert(.init(page: page.id, line: line.id)).inserted,
                      !line.text.contains("\0"), characters <= 100_000,
                      validWordReadings(in: line) else { throw PantryReceiptError.invalid }
            }
        }
        let visible = positions.subtracting(omittedLines)
        guard omittedLines.isSubset(of: positions), selection.isSubset(of: visible),
              Set(reviewedWording.keys).isSubset(of: visible),
              reviewedWording.values.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                  !$0.contains(where: \.isNewline) && $0.utf8.count <= 2048 }) else { throw PantryReceiptError.invalid }
        if !linkedAmountItems.isEmpty {
            let pairs = document.amountAssociations
            let all = pairs.merging(document.splitAmountAssociations(excluding: pairs)) { first, _ in first }
            let amounts = Set(linkedAmountItems.compactMap { all[$0] })
            guard stage != .order, amounts.count == linkedAmountItems.count, amounts.isSubset(of: visible),
                  selection.union(amounts).count <= 200, amounts.isDisjoint(with: reviewedWording.keys),
                  linkedAmountItems.isDisjoint(with: reviewedWording.keys) else { throw PantryReceiptError.invalid }
        }
    }
    private func validWordReadings(in line: ReceiptDocumentPage.Line) -> Bool {
        guard !line.wordReadings.isEmpty else { return true }
        // One observation offers two alternate readings; an assembled printed row can contain four observations.
        guard line.wordReadings.count <= 8 else { return false }
        let words = line.text.split(whereSeparator: \.isWhitespace)
        return line.wordReadings.allSatisfy { reading in
            guard words.indices.contains(reading.wordIndex), !reading.replacement.isEmpty,
                  reading.replacement.utf8.count <= 2048, reading.wording.utf8.count <= 4096,
                  !reading.replacement.contains(where: { $0.isWhitespace || $0 == "\0" }) else { return false }
            let original = words[reading.wordIndex]
            return reading.word == original && reading.replacement != original &&
                line.text.replacingCharacters(in: original.startIndex..<original.endIndex, with: reading.replacement) == reading.wording
        }
    }

}

@MainActor
final class PrivateReceiptDraftSession: ObservableObject {
    @Published private(set) var saved: SavedReceiptDraft?
    @Published private(set) var ready = false
    @Published private(set) var busy = false
    @Published private(set) var problem: String?
    private(set) var activeReceiptID: UUID?
    // The value shown at the last successful save. The protected representation
    // removes confirmations, so the editable view may contain additional transient choices.
    private var lastWritten: SavedReceiptDraft.Payload?
    private var epoch = UUID()

    func reset() {
        epoch = UUID()
        saved = nil
        activeReceiptID = nil
        lastWritten = nil
        ready = false
        busy = false
        problem = nil
    }

    func load(_ model: PantryModel) async {
        guard model.permitsPrivateReceiptDraft, !busy else { return }
        let token = epoch, generation = model.generation
        busy = true
        defer { if epoch == token { busy = false } }
        do {
            let current = try await model.savedReceiptDraft()
            guard token == epoch, generation == model.generation, model.permitsPrivateReceiptDraft else { return }
            if current?.revision != saved?.revision { activeReceiptID = nil; lastWritten = nil }
            saved = current
            ready = true
            problem = nil
        } catch {
            guard epoch == token, model.generation == generation else { return }
            ready = false
            problem = pantryText("The saved draft could not be opened. Try again.")
        }
    }

    func resume(revision: UUID, model: PantryModel) async -> SavedReceiptDraft? {
        guard ready, !busy, saved?.revision == revision, model.permitsPrivateReceiptDraft else { return nil }
        let token = epoch, generation = model.generation
        await load(model)
        guard token == epoch, generation == model.generation, model.permitsPrivateReceiptDraft, ready else { return nil }
        guard let saved, saved.revision == revision else {
            problem = pantryText(saved == nil
                ? "This saved draft is no longer available."
                : "The saved draft changed. Check the updated details and choose Resume again.")
            return nil
        }
        lastWritten = saved.payload
        switch saved.payload {
        case .lines(let value): activeReceiptID = value.receiptID
        case .putaway(let value): activeReceiptID = value.draftID
        }
        return saved
    }

    func activeRevision(for id: UUID) -> UUID? { activeReceiptID == id ? saved?.revision : nil }

    // Exiting without a warning requires the exact protected value, including
    // confirmations, and the same revision still on disk in this workspace.
    func canCloseUnchangedReview(_ draft: ReceiptImportDraft, model: PantryModel) async -> Bool {
        guard ready, !busy, problem == nil, model.permitsPrivateReceiptDraft,
              let saved, activeRevision(for: draft.draftID) == saved.revision,
              saved.payload == .putaway(draft) else { return false }
        let token = epoch, generation = model.generation
        busy = true
        defer { if epoch == token { busy = false } }
        guard let current = try? await model.savedReceiptDraft(),
              token == epoch, generation == model.generation, model.permitsPrivateReceiptDraft,
              activeRevision(for: draft.draftID) == saved.revision else { return false }
        return current.revision == saved.revision && current.payload == saved.payload
    }

    func matchesLastSave(_ value: SavedReceiptDraft.Payload) -> Bool {
        switch (lastWritten, value) {
        case let (.lines(a)?, .lines(b)):
            return a.receiptID == b.receiptID && a.merchant == b.merchant && a.stage == b.stage &&
                a.selection == b.selection && a.reviewedWording == b.reviewedWording &&
                a.linkedAmountItems == b.linkedAmountItems && a.omittedLines == b.omittedLines
        case let (.putaway(a)?, .putaway(b)):
            return a.draftID == b.draftID && a.hasOpenedComparison == b.hasOpenedComparison &&
                a.merchant == b.merchant && a.reference == b.reference &&
                a.language == b.language && a.currency == b.currency && a.receiptTotal == b.receiptTotal &&
                a.purchaseDate == b.purchaseDate && a.purchaseTimeZone == b.purchaseTimeZone && a.lines == b.lines
        default:
            return false
        }
    }

    @discardableResult
    func write(_ payload: SavedReceiptDraft.Payload, id: UUID, model: PantryModel) async -> Bool {
        guard !busy, ready, model.permitsPrivateReceiptDraft, saved == nil || activeRevision(for: id) != nil else { return false }
        let token = epoch, generation = model.generation
        busy = true
        defer { if epoch == token { busy = false } }
        do {
            let next = try await model.saveReceiptDraft(payload, replacing: activeRevision(for: id))
            guard token == epoch, generation == model.generation, model.permitsPrivateReceiptDraft else { return false }
            saved = next
            activeReceiptID = id
            lastWritten = payload
            problem = nil
            return true
        } catch {
            guard epoch == token, generation == model.generation else { return false }
            problem = pantryText("The draft could not be saved. Your review is still open. Try again or reopen the saved draft.")
            return false
        }
    }

    func discard(_ version: UUID, model: PantryModel) async {
        guard !busy, ready, saved?.revision == version, model.permitsPrivateReceiptDraft else { return }
        let token = epoch, generation = model.generation
        busy = true
        defer { if epoch == token { busy = false } }
        do {
            try await model.discardReceiptDraft(revision: version)
            guard token == epoch, generation == model.generation, model.permitsPrivateReceiptDraft else { return }
            saved = nil
            activeReceiptID = nil
            lastWritten = nil
            problem = nil
        } catch {
            guard epoch == token, generation == model.generation else { return }
            problem = pantryText("The saved draft could not be discarded. Reopen it and try again.")
        }
    }
}

/// A presentation token cannot be reused after the authorized model or its workspace changes.
struct ReceiptDraftRoute {
    let revision: UUID
    let modelID: ObjectIdentifier
    let generation: UUID
    let workspaceID: UUID

    @MainActor func isCurrent(_ model: PantryModel) -> Bool {
        modelID == ObjectIdentifier(model) && generation == model.generation &&
            workspaceID == model.snapshot?.state.workspaceID && model.permitsPrivateReceiptDraft
    }
}

struct ResumedReceiptEntry: View {
    @ObservedObject var model: PantryModel
    let route: ReceiptDraftRoute
    var didFinishWithLot: (UUID) -> Void = { _ in }
    var didSaveReceipt: () -> Void = {}
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss

    private var current: Bool { scene != .background && route.isCurrent(model) }

    var body: some View {
        Group {
            if current {
                PantryReceiptEntry(model: model, didFinishWithLot: didFinishWithLot, didSaveReceipt: didSaveReceipt,
                                   resumeRevision: route.revision)
            }
        }
        .onChange(of: current, initial: true) { _, allowed in if !allowed { dismiss() } }
    }
}

/// Shows only a revision and its display name while this private, authorized entry is visible.
struct ReceiptStartButton: View {
    @ObservedObject var model: PantryModel
    let presentingReceipt: Bool
    let identifier: String
    var includesAdd = true
    var highlightsDraft = false
    let resume: (ReceiptDraftRoute) -> Void
    let open: () -> Void
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var saved: Summary?

    private struct Scope: Equatable {
        let model: ObjectIdentifier
        let generation: UUID
        let workspace: UUID
    }
    private struct Summary: Identifiable {
        let scope: Scope
        let id: UUID
        let name: String
        let stage: String
        let progress: String
    }
    private var scope: Scope? {
        guard scene == .active, model.permitsPrivateReceiptDraft, let workspace = model.snapshot?.state.workspaceID else { return nil }
        return Scope(model: ObjectIdentifier(model), generation: model.generation, workspace: workspace)
    }
    private var visibleScope: Scope? {
        presentingReceipt ? nil : scope
    }

    var body: some View {
        VStack(alignment: .leading, spacing: highlightsDraft ? 12 : 4) {
            if let saved, saved.scope == visibleScope {
                Button {
                    guard saved.scope == visibleScope else { return }
                    resume(ReceiptDraftRoute(revision: saved.id, modelID: saved.scope.model,
                                             generation: saved.scope.generation, workspaceID: saved.scope.workspace))
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            if typeSize.isAccessibilitySize {
                                Text(pantryText("Resume receipt draft"))
                                    .font(.headline).foregroundStyle(Theme.action)
                            } else {
                                Label(pantryText("Resume receipt draft"), systemImage: "lock.doc")
                                    .font(.headline).foregroundStyle(Theme.action)
                            }
                            if !saved.name.isEmpty {
                                Text(verbatim: saved.name).font(Theme.editorialFont(highlightsDraft ? .title3 : .headline))
                                    .foregroundStyle(Theme.ink)
                            }
                            if highlightsDraft { ReceiptPerforation().padding(.vertical, 3) }
                            Text(verbatim: saved.stage).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
                            Text(verbatim: saved.progress).font(.footnote).monospacedDigit().foregroundStyle(Theme.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if !typeSize.isAccessibilitySize {
                            Image(systemName: "chevron.forward").accessibilityHidden(true)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.vertical, highlightsDraft ? 12 : 8)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .background(highlightsDraft ? DinnerTint.lavender : Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.controlEdge)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier(identifier + ".resume")
            }
            if includesAdd {
                ReceiptAddButton(model: model, identifier: identifier, open: open)
            }
        }
        .buttonStyle(.borderless)
        .task(id: visibleScope) {
            let requested = visibleScope
            saved = nil
            guard let requested, let result = try? await model.savedReceiptDraft(), !Task.isCancelled,
                  requested == visibleScope, result.payload.workspaceID == requested.workspace else { return }
            saved = Summary(scope: requested, id: result.revision, name: result.payload.merchantName,
                            stage: result.payload.resumeStage, progress: result.payload.resumeProgress)
        }
    }
}

struct ReceiptAddButton: View {
    @ObservedObject var model: PantryModel
    let identifier: String
    let open: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let title = pantryText("Add a receipt")
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: pantryReceiptSymbol).accessibilityHidden(true)
                Text(verbatim: title).fixedSize(horizontal: false, vertical: true)
            }
            .fixedSize(horizontal: false, vertical: true)
            .font(.body.weight(.semibold))
            .foregroundStyle(Theme.action)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Theme.surface, in: shape)
            .overlay {
                shape.strokeBorder(Theme.controlEdge, lineWidth: contrast == .increased ? 2 : 1)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .disabled(!model.canEdit)
        .accessibilityIdentifier(identifier)
    }
}

struct PrivateReceiptDraftContext {
    let model: PantryModel
    let session: PrivateReceiptDraftSession
    let closeReceipt: () -> Void
}
private struct PrivateReceiptDraftKey: EnvironmentKey {
    static let defaultValue: PrivateReceiptDraftContext? = nil
}
extension EnvironmentValues {
    var privateReceiptDraft: PrivateReceiptDraftContext? {
        get { self[PrivateReceiptDraftKey.self] }
        set { self[PrivateReceiptDraftKey.self] = newValue }
    }
}

struct PrivateReceiptDraftSave: View {
    @ObservedObject var session: PrivateReceiptDraftSession
    let model: PantryModel
    let id: UUID
    let isLineSelection: Bool
    var originalUnavailable = false
    var atConfirmation = false
    let payload: () -> SavedReceiptDraft.Payload

    var body: some View {
        if model.permitsPrivateReceiptDraft {
            let active = session.activeRevision(for: id) != nil
            if active {
                let changedMessage = atConfirmation
                    ? "Leaving keeps only the last saved draft. Update it to keep these changes."
                    : "There are changes since the last saved draft. Update it to keep them."
                let matches = session.matchesLastSave(payload())
                VStack(alignment: .leading, spacing: 5) {
                    Text(pantryText(matches ? "Draft saved on this iPhone." : changedMessage))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(matches ? Theme.action : Theme.warning)
                        .accessibilityIdentifier("receipt.draft.saved")
                    if let saved = session.saved {
                        Text(verbatim: matches ? saved.payload.resumeProgress : pantryFormat("Last saved: %@", saved.payload.resumeProgress))
                            .font(.subheadline).monospacedDigit().foregroundStyle(Theme.secondary)
                            .accessibilityIdentifier("receipt.draft.savedProgress")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            } else if session.saved == nil {
                Text(pantryText("Save a draft before leaving the app or locking this iPhone. Resume the saved text from Pantry or Receipt history."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                    .accessibilityIdentifier("receipt.unsavedReviewNotice")
            } else {
                UnsavedReceiptReviewNotice()
            }
            if originalUnavailable { ReceiptDraftOriginalUnavailable() }
            if session.saved == nil || active {
                saveButton(active: active)
                DisclosureGroup(pantryText("What the draft keeps")) {
                    Text(pantryText(draftContents)).font(.footnote).foregroundStyle(Theme.secondary)
                    if !isLineSelection {
                        Text(putawayText("A linked line keeps a reminder to choose the delivery again."))
                            .font(.footnote).foregroundStyle(Theme.secondary)
                    }
                }.disclosureGroupStyle(LabeledFormDisclosureStyle(label: pantryText("What the draft keeps"),
                    identifier: "receipt.draft.contents"))
            } else {
                Text(pantryText("Another receipt draft is saved on this iPhone. Open Add a receipt to resume or discard it before saving this one."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
            if let problem = session.problem {
                Text(verbatim: problem).foregroundStyle(Theme.warning).accessibilityIdentifier("receipt.draft.problem")
                if !session.ready {
                    Button(pantryText("Try again")) { Task { await session.load(model) } }
                }
            }
        }
    }

    private var draftContents: String {
        if isLineSelection {
            return "The draft keeps all recognized text, the store, your wording and line choices. The photo or file is excluded."
        }
        if atConfirmation {
            return "The draft keeps every line in this review, including lines you skip, along with the store, date, amounts and storage choices. Resume opens the editable lines for a new confirmation. The photo or file is excluded."
        }
        return "The draft keeps every line in this review, including lines you skip, along with the store, date, amounts and storage choices. Recheck the date, package and any linked purchases when you return. The original image or file is excluded."
    }

    private func saveButton(active: Bool) -> some View {
        Button {
            let value = payload()
            Task { await session.write(value, id: id, model: model) }
        } label: {
            JournalActionLabel(pantryText(active ? "Update saved draft" : "Save draft on this iPhone"), systemImage: "square.and.arrow.down")
        }.disabled(!session.ready || session.busy)
            .accessibilityIdentifier("receipt.draft.save")
    }
}

struct ReceiptDraftOriginalUnavailable: View {
    var body: some View {
        Text(pantryText("The original photo or file is unavailable in a saved draft."))
            .font(.footnote).foregroundStyle(Theme.secondary)
            .accessibilityIdentifier("receipt.draft.originalUnavailable")
    }
}

extension SavedReceiptDraft.Payload {
    var merchantName: String {
        switch self {
        case .lines(let draft): draft.merchant
        case .putaway(let draft): draft.merchant
        }
    }

    var resumeStage: String {
        switch self {
        case .lines: pantryText("Select printed lines")
        case .putaway: pantryText("Review what goes in Pantry")
        }
    }

    var resumeProgress: String {
        let total: Int
        let selected: Int
        switch self {
        case .lines(let draft):
            total = draft.document.pages.reduce(0) { $0 + $1.lines.count } - draft.omittedLines.count
            selected = draft.selection.count
        case .putaway(let draft):
            total = draft.lines.count
            selected = draft.selectedLines.count
        }
        let saved = total == 1 ? putawayText("1 line saved in draft")
            : String(format: putawayText("%@ lines saved in draft"), total.formatted())
        let choice: String
        switch self {
        case .lines: choice = putawayText("%@ selected for review")
        case .putaway: choice = putawayText("%@ selected for receipt")
        }
        return saved + " · " + String(format: choice, selected.formatted())
    }
}

/// Re-read the presented editor on both sides of the asynchronous write. A
/// successful older write is still resumable, but cannot dismiss newer edits.
@MainActor
struct ReceiptDraftPause {
    let id: UUID
    let current: () -> SavedReceiptDraft.Payload?
    let save: (SavedReceiptDraft.Payload) async -> Bool
    let leave: () -> Void

    func perform() async {
        guard let snapshot = current(), snapshot.sourceID == id else { return }
        guard await save(snapshot), current() == snapshot else { return }
        leave()
    }
}

private struct PrivateReceiptEditingLock: ViewModifier {
    @ObservedObject var session: PrivateReceiptDraftSession

    func body(content: Content) -> some View {
        content.disabled(session.busy)
    }
}

extension View {
    @ViewBuilder func lockReceiptEditing(during session: PrivateReceiptDraftSession?) -> some View {
        if let session { modifier(PrivateReceiptEditingLock(session: session)) } else { self }
    }
}

struct ReceiptSaveAndPauseButton: View {
    @ObservedObject var session: PrivateReceiptDraftSession
    let model: PantryModel
    let id: UUID
    let payload: () -> SavedReceiptDraft.Payload?
    let leave: () -> Void

    var body: some View {
        if model.permitsPrivateReceiptDraft, session.saved == nil || session.activeRevision(for: id) != nil {
            Button(putawayText("Save draft and pause")) {
                Task {
                    await ReceiptDraftPause(id: id, current: payload, save: { await session.write($0, id: id, model: model) },
                                            leave: leave).perform()
                }
            }
            .frame(minHeight: 44)
            .disabled(!session.ready || session.busy)
            .accessibilityIdentifier("receipt.draft.pause")
        }
    }
}

/// Discarding current edits never removes a previously saved revision.
struct PrivateReceiptExitActions: View {
    @ObservedObject var session: PrivateReceiptDraftSession
    let model: PantryModel
    let id: UUID
    let payload: () -> SavedReceiptDraft.Payload?
    let leave: () -> Void

    var body: some View {
        Button(pantryText("Save draft and close")) {
            Task {
                await ReceiptDraftPause(id: id, current: payload, save: { await session.write($0, id: id, model: model) },
                                        leave: leave).perform()
            }
        }
        .disabled(!session.ready || session.busy)
        .accessibilityIdentifier("receipt.exit.save")
        Button(session.activeRevision(for: id) == nil ? pantryText("Discard draft") : pantryText("Discard unsaved changes"),
               role: .destructive, action: leave)
            .disabled(session.busy)
            .accessibilityIdentifier("receipt.exit.discard")
        Button(pantryText("Keep editing"), role: .cancel) {}
            .accessibilityIdentifier("receipt.exit.keepEditing")
    }
}
