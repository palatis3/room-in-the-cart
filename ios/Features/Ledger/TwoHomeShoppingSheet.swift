import CoreDomain
import SwiftUI
import UIKit

struct TwoHomeShoppingSheet: View {
    @ObservedObject var model: LedgerModel
    let workspaceID: UUID
    let shopID: UUID
    // Keep the walk above the privacy curtain so locking the phone between
    // aisles hides the groceries without throwing away the shopper's work.
    @State private var walk: TwoHomeShopping?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PrivateShoppingSheet(model: model) {
            TwoHomeEntry(model: model, workspaceID: workspaceID, shopID: shopID, walk: $walk, close: { dismiss() })
                .interactiveDismissDisabled(walk != nil && walk?.stage != .summary)
        }
        .privacySensitive()
    }
}

private struct TwoHomeEntry: View {
    @ObservedObject var model: LedgerModel
    let workspaceID: UUID
    let shopID: UUID
    @Binding var walk: TwoHomeShopping?
    let close: () -> Void
    @Environment(\.shoppingListAuthorization) private var authorize
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var household: HouseholdModel
    @State private var second: UUID?
    @State private var names: [UUID: String] = [:]
    @State private var empty = false
    @State private var ending = false
    @State private var reviewing: UUID?
    var pantry = ShoppingDinnerPantry()

    private var available: Bool {
        authorize() && !household.guardianChildOnly && !model.isRecoveredCopy &&
            model.sourceWorkspaceID == workspaceID && model.shop?.id == shopID &&
            !model.saving && !model.hasPendingSave && !model.hasPendingPantryProjection &&
            pickup.canEditPrivateShoppingList(shopID)
    }

    var body: some View {
        Group {
            if available, let first = model.shop {
                if let walk {
                    if walk.isCurrent(workspaceID: model.sourceWorkspaceID, revision: model.revision, selected: first.id),
                       walk.homes.allSatisfy({ pickup.canEditPrivateShoppingList($0.id) }) {
                        if let owner = reviewing {
                            if let checklist = currentChecklist(for: owner) {
                                TwoHomeChecklistReview(checklist: checklist, refresh: { currentChecklist(for: owner) },
                                                       finish: { reviewing = nil })
                                    .id(owner)
                            } else { unavailable }
                        } else {
                            TwoHomeWalkView(walk: walk, close: close, review: { reviewing = $0 })
                        }
                    } else { unavailable }
                } else { setup(first) }
            } else { unavailable }
        }
        .navigationTitle(twoHomeText("Shop for two homes"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(ledgerText("Close")) {
                    if let walk, !walk.picked.isEmpty, walk.stage != .summary { ending = true }
                    else { close() }
                }
            }
        }
        .confirmationDialog(twoHomeText("Clear this walk and its prices?"), isPresented: $ending, titleVisibility: .visible) {
            Button(twoHomeText("End walk"), role: .destructive, action: close)
            Button(ledgerText("Cancel"), role: .cancel) {}
        }
    }

    private func currentChecklist(for owner: UUID) -> TwoHomeShopping.Checklist? {
        guard reviewing == owner, available, let walk,
              walk.homes.allSatisfy({ pickup.canEditPrivateShoppingList($0.id) }) else { return nil }
        return walk.checklist(for: owner, in: model.workspace, workspaceID: model.sourceWorkspaceID,
                              revision: model.revision, adultAuthorized: authorize() && !household.guardianChildOnly)
    }

    private var unavailable: some View {
        ContentUnavailableView(twoHomeText("Reopen both lists to start a new walk."), systemImage: "lock")
    }

    private func setup(_ first: ShoppingLedger) -> some View {
        let options = model.workspace.shops.filter { $0.id != shopID && pickup.canEditPrivateShoppingList($0.id) }
        return WorkingForm {
            ShopHeading(twoHomeText("One trip, two bags"),
                detail: twoHomeText("Shop the items left at each list’s current stop. Each bag gets its own total."),
                pose: .basket)
            if options.isEmpty {
                Text(twoHomeText("Open the list menu in Shop and create a second list. Add groceries for that home, then come back here."))
            } else {
                Section(twoHomeText("First bag")) {
                    Text(verbatim: privateListLabel(first, among: model.workspace.shops)).font(.headline)
                    ownerField(first)
                }
                Section(twoHomeText("Second bag")) {
                    Picker(twoHomeText("List"), selection: $second) {
                        Text(twoHomeText("Choose a list")).tag(UUID?.none)
                        ForEach(options, id: \.id) { shop in
                            Text(verbatim: privateListLabel(shop, among: model.workspace.shops)).tag(Optional(shop.id))
                        }
                    }.accessibilityIdentifier("twoHomes.second")
                    if let other = options.first(where: { $0.id == second }) { ownerField(other) }
                }
                Section {
                    if empty {
                        Text(twoHomeText("Both lists need items left to pick at this stop. Check the lists or choose another one."))
                            .foregroundStyle(Theme.error)
                    }
                    Button(twoHomeText("Start aisle walk")) {
                        guard available, let second, pickup.canEditPrivateShoppingList(second) else { return }
                        let status = pantry.status(in: first, ledger: model)
                        var review = [shopID: status.pendingIDs]
                        for journey in pickup.journeys where journey.id == shopID || journey.id == second {
                            review[journey.id, default: []].formUnion(journey.cookPurchaseOmissions)
                        }
                        walk = TwoHomeShopping(workspace: model.workspace, workspaceID: workspaceID,
                            revision: model.revision, first: shopID, second: second, names: names,
                            coveredOnFirst: status.covered, review: review)
                        empty = walk == nil
                    }.buttonStyle(PrimaryAction()).disabled(second == nil)
                    .accessibilityIdentifier("twoHomes.start")
                } footer: {
                    Text(twoHomeText("Closing this walk clears your picks and prices. Your lists and Reminders stay unchanged."))
                }
            }
        }.onChange(of: second) { _, _ in empty = false }
    }

    private func ownerField(_ shop: ShoppingLedger) -> some View {
        TextField(twoHomeText("Name on bag (optional)"), text: Binding(
            get: { names[shop.id] ?? "" },
            set: { names[shop.id] = String($0.prefix(48)) }
        )).textFieldStyle(WorkingInputStyle()).submitLabel(.done)
    }
}

private struct TwoHomeWalkView: View {
    let walk: TwoHomeShopping
    let close: () -> Void
    let review: (UUID) -> Void
    @FocusState private var editing: TwoHomeShopping.Row.ID?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        let inset = !typeSize.isAccessibilitySize && height != .compact
        JournalList(sectionSpacing: 12) {
            if walk.stage == .picking {
                ForEach(walk.aisles) { aisle in
                    Section(aisle.id.isEmpty ? ledgerText("No aisle assigned") : aisle.id) {
                        ForEach(aisle.rows) { row in pick(row) }
                    }
                }
            } else {
                if walk.stage == .checking {
                    ShopHeading(twoHomeText("Check each bag"),
                        detail: twoHomeText("Tick each item as you put it in the right bag."), pose: .basket)
                } else {
                    ShopHeading(twoHomeText("Bags checked"),
                        detail: twoHomeText("These totals include only prices you entered on this walk."), pose: .checked)
                }
                ForEach(walk.homes) { home in
                    homeSection(home, summary: walk.summary(for: home))
                }
            }
            if !inset { controls }
        }
        .id(walk.stage)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if inset && editing == nil { controls.padding(.horizontal).padding(.vertical, 8).background(.bar) }
        }
        .keyboardDoneAction(visible: editing != nil, title: ledgerText("Done"), identifier: "twoHomes.keyboardDone") {
            editing = nil
        }
    }

    private var controls: some View {
        VStack(spacing: 6) {
            if walk.stage == .picking {
                if !walk.pending.isEmpty {
                    Text(twoHomeFormat("Review pantry items · %lld left", Int64(walk.pending.count)))
                        .font(.subheadline.weight(.medium)).foregroundStyle(Theme.warning)
                }
                if !walk.invalid.isEmpty {
                    Text(twoHomeText("Correct or clear the highlighted prices.")).foregroundStyle(Theme.error)
                }
                Button(twoHomeFormat("Check bags · %lld picked", Int64(walk.picked.count))) { walk.advance() }
                    .buttonStyle(PrimaryAction()).disabled(!walk.canAdvance)
                    .accessibilityIdentifier("twoHomes.check")
            } else {
                Button(walk.stage == .checking ? twoHomeText("Back to aisles") : twoHomeText("Review bags")) {
                    walk.back()
                }.buttonStyle(.borderless).frame(minHeight: 44)
                if walk.stage == .checking {
                    Button(twoHomeFormat("See totals · %lld of %lld checked", Int64(walk.checked.count), Int64(walk.picked.count))) {
                        walk.advance()
                    }.buttonStyle(PrimaryAction()).disabled(!walk.canAdvance)
                    .accessibilityIdentifier("twoHomes.summary")
                } else {
                    Button(twoHomeText("End walk"), action: close).buttonStyle(PrimaryAction())
                }
            }
        }
    }

    private func owner(_ home: TwoHomeShopping.Home) -> some View {
        Label(home.label, systemImage: home.number == 1 ? "1.circle.fill" : "2.square.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(home.number == 1 ? Theme.onSelection : Theme.ink)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(home.number == 1 ? Theme.selection : Theme.canvas, in: RoundedRectangle(cornerRadius: 9))
            .textCase(nil)
    }

    private func pick(_ row: TwoHomeShopping.Row) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            checkRow(row)
            if walk.reviewItems.contains(row.id), !walk.picked.contains(row.id) {
                let skipped = walk.skipped.contains(row.id)
                if !skipped {
                    Text(twoHomeText("An earlier meal or pantry check may cover this item. Check the amount, then pick it or skip it."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
                Button(twoHomeText(skipped ? "Undo skip" : "Skip this time")) { walk.toggleSkip(row.id) }
                    .buttonStyle(.borderless).frame(minHeight: 44)
                    .accessibilityValue([row.home.label, row.grocery.name].joined(separator: ", "))
            }
            if walk.picked.contains(row.id) {
                let title = twoHomeFormat("Line total (%@)", row.home.currency.rawValue)
                Text(verbatim: title).font(.footnote.weight(.medium)).foregroundStyle(Theme.secondary)
                TextField(shoppingText("Price unknown"), text: Binding(
                    get: { walk.amounts[row.id] ?? "" },
                    set: { walk.setPrice($0, for: row.id) }
                )).keyboardType(.decimalPad).focused($editing, equals: row.id)
                .textFieldStyle(WorkingInputStyle())
                .accessibilityLabel([row.home.label, row.grocery.name, title].joined(separator: ", "))
                if walk.invalid.contains(row.id) {
                    Text(twoHomeText("Enter a price like 3.50 or leave it blank.")).font(.footnote).foregroundStyle(Theme.error)
                }
            }
        }
    }

    private func checkRow(_ row: TwoHomeShopping.Row) -> some View {
        let checked = walk.stage == .picking ? walk.picked.contains(row.id) : walk.checked.contains(row.id)
        return Button {
            editing = nil
            walk.toggle(row.id)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.title2).foregroundStyle(checked ? Theme.action : Theme.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    owner(row.home)
                    grocery(row)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .multilineTextAlignment(.leading)
        .accessibilityAddTraits(checked ? .isSelected : [])
        .accessibilityIdentifier("twoHomes.\(walk.stage).\(row.home.number).\(row.grocery.id)")
    }

    private func grocery(_ row: TwoHomeShopping.Row) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: row.grocery.text(includePack: true)).font(.headline).foregroundStyle(Theme.ink)
            if let rule = row.exclusions { Text(verbatim: rule).font(.subheadline).foregroundStyle(Theme.secondary) }
            if walk.stage != .picking, walk.picked.contains(row.id) {
                Text(verbatim: walk.prices[row.id].map { moneyText($0) } ?? shoppingText("Price unknown"))
                    .monospacedDigit()
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func homeSection(_ home: TwoHomeShopping.Home, summary: TwoHomeShopping.Summary) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                if let total = summary.subtotal {
                    Text(verbatim: twoHomeFormat("Subtotal · %@", moneyText(total)))
                        .marketJournalTitle(.title2).monospacedDigit()
                }
                Text(twoHomeFormat("Picked %lld · Missing prices %lld", Int64(summary.picked.count), Int64(summary.unpriced)))
                    .font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary)
            }
            ForEach(summary.picked) { row in
                if walk.stage == .checking { checkRow(row) }
                else { grocery(row) }
            }
            if walk.stage == .summary, !summary.picked.isEmpty {
                Button { review(home.id) } label: {
                    ShopActionLabel(twoHomeText("Review packed checklist"), detail: home.label, systemImage: "checklist")
                }.accessibilityIdentifier("twoHomes.review.\(home.number)")
            }
            if !summary.missed.isEmpty {
                DisclosureGroup(twoHomeFormat("Not picked · %lld", Int64(summary.missed.count))) {
                    ForEach(summary.missed) { row in grocery(row) }
                }
            }
        } header: { owner(home) }
    }
}

private struct TwoHomeChecklistReview: View {
    let checklist: TwoHomeShopping.Checklist
    let refresh: () -> TwoHomeShopping.Checklist?
    let finish: () -> Void
    @State private var omitted = Set<TwoHomeShopping.Row.ID>()
    @State private var copied = false
    @State private var changed = false

    var body: some View {
        let selection = Set(checklist.items.map(\.id)).subtracting(omitted)
        WorkingForm {
            Button(action: finish) {
                Label(twoHomeText("Back to both bags"), systemImage: "chevron.backward")
            }
            ShopHeading(checklist.bag, detail: twoHomeFormat("Source list · %@", checklist.source), pose: .checked)
            Section {
                ForEach(checklist.items) { item in
                    Toggle(isOn: Binding(get: { !omitted.contains(item.id) }, set: { include in
                        if include { omitted.remove(item.id) } else { omitted.insert(item.id) }
                        copied = false
                    })) { Text(verbatim: item.text) }
                    .toggleStyle(LabeledRowToggleStyle())
                }
            } header: {
                Text(twoHomeText("Choose packed items to copy"))
            } footer: {
                Text(twoHomeText("Use the copy to check off items on the original list yourself. This leaves your lists and Apple Reminders unchanged."))
            }
            if let preview = checklist.text(for: selection) {
                Section {
                    Text(verbatim: preview)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .shopPaper()
                    if changed {
                        Text(twoHomeText("Reopen both lists to start a new walk.")).foregroundStyle(Theme.error)
                    } else if copied {
                        Label(twoHomeText("Copied on this iPhone for five minutes."), systemImage: "checkmark.circle")
                            .accessibilityAddTraits(.updatesFrequently)
                    } else {
                        Button(twoHomeText("Copy this checklist")) {
                            guard let fresh = refresh(), fresh == checklist,
                                  selection == Set(fresh.items.map(\.id)).subtracting(omitted),
                                  fresh.text(for: selection) == preview else {
                                changed = true
                                return
                            }
                            UIPasteboard.general.setItems([["public.utf8-plain-text": preview]],
                                options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
                            copied = true
                        }.buttonStyle(PrimaryAction())
                        .accessibilityIdentifier("twoHomes.copy.\(checklist.number)")
                    }
                } header: { Text(twoHomeText("Clipboard preview")) }
            }
            Button(twoHomeText("Back to both bags"), action: finish)
        }.privacySensitive()
    }
}
