import CoreDomain
import SwiftUI

private func recheckText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "PantryRecheck")
}

private func recheckFormat(_ key: String, _ values: CVarArg...) -> String {
    String(format: recheckText(key), locale: .current, arguments: values)
}

struct PantryRecheckLink: View {
    @ObservedObject var model: PantryModel

    var body: some View {
        NavigationLink {
            PantryRecheckView(model: model)
        } label: {
            PantryRouteLabel(recheckText("Quick pantry check"),
                             detail: recheckText("Check up to five items before your next meal or shop."),
                             systemImage: "checklist")
        }
        .disabled(!model.canEdit)
        .accessibilityIdentifier("pantry.recheck")
    }
}

private struct PantryRecheckView: View {
    @ObservedObject var model: PantryModel
    @ObservedObject private var store = PantryDigestStore.shared
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.pantryDigestAccess) private var digest
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var session: PantryRecheckSession?
    @State private var saving = false
    @State private var outcome: PantryRecheckSession.Outcome?
    @AccessibilityFocusState private var headingFocused: Bool

    var body: some View {
        JournalList {
            if saving {
                ProgressView(recheckText("Saving checks…"))
            } else if let session, scene == .active, session.isOwned(by: model, digest: digest) {
                if let outcome {
                    receipt(outcome, session)
                } else if !session.isCurrent(model: model, ledger: ledger, pickup: pickup) {
                    refresh
                } else if session.check.items.isEmpty {
                    PantryJournalHeading(title: recheckText("Nothing to check today"), saved: true)
                    Text(recheckText("New counts and recent sightings stay off this list. Check again when a count is older or a check date is due."))
                        .foregroundStyle(Theme.secondary)
                    done
                } else if let item = session.check.current {
                    question(item, session)
                } else {
                    review(session)
                }
            } else if model.pending != nil {
                Text(recheckText("Check the pending save in My Pantry before trying again."))
                done
            } else {
                refresh
            }
        }
        .id(session?.check.answers.count)
        .navigationTitle(recheckText("Quick pantry check"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(saving)
        .interactiveDismissDisabled(saving)
        .privacySensitive()
        .onAppear { if session == nil { start() } }
        .onChange(of: session?.check.answers.count) { _, _ in headingFocused = true }
    }

    private func start() {
        guard let digest, scene == .active else { return }
        outcome = nil
        session = try? PantryRecheckSession(model: model, access: digest, ledger: ledger, pickup: pickup,
                                             household: household, store: store)
    }

    @ViewBuilder private var refresh: some View {
        Text(recheckText("The pantry or list changed. Start a fresh check."))
        Button(recheckText("Start again")) { start() }
            .disabled(!model.canEdit || scene != .active || digest?.authorized() != true)
        done
    }

    private var done: some View {
        Button(pantryText("Done")) { dismiss() }
            .buttonStyle(PrimaryAction(journal: true))
            .accessibilityIdentifier("pantry.recheck.done")
    }

    private func question(_ item: PantryRecheck.Item, _ opened: PantryRecheckSession) -> some View {
        let lot = item.lot
        let index = opened.check.answers.count + 1
        let count = opened.check.items.count
        return Section {
            VStack(alignment: .leading, spacing: 12) {
                Text(recheckFormat("Item %1$@ of %2$@", index.formatted(), count.formatted()))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                ProgressView(value: Double(index), total: Double(count)).accessibilityHidden(true)
                Text(verbatim: lot.name).marketJournalTitle().fixedSize(horizontal: false, vertical: true)
                Label(pantryPlacePath(lot.location, lot.namedPlace), systemImage: lot.location.batchSymbol)
                    .font(.headline)
                if item.reason != .unknown || lot.count != .unknown {
                    Text(reason(item.reason)).foregroundStyle(Theme.secondary)
                }
                Divider()
                Text(pantryBatchCount(lot.count, estimate: lot.countWording))
                    .font(.title3.weight(.semibold)).monospacedDigit()
                Text(recheckFormat("Last checked on %@", item.lastSeen.formatted(date: .abbreviated, time: .omitted)))
                Text(pantryFormat("Batch %@", String(lot.id.uuidString.suffix(8)))).font(.footnote)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .pantryPaper()
            .accessibilityElement(children: .combine)
            .accessibilityFocused($headingFocused)

            Button { answer(.stillHere, for: item) } label: {
                Label(pantryText("Still here"), systemImage: "checkmark.circle")
            }
            .buttonStyle(PrimaryAction(journal: true))
            .accessibilityIdentifier("pantry.recheck.here")

            Button { answer(.gone, for: item) } label: {
                PantryRouteLabel(recheckText("Gone"), detail: item.canEmpty
                    ? recheckText("Mark this batch empty.")
                    : recheckText("Check this batch’s reservations before marking it empty."), systemImage: "minus.circle")
            }
            .disabled(!item.canEmpty)
            .accessibilityIdentifier("pantry.recheck.gone")

            Button { answer(.later, for: item) } label: {
                PantryRouteLabel(recheckText("Later"), systemImage: "clock")
            }
            .accessibilityIdentifier("pantry.recheck.later")
            if index > 1 { back }
        } footer: {
            Text(recheckText("Still here records a sighting and keeps the last amount. Review all answers before saving."))
        }
    }

    private func reason(_ reason: PantryRecheck.Reason) -> String {
        switch reason {
        case .conflict: recheckText("Earlier counts disagree.")
        case .checkDate: recheckText("Your check date is here.")
        case .unknown: recheckText("There’s no confirmed amount for this batch.")
        case .older: recheckText("It’s been at least a week since the last check.")
        }
    }

    private func answer(_ answer: PantryRecheck.Answer, for item: PantryRecheck.Item) {
        guard session?.check.current?.id == item.id, let snapshot = model.snapshot else { return }
        session?.answer(answer, lots: snapshot.lots)
    }

    private var back: some View {
        Button { session?.back() } label: {
            Label(recheckText("Previous item"), systemImage: "chevron.backward")
                .frame(minHeight: 44)
        }
        .accessibilityIdentifier("pantry.recheck.back")
    }

    @ViewBuilder private func review(_ opened: PantryRecheckSession) -> some View {
        let additions = opened.results.filter { $0.shopping == .add }
        let allLater = opened.results.allSatisfy { $0.answer == .later }
        Section {
            PantryJournalHeading(title: recheckText("Review your checks"))
                .accessibilityFocused($headingFocused)
            ForEach(opened.results) { row in
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: row.name).marketJournalTitle(.title3)
                    let lot = row.item.lot
                    Text(pantryPlacePath(lot.location, lot.namedPlace) + " · " + pantryFormat("Batch %@", String(row.id.uuidString.suffix(8))))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                    switch row.answer {
                    case .stillHere: Label(recheckText("Still here · Keep the last amount"), systemImage: "checkmark.circle")
                    case .gone:
                        Label(recheckFormat("%@ → Empty", pantryBatchCount(lot.count, estimate: lot.countWording)),
                              systemImage: "minus.circle")
                    case .later: Label(recheckText("Later · No change"), systemImage: "clock")
                    }
                    if let summary = shoppingSummary(row.shopping) {
                        Text(summary).font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
        Section {
            if !additions.isEmpty, let title = opened.destination {
                Text(recheckFormat("Add to %@", title)).marketJournalTitle(.title3)
                ForEach(additions) { row in
                    Toggle(isOn: Binding(get: { session?.selected.contains(row.id) == true }, set: { add in
                        if add { session?.selected.insert(row.id) }
                        else { session?.selected.remove(row.id) }
                    })) {
                        Text(verbatim: row.name)
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("pantry.recheck.add.\(row.id)")
                }
                Text(recheckText("Only selected names will be added. Choose quantities in Shop.")).font(.footnote)
            }
            if opened.selected.isEmpty { Text(recheckText("No shopping list changes.")) }
        } header: {
            Text(ledgerText("Shopping list")).marketJournalTitle(.title3)
        }
        Section {
            back
            if allLater { done }
            else {
                Button(recheckText(opened.selected.isEmpty ? "Save checks" : "Save checks and add selected items")) {
                    guard !saving else { return }
                    saving = true
                    Task {
                        outcome = await opened.save(model: model, ledger: ledger, pickup: pickup, household: household)
                        saving = false
                        headingFocused = true
                    }
                }
                .buttonStyle(PrimaryAction(journal: true))
                .accessibilityIdentifier("pantry.recheck.save")
            }
        }
    }

    private func shoppingSummary(_ effect: PantryRecheck.Shopping) -> String? {
        switch effect {
        case .add, .unchanged: nil
        case .onList: recheckText("Already on an open list. Keep it there.")
        case .request: recheckText("There’s already a household request.")
        case .otherBatch: recheckText("Another batch may still be at home.")
        case .chooseShop: recheckText("Choose an editable list in Shop to add this item.")
        }
    }

    @ViewBuilder private func receipt(_ result: PantryRecheckSession.Outcome, _ opened: PantryRecheckSession) -> some View {
        switch result {
        case .saved, .added:
            PantryJournalHeading(title: recheckText("Checks saved"), saved: true)
                .accessibilityFocused($headingFocused)
            if result == .added, let title = opened.destination {
                Text(recheckFormat("Added to %@", title)).marketJournalTitle(.title3)
                ForEach(opened.results.filter { opened.selected.contains($0.id) }) { row in
                    Label(row.name, systemImage: "basket")
                }
            } else {
                Text(recheckText("No shopping list changes."))
            }
            done
        case .stockUnconfirmed:
            Text(recheckText("Check the pending save in My Pantry before trying again."))
            done
        case .stockOnly:
            Text(recheckText("Empty batches were saved. Check sightings again in My Pantry. Your shopping list is unchanged."))
            done
        case .listUnconfirmed:
            Text(recheckText("Pantry checks saved. Review the list in Shop before adding anything again."))
            done
        case .changed: refresh
        }
    }
}
