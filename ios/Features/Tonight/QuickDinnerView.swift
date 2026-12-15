import CoreDomain
import SwiftUI

func quickDinnerText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "QuickDinner")
}

struct QuickDinnerLabel: View {
    var body: some View {
        Label(quickDinnerText("15 minutes, no shopping"), systemImage: "timer")
            .font(.headline).foregroundStyle(Theme.action)
            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }
}

struct QuickDinnerButton: View {
    var body: some View {
        NavigationLink { TonightEntry(quickDinner: true) } label: { QuickDinnerLabel() }
            .accessibilityIdentifier("tonight.quickDinner")
    }
}

struct QuickDinnerView: View {
    typealias Option = TonightMealModel.QuickDinner
    @ObservedObject var model: TonightMealModel
    let current: () -> Bool
    let refresh: () async -> Void
    let recount: (InventoryLot, MealIngredient, TonightMealModel.PantryIdea) -> Void
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var membership: MembershipCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var starting = false
    @State private var message: String?
    @State private var cooking: Option?

    private var paid: Bool { membership.model?.hasPaidAccess == true }
    private var options: [Option] { model.quickDinners(hasPaidTools: paid) }

    var body: some View {
        JournalList(sectionSpacing: 14) {
            if let message {
                Text(verbatim: message).foregroundStyle(Theme.warning)
            }
            if starting || model.busy {
                ProgressView(tonightText("Refreshing recipes and pantry…"))
            } else if current() {
                let choices = options
                if choices.isEmpty {
                    DinnerBanner(quickDinnerText("No 15-minute dinner confirmed"),
                        detail: quickDinnerText("Check amounts and food matches in “What can I make?”"), pose: .search)
                        .listRowInsets(EdgeInsets())
                        .accessibilityIdentifier("quickDinner.empty")
                } else {
                    ForEach(choices) { choice in
                        dinner(choice, backup: choice.id != choices.first?.id)
                    }
                }
            } else {
                Section {
                    Text(tonightText("Recipes or pantry changed or could not be read. Refresh before reviewing a meal."))
                    Button(pantryText("Refresh pantry")) { Task { await refresh() } }
                }
            }
            Section {
                Button(quickDinnerText("Keep original dinner")) { dismiss() }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("quickDinner.keep")
            } footer: {
                Text(quickDinnerText("Choose one meal. Starting it leaves your plan, list and reserved portions unchanged."))
            }
        }
        .navigationTitle(quickDinnerText("15 minutes, no shopping"))
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .navigationDestination(isPresented: Binding(get: { cooking != nil }, set: { if !$0 { cooking = nil } })) {
            if let cooking {
                ReusableDinnerCookingEntry(ledger: ledger, recipe: cooking.recipe,
                    acceptedID: acceptedID(cooking.source), bundled: cooking.source == .bundled,
                    permitted: { current() && options.contains(cooking) })
            }
        }
    }

    private func acceptedID(_ source: DinnerPlanningSource) -> UUID? {
        if case let .acceptedDinner(id) = source { return id }
        return nil
    }

    private func dinner(_ choice: Option, backup: Bool) -> some View {
        let ready = choice.action == .cook
        let title = ready ? (backup ? quickDinnerText("Backup") : quickDinnerText("Ready now")) :
            quickDinnerText("Check before cooking")
        return Section {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: choice.recipe.title).marketJournalTitle(.title2)
                MealFacts(recipe: choice.recipe)
                ForEach(choice.idea.review.ingredients) { row in
                    VStack(alignment: .leading, spacing: 3) {
                        MealIngredientLine(ingredient: row.ingredient)
                        if case let .food(_, name, reserved, _) = choice.idea.evidenceByIngredient[row.id] {
                            if name != row.ingredient.name {
                                Text(verbatim: name).font(.subheadline).foregroundStyle(Theme.secondary)
                            }
                            if reserved {
                                Text(quickDinnerText("Reserved portions excluded")).font(.caption).foregroundStyle(Theme.secondary)
                            }
                        }
                    }
                }
                ForEach(Array(choice.idea.review.eligibility.softDifferences.enumerated()), id: \.offset) { _, issue in
                    Text(tonightIssue(issue)).foregroundStyle(Theme.secondary)
                }
                action(choice)
            }
            .dinnerPaper(ready ? DinnerTint.sage : DinnerTint.honey)
            .listRowInsets(EdgeInsets())
        } header: {
            DinnerSectionTitle(title, symbol: ready ? "checkmark.circle" : "questionmark.circle")
        }
    }

    @ViewBuilder private func action(_ choice: Option) -> some View {
        switch choice.action {
        case .cook:
            Button(quickDinnerText("Start cooking")) {
                Task { await start(choice) }
            }.buttonStyle(PrimaryAction()).accessibilityIdentifier("quickDinner.start." + choice.id.uuidString)
        case let .recount(lot, ingredient):
            Button(String(format: quickDinnerText("%@ · How much do you have?"), locale: .current, ingredient.name)) {
                guard current(), options.contains(choice) else { return }
                message = nil
                recount(lot, ingredient, choice.idea)
            }.buttonStyle(PrimaryAction()).accessibilityIdentifier("quickDinner.count")
        case let .confirm(links, equipment):
            if !equipment.isEmpty {
                Label(equipment.formatted(.list(type: .and)), systemImage: "checklist")
            }
            let confirm = equipment.isEmpty ? pantryMealText("Confirm these food matches") :
                (links.isEmpty ? quickDinnerText("I have this equipment") : quickDinnerText("Confirm food matches and equipment"))
            Button(confirm) {
                guard current() else { return }
                do {
                    try model.confirmQuickDinner(choice, hasPaidTools: paid)
                    message = options.contains { $0.id == choice.id } ? nil :
                        quickDinnerText("This dinner still needs more food or another check.")
                } catch { message = tonightText("Refresh before reviewing this match.") }
            }.buttonStyle(PrimaryAction()).accessibilityIdentifier("quickDinner.confirm." + choice.id.uuidString)
        }
    }

    @MainActor private func start(_ choice: Option) async {
        guard !starting, current(), let original = model.input else { return }
        starting = true
        defer { starting = false }
        message = nil
        await refresh()
        guard current(), model.canStartQuickDinner(choice, from: original, hasPaidTools: paid) else {
            message = tonightText("The recipe, preferences, pantry or destination changed. Review the current information again.")
            return
        }
        cooking = choice
    }
}
