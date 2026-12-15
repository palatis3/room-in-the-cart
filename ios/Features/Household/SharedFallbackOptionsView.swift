import CoreDomain
import HouseholdClient
import SwiftUI

struct SharedFallbackOptionsView: View {
    @ObservedObject var model: SharedFallbackModel
    @ObservedObject var shop: HouseholdShopModel
    @ObservedObject var household: HouseholdModel
    let page: SharedRecoveryPage
    let library: SharedFallbackLibrary
    let target: SharedRecoveryMeal
    let completed: (Bool) -> Void
    @State private var candidates: [CandidateReviewEditor]
    @State private var trip = FallbackTripDraft()
    @State private var message: String?
    @State private var decision: Decision?
    @State private var preparing = false
    @State private var hasCompared = false
    @Environment(\.scenePhase) private var scene
    @FocusState private var editing: Bool

    private struct Decision: Identifiable {
        var id: UUID { preview.previewId }
        let option: SharedFallbackOptions.Option
        let preview: SharedRecoveryPreview
    }

    init(model: SharedFallbackModel, shop: HouseholdShopModel, household: HouseholdModel, page: SharedRecoveryPage,
         library: SharedFallbackLibrary, target: SharedRecoveryMeal, completed: @escaping (Bool) -> Void) {
        self.model = model; self.shop = shop; self.household = household; self.page = page
        self.library = library; self.target = target; self.completed = completed
        _candidates = State(initialValue: library.candidates.map(CandidateReviewEditor.init))
    }

    private var currency: Currency? { shop.shop.flatMap { Currency(rawValue: $0.quote.currency) } }

    private var live: Bool {
        scene == .active && model.canSuggest && model.library == library &&
        showsReviewedRecovery(page, model: shop, household: household) && shop.pending == nil
    }

    var body: some View {
        WorkingForm {
            if live, let currency {
                Section {
                    HistoryPanel(target.title, detail: sharedMealScheduleText(target.day),
                                 pose: trip.include ? .basket : .cook, tint: DinnerTint.honey,
                                 acknowledgement: trip.include ? 1 : 0)
                        .privacySensitive()
                    Text(fallbackText("Select recipes, then check the food and time for each. Comparing won’t change this meal."))
                    LabeledContent(ht("Portions"), value: target.portions.formatted())
                    if !target.exclusions.isEmpty { LabeledContent(ht("Meal exclusions"), value: target.exclusions.joined(separator: ", ")) }
                    LabeledContent(sharedRecoveryText("Meal deadline"), value: deadline)
                }
                Section {
                    Toggle(fallbackText("Compare a top-up trip"), isOn: $trip.include).accessibilityIdentifier("fallback.trip.include")
                    if trip.include {
                        WorkingField(fallbackText("Round-trip minutes")) {
                            TextField(fallbackText("Round-trip minutes"), text: $trip.minutes, prompt: Text("")).keyboardType(.numberPad).focused($editing)
                                .frame(minHeight: 44)
                        }
                        WorkingField(fallbackCurrencyLabel("Whole-trip spending limit (%@)", currency: currency.rawValue)) {
                            TextField(fallbackCurrencyLabel("Whole-trip spending limit (%@)", currency: currency.rawValue), text: $trip.budget, prompt: Text("")).keyboardType(.decimalPad).focused($editing)
                                .frame(minHeight: 44)
                        }
                        WorkingField(fallbackCurrencyLabel("Extra charges and travel cost (%@)", currency: currency.rawValue)) {
                            TextField(fallbackCurrencyLabel("Extra charges and travel cost (%@)", currency: currency.rawValue), text: $trip.charges, prompt: Text("")).keyboardType(.decimalPad).focused($editing)
                                .frame(minHeight: 44)
                        }
                    }
                }
                ForEach(candidates) { editor in
                    @Bindable var editor = editor
                    Section {
                        Toggle(editor.title, isOn: $editor.selected).accessibilityIdentifier("fallback.select." + editor.id.uuidString)
                        if editor.selected {
                            NavigationLink(fallbackText("Review ingredients, food and time")) {
                                SharedFallbackIngredientView(editor: editor, page: page, includeOffers: trip.include, currency: currency, edited: invalidate)
                            }.accessibilityIdentifier("fallback.food." + editor.id.uuidString)
                        }
                    }
                }
                Button(fallbackText("Compare reviewed recipes")) {
                    editing = false
                    Task { await compare() }
                }
                .buttonStyle(PrimaryAction(journal: true))
                .disabled(model.busy || preparing || !candidates.contains(where: \.selected))
                .accessibilityIdentifier("fallback.compare")
                if hasCompared, let options = model.ranking, options.target.id == target.id, options.base == page.base {
                    ranked(options)
                }
            } else { Text(sharedRecoveryText("Refresh the current meal record.")) }
            if model.busy || preparing { ProgressView() }
            if let message { Text(verbatim: message) }
            if let notice = model.notice { Text(verbatim: notice) }
        }
        .keyboardDoneAction(visible: editing, title: ht("Done"), identifier: "fallback.trip.done") { editing = false }
        .navigationTitle(fallbackText("Compare fallback recipes"))
        .onChange(of: candidates.map(\.selected)) { _, _ in invalidate() }.onChange(of: trip) { _, _ in invalidate() }
        .onChange(of: live) { _, allowed in if !allowed { invalidate() } }
        .onChange(of: model.ranking) { _, ranking in
            if let decision, ranking?.options.contains(decision.option) != true { self.decision = nil }
        }
        .sheet(item: $decision) { chosen in
            if live, let ranking = model.ranking, ranking.options.contains(chosen.option) {
                NavigationStack {
                    SharedRecoveryReview(model: shop, household: household, page: page, initial: chosen.preview,
                                         originalIntent: chosen.option.intent, fallback: chosen.option,
                                         usualMinutes: ranking.usualMinutes, assistance: model) { saved in completed(saved) }
                }
            }
        }
    }

    private var deadline: String {
        guard let instant = target.due, let zone = target.zone else { return ht("Unknown") }
        return SharedMealDeadline(at: instant, zone: zone).display(locale: .current) ?? ht("Unknown")
    }

    private func invalidate() {
        model.discardRanking()
        if hasCompared || decision != nil || message != nil {
            decision = nil
            hasCompared = false
            message = nil
        }
    }

    private func compare() async {
        guard live, !preparing else { return }
        do {
            guard let currency else { throw ClientError.configuration }
            let enteredTrip = try trip.trip(currency: currency)
            let reviews = try candidates.filter(\.selected).map { try $0.draft.review(includeOffers: enteredTrip != nil, currency: currency) }
            message = nil
            hasCompared = false
            await model.rank(reviews, trip: enteredTrip, occurrence: target.id, page: page, reviewed: library)
            hasCompared = model.ranking?.target.id == target.id
        } catch { message = fallbackText("Review the minutes, pack quantities, prices and available budget.") }
    }

    private func choose(_ option: SharedFallbackOptions.Option, reviewed ranking: SharedFallbackOptions) async {
        guard live, hasCompared, !preparing, !model.busy, model.ranking == ranking else { return }
        preparing = true
        defer { preparing = false }
        do {
            let preview = try await shop.previewMealRecovery(option.intent, reviewed: page)
            guard live, model.ranking == ranking else { return }
            decision = .init(option: option, preview: preview)
        } catch ClientError.service(status: 403, code: "membership_inactive", correlationID: _, retryAfter: _) {
            if model.ranking == ranking { model.endAssistance() }
        } catch { message = shop.notice ?? sharedRecoveryText("Reconnect and preview the current meal again.") }
    }

    @ViewBuilder private func ranked(_ result: SharedFallbackOptions) -> some View {
        if result.options.isEmpty { Text(fallbackText("No reviewed recipe meets all requirements. The current meal and deadline remain open.")) }
        if let usual = result.usualMinutes {
            LabeledContent(fallbackText("Usual accepted option (minutes)"), value: usual.formatted())
        }
        ForEach(result.options) { option in
            Section {
                Text(option.kind == "topUp" ? fallbackText("Another trip needed") : fallbackText("Uses food on hand"))
                    .font(.headline).foregroundStyle(option.kind == "topUp" ? Theme.warning : Theme.action)
                SharedFallbackOptionFacts(option: option, usualMinutes: result.usualMinutes)
                if option.repeatRequired { Text(fallbackText("Repeating this meal requires agreement.")) }
                Button(fallbackText("Review this replacement")) { Task { await choose(option, reviewed: result) } }
                    .disabled(model.busy || preparing).accessibilityIdentifier("fallback.choose." + option.id.uuidString)
            } header: {
                HistoryHeading(option.title, symbol: option.kind == "topUp" ? "basket" : "cabinet")
            }
        }
        ForEach(result.conditional, id: \.candidateId) { row in
            if let candidate = library.candidates.first(where: { $0.id == row.candidateId && $0.revision == row.revision }) {
                Section {
                    Text(fallbackReason(row.reason)).fontWeight(.medium).foregroundStyle(Theme.warning)
                    if let minutes = row.minutes { LabeledContent(fallbackText("Minutes needed"), value: minutes.formatted()) }
                    if let minutes = row.availableMinutes { LabeledContent(fallbackText("Minutes available"), value: minutes.formatted()) }
                    if let packs = row.requiredPacks { LabeledContent(fallbackText("Packs required"), value: packs.formatted()) }
                    if let packs = row.availablePacks { LabeledContent(fallbackText("Packs available"), value: packs.formatted()) }
                    if let currency = row.currency {
                        if let amount = row.extraCashMinor { LabeledContent(fallbackText("Whole-trip extra cash"), value: fallbackCash(amount, currency)) }
                        if let limit = row.budgetMinor { LabeledContent(fallbackCurrencyLabel("Whole-trip spending limit (%@)", currency: currency), value: fallbackCash(limit, currency)) }
                    }
                } header: {
                    HistoryHeading(candidate.recipe.title, symbol: "exclamationmark.triangle")
                }
            }
        }
    }
}

struct SharedFallbackOptionFacts: View {
    let option: SharedFallbackOptions.Option
    let usualMinutes: Int?

    var body: some View {
        LabeledContent(fallbackText("Total minutes including travel"), value: option.minutes.formatted())
        if let usualMinutes {
            let difference = option.minutes - usualMinutes
            if difference == 0 {
                Text(fallbackText("Same time as the usual fallback"))
            } else if difference > 0 {
                LabeledContent(fallbackText("Minutes longer than usual"), value: difference.formatted())
            } else {
                LabeledContent(fallbackText("Minutes quicker than usual"), value: (-difference).formatted())
            }
        } else {
            Text(fallbackText("Usual fallback time unavailable")).font(.subheadline)
        }
        if option.kind == "topUp", let currency = option.currency {
            ForEach(option.buys, id: \.ingredientId) { buy in
                LabeledContent(buy.label, value: fallbackText("Packs required") + " " + buy.packs.formatted() + " · " + fallbackCash(buy.subtotalMinor, currency))
            }
            LabeledContent(fallbackCurrencyLabel("Extra charges and travel cost (%@)", currency: currency),
                           value: fallbackCash(option.extraCashMinor - option.merchandiseMinor, currency))
            LabeledContent(fallbackText("Whole-trip extra cash"), value: fallbackCash(option.extraCashMinor, currency))
        }
    }

}

func fallbackCurrencyLabel(_ key: String, currency: String) -> String {
    String(format: fallbackText(key), locale: .current, currency)
}

private func fallbackCash(_ cents: Int, _ currency: String) -> String {
    (Decimal(cents) / 100).formatted(.currency(code: currency))
}

private func fallbackReason(_ reason: String) -> String {
    switch reason {
    case "timingUnknown": fallbackText("The meal deadline or the remaining preparation time is unknown.")
    case "topUpUnreviewed": fallbackText("A needed ingredient has no reviewed top-up offer.")
    case "deadlineExceeded": fallbackText("Preparation and travel would miss the saved meal deadline.")
    case "leadStepUnconfirmed": fallbackText("An advance preparation step still needs confirmation.")
    case "exclusionConflict": fallbackText("A reviewed food conflicts with a recorded exclusion.")
    case "insufficientPacks": fallbackText("Too few packs are available for this recipe.")
    case "overBudget": fallbackText("The top-up exceeds the entered spending limit.")
    case "protectedCommitment": fallbackText("This option would use food committed to another meal.")
    default: fallbackText("The confirmed food does not cover the reviewed portions.")
    }
}
