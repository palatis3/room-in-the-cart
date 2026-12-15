import CoreDomain
import LocalStore
import SwiftUI

private func discardText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "PantryDiscards")
}

private func discardFormat(_ key: String, _ argument: String) -> String {
    String(format: discardText(key), locale: .current, argument)
}

enum PantryDiscardReason: String, CaseIterable {
    case tooMuch, plansChanged, disliked, unknown

    var title: String {
        switch self {
        case .tooMuch: discardText("Too much")
        case .plansChanged: discardText("Plans changed")
        case .disliked: discardText("Didn’t like it")
        case .unknown: discardText("Unknown")
        }
    }
}

/// Presets fill the existing editable reason. A blank field still means skip.
struct PantryDiscardReasonField: View {
    @Binding var reason: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Menu {
                ForEach(PantryDiscardReason.allCases, id: \.self) { choice in
                    Button(choice.title) { reason = choice.title }
                        .accessibilityIdentifier("pantry.discardChoice." + choice.rawValue)
                }
                if !reason.isEmpty {
                    Button(discardText("Clear reason")) { reason = "" }
                }
            } label: {
                Label(discardText("Choose a reason (optional)"), systemImage: "list.bullet")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("pantry.discardChoices")
            TextField("", text: $reason, prompt: Text(discardText("Or write your own")), axis: .vertical)
                .lineLimit(1...4).textFieldStyle(WorkingInputStyle())
                .accessibilityLabel(pantryText("Reason (optional)"))
                .accessibilityIdentifier("pantry.discardReason")
        }
    }
}

private struct DiscardRemindersKey: EnvironmentKey {
    static let defaultValue: [UUID: PantryDiscardReminder] = [:]
}

private extension EnvironmentValues {
    var discardReminders: [UUID: PantryDiscardReminder] {
        get { self[DiscardRemindersKey.self] }
        set { self[DiscardRemindersKey.self] = newValue }
    }
}

extension View {
    func discardReminders(model: LedgerModel, shopID: UUID?) -> some View {
        modifier(ShoppingDiscardHistory(model: model, shopID: shopID))
    }

    func discardReminder(for line: ShoppingLine) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            self
            GroceryDiscardReminder(line: line)
        }
    }
}

private struct ShoppingDiscardHistory: ViewModifier {
    @ObservedObject var model: LedgerModel
    let shopID: UUID?
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.pantryDigestAccess) private var access
    @Environment(\.scenePhase) private var scene
    @ObservedObject private var memory = PantryDigestStore.shared.packMemory
    @ObservedObject private var digest = PantryDigestStore.shared
    @State private var loaded: Request?
    @State private var history: History?
    @State private var reminders: [UUID: PantryDiscardReminder] = [:]

    private struct Request: Equatable {
        let scope: PantryDigestScope
        let state: InventoryState
        let shop: UUID
        let ledger: UUID
        let revision: Int64
        let packs: UUID
        let preferences: UUID
    }

    /// Checking off a grocery changes the ledger revision, but not the pantry.
    /// Reuse only verified events from the same adult and pantry snapshot.
    private struct History {
        let scope: PantryDigestScope
        let state: InventoryState
        let foodIDs: Set<UUID>
        let rows: [PantryDiscardRow]
    }

    private var request: Request? {
        guard scene == .active, let access, access.authorized(), let shopID,
              let ledger = model.sourceWorkspaceID, model.ready, !model.isRecoveredCopy,
              !model.hasPendingLedgerDeletion, pickup.ready, !pickup.hasPendingSave, !pickup.saving,
              let state = pickup.pantrySnapshot?.state, state.workspaceID == access.scope.origin,
              !pickup.journeys.contains(where: { $0.id == shopID && $0.closedAt != nil }) else { return nil }
        return Request(scope: access.scope, state: state, shop: shopID, ledger: ledger, revision: model.revision,
                       packs: memory.generation, preferences: digest.generation)
    }

    func body(content: Content) -> some View {
        let target = request
        content.environment(\.discardReminders, target != nil && loaded == target ? reminders : [:])
            .task(id: target) {
                guard !Task.isCancelled, target == request else { return }
                guard let target, let snapshot = pickup.pantrySnapshot,
                      let shop = model.workspace.shops.first(where: { $0.id == target.shop }),
                      snapshot.lots.contains(where: { ($0.discardedTimes ?? 0) > 0 }) else {
                    history = nil
                    loaded = nil
                    reminders = [:]
                    return
                }
                do {
                    let preferences = try memory.discardPreferences(target.scope)
                    let minimums = try digest.document(target.scope).minimums ?? []
                    let links = Dictionary(uniqueKeysWithValues: minimums.map { ($0.productLink(in: target.scope), $0.foodID) })
                    let matches = PantryDiscardMatches(shop: shop, lots: snapshot.lots, hidden: preferences.hidden, minimumLinks: links)
                    let foods = matches.foodIDs
                    guard !foods.isEmpty else {
                        history = nil
                        reminders = [:]
                        loaded = nil
                        return
                    }
                    let rows: [PantryDiscardRow]
                    if let history, history.scope == target.scope, history.state == target.state,
                       foods.isSubset(of: history.foodIDs) {
                        rows = history.rows
                    } else {
                        guard let pantry = pickup.makePantryModel() else { throw PantryDigestFailure.changed }
                        rows = try await pantry.shoppingDiscards(foodIDs: foods, in: snapshot)
                    }
                    guard !Task.isCancelled, target == request else { return }
                    history = History(scope: target.scope, state: target.state, foodIDs: foods, rows: rows)
                    reminders = matches.reminders(history: rows, packs: preferences.packs,
                                                  reviews: model.workspace.packSelections, ledgerWorkspace: target.ledger)
                    loaded = target
                } catch {
                    guard !Task.isCancelled, target == request else { return }
                    history = nil
                    reminders = [:]
                    loaded = nil
                }
            }
    }
}

struct GroceryDiscardReminder: View {
    let line: ShoppingLine
    @Environment(\.discardReminders) private var reminders
    @Environment(\.pantryDigestAccess) private var access
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var failed = false

    var body: some View {
        if let item = reminders[line.id], let access, access.authorized() {
            HStack(alignment: .top, spacing: 10) {
                if !typeSize.isAccessibilitySize { PantrySectionIcon("clock.arrow.circlepath") }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: discardFormat("Last discard · %@", item.reason ?? discardText("No reason recorded")))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                        .accessibilityIdentifier("shop.lastDiscard." + line.id.uuidString)
                    if item.count > 1 {
                        Text(discardFormat("Recorded discards · %@", item.count.formatted()))
                            .font(.footnote).foregroundStyle(Theme.secondary)
                    }
                    if let size = item.smallerPack {
                        let amount = size.reviewedGroceryCountLabel(named: line.name) ?? pantryQuantity(size)
                        Label(discardFormat("Smaller saved pack · %@", amount), systemImage: "shippingbox")
                            .font(.subheadline).foregroundStyle(Theme.ink)
                            .accessibilityIdentifier("shop.smallerPack." + line.id.uuidString)
                    }
                    Button {
                        do {
                            try PantryDigestStore.shared.packMemory.hideDiscardReminder(
                                foodID: item.foodID, lotID: item.lotID, access: access)
                        } catch { failed = true }
                    } label: {
                        Text(discardText("Don’t remind me again"))
                            .font(.footnote.weight(.semibold)).multilineTextAlignment(.leading)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(discardFormat("Don’t remind me again for %@", line.name))
                    .accessibilityIdentifier("shop.hideDiscard." + line.id.uuidString)
                    if failed {
                        Text(discardText("Couldn’t hide this reminder. Try again."))
                            .font(.footnote).foregroundStyle(Theme.error)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12).padding(.top, 10)
            .background(Theme.selection.opacity(0.52), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.vertical, 4)
            .privacySensitive()
        }
    }
}
