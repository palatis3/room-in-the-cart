import SwiftUI
import CoreDomain

/// The Dinners root owns the selected week and presentation, so popping this
/// destination or switching tabs keeps the same local calendar context.
struct DinnerWeekView<SaveStatus: View>: View {
    @ObservedObject var model: DinnerFeatureModel
    @EnvironmentObject private var pickup: PickupModel
    @State private var shopID: UUID
    @Binding var weekStart: Date
    @Binding var showWeekGrid: Bool
    @ViewBuilder let saveStatus: () -> SaveStatus
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    private enum Destination: Hashable { case meal(UUID), cooked(UUID), addMeal(MealDay), note(MealDay), reservation }
    @State private var destination: Destination?

    init(model: DinnerFeatureModel, shopID: UUID, weekStart: Binding<Date>,
         showWeekGrid: Binding<Bool>, @ViewBuilder saveStatus: @escaping () -> SaveStatus) {
        self.model = model; _shopID = State(initialValue: shopID)
        _weekStart = weekStart; _showWeekGrid = showWeekGrid; self.saveStatus = saveStatus
    }

    var body: some View {
        Group {
            if model.shop?.id == shopID {
                VStack(spacing: 0) {
                    weekList
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                    Theme.canvas.frame(height: 8)
                        .background(Theme.canvas.ignoresSafeArea(edges: .bottom))
                        .accessibilityHidden(true)
                }
            } else {
                pickupChanged
            }
        }
        .navigationTitle(dinnerText("This week"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.canvas, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .dinnerAccess(model)
            .navigationDestination(item: $destination) { selection in
                if model.shop?.id == shopID {
                    switch selection {
                    case .addMeal(let day): DinnerTemplateEditor(model: model, purpose: .manual, initialDay: day)
                    case .meal(let id): DinnerOccurrenceView(model: model, occurrenceID: id)
                    case .cooked(let id): DinnerCookedPortionsView(model: model, id: id)
                    case .note(let day): DinnerNoteView(model: model, day: day)
                    case .reservation: DinnerReservationView(model: model)
                    }
                } else { pickupChanged }
            }
    }

    private var weekList: some View {
        List {
            Section {
                if let shop = model.shop { Text(shop.title).font(.headline) }
                if model.phaseProvider(shopID) == .draft {
                    DinnerDecisionButton(model: model, title: dinnerText("Repeat last week"), identifier: "week.repeat") {
                        DinnerRepeatWeekView(model: model, initialDate: weekStart, useSelectedStart: true)
                    }.disabled(!model.editable)
                }
                if pickup.selectedID == shopID, pickup.journey?.basket?.phase == .reportedPlaced {
                    NavigationLink(pTr("Record what came home")) {
                        if model.shop?.id == shopID, model.accessAvailable, pickup.selectedID == shopID,
                           pickup.journey?.basket?.phase == .reportedPlaced {
                            PickupArrivalView(model: pickup)
                        } else { pickupChanged }
                    }
                        .accessibilityIdentifier("week.arrival")
                }
                Button(dinnerText("Protect a lunch or side")) { destination = .reservation }
                    .disabled(!model.editable)
            }
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(dinnerText("Week starting")).font(.headline)
                    DatePicker(dinnerText("Week starting"), selection: $weekStart, displayedComponents: .date)
                        .datePickerStyle(.compact).labelsHidden().fixedSize().accessibilityIdentifier("dinnerWeekStart")
                }
                Picker(dinnerText("Week display"), selection: $showWeekGrid) {
                    Text(dinnerText("List")).tag(false)
                    Text(dinnerText("Grid")).tag(true)
                }.pickerStyle(.segmented).accessibilityIdentifier("dinnerWeekDisplay")
                if let shop = model.shop, let start = try? MealDay(date: weekStart, timeZoneIdentifier: shop.basis.timeZoneIdentifier),
                   let week = try? model.week(start: start),
                   case .success(let current) = currentMeals {
                    Text(dinnerFormat("Week time zone: %@", DinnerWeekDate.zoneLabel(start, locale: locale)))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                        .accessibilityIdentifier("dinner.weekZone")
                    if showWeekGrid {
                        weekGrid(week.days, in: shop, current: current)
                    } else {
                        ForEach(week.days, id: \.day) { day in
                            dayContent(day, in: shop, current: current).padding(.vertical, 6).buttonStyle(.borderless)
                        }
                    }
                    if !current.unscheduled.isEmpty {
                        Text(dinnerText("Unscheduled")).font(.headline).accessibilityAddTraits(.isHeader)
                        ForEach(current.unscheduled) { meal in mealLink(meal) }
                    }
                } else { Text(currentDinnerText("Current dinners could not be verified. Reopen the same pickup and review its saved changes."))
                    .accessibilityIdentifier("dinner.currentMealsUnavailable") }
            } header: {
                Text(dinnerText("Week")).font(.headline).foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
            }
            if model.preview != nil {
                Section { DinnerDecisionButton(model: model, title: dinnerText("Review pending dinner changes"), identifier: "dinnerPending", preservePending: false) { DinnerPreviewView(model: model) } }
            }
            DinnerFeedback(model: model)
            Section { saveStatus() }
        }.listStyle(.insetGrouped).scrollContentBackground(.hidden).background(Theme.canvas)
    }

    private var currentMeals: Result<DinnerCurrentMeals, Error> { Result { try model.currentMeals(pickup: pickup) } }
    private func weekGrid(_ days: [DinnerMealWeek.Day], in shop: ShoppingLedger, current: DinnerCurrentMeals) -> some View {
        let rowLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        // List rows keep each pair's accessibility elements stable as text size changes.
        return ForEach(days.indices.filter { $0.isMultiple(of: 2) }, id: \.self) { start in
            rowLayout {
                ForEach(days[start..<min(start + 2, days.count)], id: \.day) { day in
                    dayContent(day, in: shop, current: current)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 12))
                }
            }.buttonStyle(.borderless)
        }
    }
    private var pickupChanged: some View {
        ContentUnavailableView(dinnerText("Pickup selection changed"), systemImage: "arrow.triangle.2.circlepath",
            description: Text(dinnerText("Return to the original pickup to review this week.")))
    }
    private func dayContent(_ day: DinnerMealWeek.Day, in shop: ShoppingLedger, current: DinnerCurrentMeals) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(DinnerWeekDate.label(day.day, locale: locale)).font(.headline).accessibilityAddTraits(.isHeader)
            if DinnerWeekDate.changesOffset(on: day.day, weekStart: weekStart) {
                Text(dinnerFormat("Time change: %@", DinnerWeekDate.zoneLabel(day.day, locale: locale)))
                    .font(.caption)
            }
            ForEach(current.on(day.day)) { meal in mealLink(meal, calendarZone: day.day.timeZoneIdentifier) }
            ForEach(current.cooked(on: day.day)) { claim in
                Button { destination = .cooked(claim.id) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        DinnerCookedPortionsLabel(claim: claim)
                        savedZone(claim.cookedDinner?.day, calendarZone: day.day.timeZoneIdentifier)
                    }
                }
                    .buttonStyle(.borderless).accessibilityIdentifier("dinner.leftover.\(claim.id)")
            }
            ForEach(day.notes) { note in
                VStack(alignment: .leading) {
                    Text(dinnerNoteKind(note.kind)).font(.subheadline.bold())
                    if !note.text.isEmpty { Text(note.text) }
                    savedZone(note.day, calendarZone: day.day.timeZoneIdentifier)
                }.accessibilityElement(children: .combine)
            }
            ForEach(day.protectedContributionIDs, id: \.self) { id in
                if let source = shop.contributions.first(where: { $0.id == id && $0.removedAt == nil }),
                   case .protectedNeed(let purpose) = source.source {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(dinnerFormat("Protected: %@ · %@", source.productName, dinnerQuantity(source.quantity)))
                        Text(dinnerFormat("Purpose: %@", purpose)).font(.subheadline)
                        let savedDay = model.state.protectedDays.first { $0.shopID == shop.id && $0.contributionID == id }?.day
                        savedZone(savedDay, calendarZone: day.day.timeZoneIdentifier)
                    }.accessibilityElement(children: .combine).accessibilityIdentifier("dinnerProtected-\(id)")
                }
            }
            if model.editable, model.phaseProvider(shop.id) == .draft {
                Button { destination = .addMeal(day.day) } label: {
                    Label(dinnerText("Plan one dinner"), systemImage: "calendar.badge.plus")
                        .frame(minHeight: 44, alignment: .leading)
                }.buttonStyle(.borderless)
                    .accessibilityLabel(dinnerFormat("Plan a dinner for %@", DinnerWeekDate.label(day.day, locale: locale)))
                    .accessibilityIdentifier("dinnerDayAdd-\(day.day.iso8601)")
            }
            Button { destination = .note(day.day) } label: {
                Text(dinnerText("Add or edit a day note")).frame(minHeight: 44, alignment: .leading)
            }.buttonStyle(.borderless)
                .accessibilityIdentifier("dinnerDayNote-\(day.day.year)-\(day.day.month)-\(day.day.day)")
        }.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
    }
    @ViewBuilder private func savedZone(_ day: MealDay?, calendarZone: String) -> some View {
        if let day, day.timeZoneIdentifier != calendarZone {
            Text(dinnerFormat("Saved time zone: %@", DinnerWeekDate.zoneLabel(day, locale: locale)))
                .font(.caption)
        }
    }
    private func mealLink(_ meal: DinnerCurrentMeal, calendarZone: String? = nil) -> some View {
        // Several calendar actions share one List row in Grid. Explicit selection
        // avoids the row-wide NavigationLink activation choosing a different day.
        Button { destination = .meal(meal.id) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(meal.title).font(.headline)
                Text(dinnerFormat("Servings: %@", meal.servings.description))
                if let calendarZone { savedZone(meal.scheduledDay, calendarZone: calendarZone) }
                if meal.isHidden { Text(dinnerText("Hidden dinner")) }
            }.frame(minHeight: 44, alignment: .leading)
        }.buttonStyle(.borderless).accessibilityIdentifier("dinnerOccurrence-\(meal.id)")
    }
}
