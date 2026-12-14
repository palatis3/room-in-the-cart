import CoreDomain
import SwiftUI

/// Keep the actor and list that supplied a tappable row. A change of account
/// must never turn a displayed date into an edit in a different kitchen.
struct DinnerHomeRoute: Hashable {
    enum Action: Hashable {
        case planned(UUID), cooked(UUID), manual, add(MealDay), week(MealDay?)
    }
    let origin: DinnerFeatureModel.ChosenMealsOrigin
    let action: Action
    var isWeek: Bool {
        if case .week = action { return true }
        return false
    }
    func hash(into hasher: inout Hasher) { hasher.combine(action) }
}

struct DinnerDayMark: View {
    let title: String
    var body: some View {
        Text(verbatim: title)
            .font(.subheadline.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(Theme.onSelection)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Theme.selection, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Only the checked, recovered projection can supply meal names. The calendar
/// still owns notes, protected food and days with more than one possible route.
struct DinnerHomeNight {
    let day: MealDay
    let meals: [DinnerCurrentMeal]
    let cooked: [InventoryReservation]
    let away: Bool
    let hasOtherPlans: Bool

    init(day: DinnerMealWeek.Day, current: DinnerCurrentMeals) {
        self.day = day.day
        let all = current.on(day.day)
        meals = all.filter { meal in
            guard !meal.isHidden else { return false }
            if case .original(let original) = meal { return original.carryover == nil }
            return true
        }
        cooked = current.cooked(on: day.day)
        away = day.notes.contains { $0.kind == .away }
        hasOtherPlans = !day.protectedContributionIDs.isEmpty || !day.notes.isEmpty || all.count != meals.count
    }

    func action(canPlan: Bool) -> DinnerHomeRoute.Action {
        if away || hasOtherPlans || meals.count + cooked.count > 1 { return .week(day) }
        if let meal = meals.first { return .planned(meal.id) }
        if let portions = cooked.first { return .cooked(portions.id) }
        return canPlan ? .add(day) : .week(day)
    }

    @MainActor static func schedule(at date: Date, shop: ShoppingLedger, model: DinnerFeatureModel,
                                    pickup: PickupModel) -> [DinnerHomeNight]? {
        guard model.shop?.id == shop.id, model.accessAvailable,
              let today = try? MealDay(date: date, timeZoneIdentifier: shop.basis.timeZoneIdentifier),
              let current = try? model.currentMeals(pickup: pickup),
              let week = try? model.week(start: today) else { return nil }
        return week.days.prefix(3).map { DinnerHomeNight(day: $0, current: current) }
    }
}

struct DinnerHomeTonight: View {
    @ObservedObject var model: DinnerFeatureModel
    let shop: ShoppingLedger
    let open: (DinnerHomeRoute) -> Void
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.locale) private var locale

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            if let origin = model.chosenMealsOrigin,
               let night = DinnerHomeNight.schedule(at: timeline.date, shop: shop, model: model, pickup: pickup)?.first {
                VStack(alignment: .leading, spacing: 12) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            dateMark(night.day).fixedSize()
                            Spacer(minLength: 0)
                            listName.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 6) { dateMark(night.day); listName }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if night.away {
                        Text(dinnerText("Night away")).marketJournalTitle(.largeTitle)
                    } else {
                        ForEach(night.meals) { meal in
                            mealButton(meal, day: night.day, single: night.meals.count == 1 && night.cooked.isEmpty, origin: origin)
                        }
                        ForEach(night.cooked) { claim in
                            Button { open(DinnerHomeRoute(origin: origin, action: .cooked(claim.id))) } label: {
                                HStack {
                                    DinnerCookedPortionsLabel(claim: claim)
                                    Spacer()
                                    arrow
                                }.frame(minHeight: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .accessibilityHint(DinnerWeekDate.label(night.day, locale: locale))
                        }
                        if night.meals.isEmpty && night.cooked.isEmpty {
                            Text(dinnerText(night.hasOtherPlans ? "Check tonight’s plans" : "No dinner planned"))
                                .marketJournalTitle(.largeTitle)
                            if !night.hasOtherPlans && model.phaseProvider(shop.id) == .draft {
                                Text(dinnerText("Choose a night and review what to buy."))
                                    .foregroundStyle(Theme.secondary)
                            }
                        }
                    }
                    if night.away || night.hasOtherPlans {
                        Button(dinnerText("See tonight in the week")) {
                            open(DinnerHomeRoute(origin: origin, action: .week(night.day)))
                        }.frame(minHeight: 44).buttonStyle(.borderless)
                    }
                    manualButton(origin, primary: night.meals.isEmpty && night.cooked.isEmpty && !night.away && !night.hasOtherPlans)
                }
                .multilineTextAlignment(.leading)
                .dinnerPaper(night.meals.isEmpty && night.cooked.isEmpty ? DinnerTint.honey : DinnerTint.sage)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text(currentDinnerText("Current dinners could not be verified. Reopen the same pickup and review its saved changes."))
                    if let origin = model.chosenMealsOrigin {
                        manualButton(origin, primary: false)
                    }
                }.padding(16)
            }
        }
    }

    @ViewBuilder private func manualButton(_ origin: DinnerFeatureModel.ChosenMealsOrigin, primary: Bool) -> some View {
        let draft = model.phaseProvider(shop.id) == .draft
        let title = draft ? dinnerText(primary ? "Plan a dinner" : "Add dinner") : dinnerText("Preview a dinner")
        if #unavailable(iOS 18) {
            // Restore the pending proposal on dismissal and close on save.
            // Pushing from this live list can stall on iOS 17.
            DinnerDecisionButton(model: model, title: title, identifier: "dinnerManual") {
                DinnerTemplateEditor(model: model, purpose: .manual, isDecisionRoot: true,
                                     reviewPresentation: .inPlaceClosingDecisionOnSave)
            }.buttonStyle(PrimaryAction()).disabled(!model.editable)
        } else {
            Button { open(DinnerHomeRoute(origin: origin, action: .manual)) } label: {
                if primary && draft {
                    PrimaryActionLabel(label: Text(verbatim: title))
                } else {
                    Label(title, systemImage: draft ? "plus" : "doc.text.magnifyingglass")
                        .labelStyle(.titleAndIcon)
                        .font(.headline).foregroundStyle(Theme.action)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain).disabled(!model.editable || model.preview != nil)
            .accessibilityIdentifier("dinnerManual")
        }
    }

    private var arrow: some View {
        Image(systemName: "chevron.forward").font(.body.weight(.semibold))
            .foregroundStyle(Theme.action).accessibilityHidden(true)
    }

    private var listName: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "list.bullet").accessibilityHidden(true)
            Text(verbatim: dinnerListCaption(shop.title)).fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline).foregroundStyle(Theme.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(dinnerListCaption(shop.title))
        .accessibilityIdentifier("dinner.tonight.list")
    }

    private func dateMark(_ day: MealDay) -> some View {
        let zone = TimeZone(identifier: day.timeZoneIdentifier) ?? .current
        let date = day.date?.formatted(Date.FormatStyle(locale: locale, timeZone: zone)
            .weekday(.abbreviated).month(.abbreviated).day()) ?? day.iso8601
        return DinnerDayMark(title: dinnerFormat("Tonight · %@", date))
    }

    private func mealButton(_ meal: DinnerCurrentMeal, day: MealDay, single: Bool, origin: DinnerFeatureModel.ChosenMealsOrigin) -> some View {
        let count = dinnerFormat("Servings: %@", meal.servings.description)
        return Button { open(DinnerHomeRoute(origin: origin, action: .planned(meal.id))) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(verbatim: meal.title)
                        .font(Theme.editorialFont(single ? .largeTitle : .title2))
                        .foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                    if !single { Spacer(); arrow }
                }
                Text(verbatim: count).foregroundStyle(Theme.secondary)
                if single { PrimaryActionLabel(label: Text(dinnerText("View dinner"))) }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(dinnerFormat("%@, %@", meal.title, count))
        .accessibilityHint(dinnerFormat("%@, %@", dinnerText("View dinner"), DinnerWeekDate.label(day, locale: locale)))
        .accessibilityIdentifier("dinner.tonight.meal.\(meal.id)")
    }
}

struct DinnerUpcomingNights: View {
    @ObservedObject var model: DinnerFeatureModel
    let shop: ShoppingLedger
    let open: (DinnerHomeRoute) -> Void
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.locale) private var locale

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            if let origin = model.chosenMealsOrigin,
               let nights = DinnerHomeNight.schedule(at: timeline.date, shop: shop, model: model, pickup: pickup) {
                VStack(spacing: 0) {
                    ForEach(Array(nights.dropFirst()), id: \.day) { night in
                        if night.day != nights.dropFirst().first?.day { Divider() }
                        nightButton(night, origin: origin)
                    }
                }
            } else {
                Text(dinnerText("Open the week to check the current plan.")).foregroundStyle(Theme.secondary)
            }
        }
    }

    private func nightButton(_ night: DinnerHomeNight, origin: DinnerFeatureModel.ChosenMealsOrigin) -> some View {
        let canPlan = model.phaseProvider(shop.id) == .draft && model.editable && model.preview == nil
        let action = night.action(canPlan: canPlan)
        let title: String
        let detail: String
        switch action {
        case .add:
            title = dinnerText("Plan a dinner")
            detail = dinnerText("Nothing planned")
        case .planned:
            title = night.meals.first?.title ?? dinnerText("View dinner")
            detail = dinnerFormat("Servings: %@", night.meals.first?.servings.description ?? "—")
        case .cooked:
            title = night.cooked.first?.name ?? dinnerText("View dinner")
            detail = cookCompletionText(night.cooked.first?.cookedDinner?.servedAt == nil ? "Reserved cooked portions" : "Cooked portions served")
        default:
            title = night.away ? dinnerText("Night away") : night.meals.first?.title ?? dinnerText("View day")
            detail = dinnerText("See the full day")
        }
        let date = DinnerWeekDate.label(night.day, locale: locale)
        let zone = TimeZone(identifier: night.day.timeZoneIdentifier) ?? .current
        return Button { open(DinnerHomeRoute(origin: origin, action: action)) } label: {
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(alignment: .center, spacing: 14))
            layout {
                if size.isAccessibilitySize {
                    Text(verbatim: date).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondary)
                } else {
                    VStack(spacing: 0) {
                        Text(night.day.date?.formatted(Date.FormatStyle(locale: locale, timeZone: zone)
                            .weekday(.abbreviated)) ?? "").textCase(.uppercase)
                            .font(.caption2.bold()).foregroundStyle(Theme.secondary)
                        Text(night.day.day, format: .number).font(.title3.weight(.semibold))
                    }
                    .frame(minWidth: 46, minHeight: 52)
                    .padding(.horizontal, 3)
                    .background(night.meals.isEmpty && night.cooked.isEmpty ? DinnerTint.lavender : DinnerTint.sage,
                                in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: title).font(.headline).foregroundStyle(Theme.ink)
                        Text(verbatim: detail).font(.subheadline).foregroundStyle(Theme.secondary)
                    }.fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Image(systemName: canPlan && action == .add(night.day) ? "plus.circle" : "chevron.forward").foregroundStyle(Theme.action).accessibilityHidden(true)
                }
            }.multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.vertical, 8).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(dinnerFormat("%@, %@, %@", date, title, detail))
            .accessibilityIdentifier("dinner.upcoming.\(night.day.iso8601)")
    }
}
