import SwiftUI
import CoreDomain

/// The Dinners root owns the displayed week and layout across tab and back navigation.
struct DinnerWeekView<SaveStatus: View>: View {
    @ObservedObject var model: DinnerFeatureModel
    @EnvironmentObject private var pickup: PickupModel
    @State private var shopID: UUID
    @State private var origin: DinnerFeatureModel.ChosenMealsOrigin?
    @Binding var weekStart: Date
    @Binding var showWeekGrid: Bool
    @ViewBuilder let saveStatus: () -> SaveStatus
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .body) private var minimumColumn: CGFloat = 144
    @ScaledMetric(relativeTo: .body) private var dayWidth: CGFloat = 44
    @State private var layoutWidth: CGFloat = 0
    @State private var today: MealDay?
    private enum Destination: Hashable { case meal(UUID), cooked(UUID), addMeal(MealDay), note(MealDay), reservation }
    @State private var destination: Destination?

    init(model: DinnerFeatureModel, shopID: UUID, weekStart: Binding<Date>,
         showWeekGrid: Binding<Bool>, @ViewBuilder saveStatus: @escaping () -> SaveStatus) {
        self.model = model; _shopID = State(initialValue: shopID)
        _origin = State(initialValue: model.chosenMealsOrigin)
        _weekStart = weekStart; _showWeekGrid = showWeekGrid; self.saveStatus = saveStatus
    }

    private var samePlanner: Bool {
        guard let origin, model.shop?.id == shopID else { return false }
        return model.chosenMealsAccess(for: origin, saving: model.store.saving) != .close
    }

    var body: some View {
        Group {
            if samePlanner, let shop = model.shop {
                // Retain a stable scroll viewport when the inline navigation bar
                // and tab bar negotiate safe areas at large text sizes.
                VStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        weekList(shop, width: layoutWidth, proxy: proxy)
                    }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                    Theme.canvas.frame(height: 8)
                        .background(Theme.canvas.ignoresSafeArea(edges: .bottom))
                        .accessibilityHidden(true)
                }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width.rounded(.down) }) { layoutWidth = $0 }
                .dinnerAccess(model, keepsOrigin: true)
                .task(id: shop.basis.timeZoneIdentifier) {
                    // Avoid nested timelines in scrolling rows. Update only when the list's civil day changes.
                    while !Task.isCancelled {
                        let next = try? MealDay(date: model.clock(), timeZoneIdentifier: shop.basis.timeZoneIdentifier)
                        if today != next { today = next }
                        do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    }
                }
            } else {
                pickupChanged
            }
        }
        .navigationTitle(dinnerText("This week"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $destination) { selection in
            if samePlanner {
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

    private func weekList(_ shop: ShoppingLedger, width: CGFloat, proxy: ScrollViewProxy) -> some View {
        let start = try? MealDay(date: weekStart, timeZoneIdentifier: shop.basis.timeZoneIdentifier)
        let week = start.flatMap { try? model.week(start: $0) }
        let wideGrid = showWeekGrid && !dynamicTypeSize.isAccessibilitySize && width >= 2 * minimumColumn + 100
        return JournalList(sectionSpacing: 14) {
            if let start, let zone = TimeZone(identifier: start.timeZoneIdentifier) {
                weekHeader(shop, start: start, end: week?.days.last?.day, zone: zone, width: width)
            }
            if let week, let current = try? model.currentMeals(pickup: pickup) {
                if showWeekGrid && !wideGrid {
                    // A day grid keeps the full-size agenda usable on narrow screens and with larger text.
                    dayShortcuts(week.days, proxy: proxy)
                }
                Section {
                    if wideGrid {
                        weekGrid(week.days, in: shop, current: current)
                    } else {
                        // Grid uses the entire agenda width when the two columns would squeeze text.
                        ForEach(week.days, id: \.day) { day in
                            dayContent(day, in: shop, current: current,
                                       stacked: showWeekGrid || dynamicTypeSize.isAccessibilitySize || width < 375)
                                .id(day.day)
                        }
                    }
                }
                if !current.unscheduled.isEmpty {
                    Section {
                        ForEach(current.unscheduled) { meal in mealLink(meal) }
                    } header: {
                        DinnerSectionTitle(dinnerText("Unscheduled"), symbol: "calendar.badge.questionmark")
                    }
                }
            } else {
                Section {
                    Text(currentDinnerText("Current dinners could not be verified. Reopen the same pickup and review its saved changes."))
                        .accessibilityIdentifier("dinner.currentMealsUnavailable")
                }
            }
            if model.preview != nil {
                Section {
                    DinnerDecisionButton(model: model, title: dinnerText("Return to dinner preview"),
                                         identifier: "dinnerPending", preservePending: false) { DinnerPreviewView(model: model) }
                }
            }
            weekTools(start: start)
            DinnerFeedback(model: model)
            Section { saveStatus() }
        }
        .listStyle(.insetGrouped)
    }

    private func weekHeader(_ shop: ShoppingLedger, start: MealDay, end: MealDay?, zone: TimeZone, width: CGFloat) -> some View {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let controls = dynamicTypeSize.isAccessibilitySize || width < 2 * minimumColumn + 100
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        return VStack(alignment: .leading, spacing: 6) {
            // The date field has a wide intrinsic size at accessibility sizes.
            // Let the week range wrap between the arrows and give the picker its own space.
            HStack(spacing: 6) {
                weekStep(-7, start: start, calendar: calendar)
                Text(rangeTitle(start, end, calendar: calendar))
                    .marketJournalTitle().fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("dinner.weekRange")
                weekStep(7, start: start, calendar: calendar)
            }
            HStack(alignment: .center, spacing: 12) {
                JournalSourceLabel(kind: .shoppingList, title: dinnerDestinationLabel(shop, in: model.workspace))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let today, let target = today.date, let end,
                   today.iso8601 < start.iso8601 || today.iso8601 > end.iso8601 {
                    Button(dinnerText("Today")) { weekStart = target }
                        .buttonStyle(.borderless).font(.subheadline.bold())
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("dinner.weekToday")
                }
            }
            controls {
                DatePicker(dinnerText("Week starting"), selection: $weekStart, displayedComponents: .date)
                    .datePickerStyle(.compact).labelsHidden()
                    .environment(\.timeZone, zone)
                    .accessibilityIdentifier("dinnerWeekStart")
                Picker(dinnerText("Week display"), selection: $showWeekGrid) {
                    Text(dinnerText("List")).tag(false)
                    Text(dinnerText("Grid")).tag(true)
                }.pickerStyle(.segmented).accessibilityIdentifier("dinnerWeekDisplay")
            }
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        .listRowBackground(Color.clear)
    }

    private func dayShortcuts(_ days: [DinnerMealWeek.Day], proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(dinnerText("Jump to a day")).font(.subheadline.bold())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: max(44, dayWidth)), spacing: 8)], spacing: 8) {
                ForEach(days, id: \.day) { entry in
                    Button { proxy.scrollTo(entry.day, anchor: .top) } label: {
                        Text(verbatim: entry.day.day.formatted()).font(.body.bold().monospacedDigit())
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .padding(.vertical, 3)
                            .foregroundStyle(entry.day == today ? Theme.onAction : Theme.action)
                            .background(entry.day == today ? Theme.action : DinnerTint.lavender,
                                        in: RoundedRectangle(cornerRadius: 14))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(DinnerWeekDate.label(entry.day, locale: locale))
                    .accessibilityIdentifier("dinner.jumpDay." + entry.day.iso8601)
                }
            }
        }
    }

    private func rangeTitle(_ start: MealDay, _ end: MealDay?, calendar: Calendar) -> String {
        guard let first = start.date, let end, let last = end.date else { return DinnerWeekDate.label(start, locale: locale) }
        let formatter = DateIntervalFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateTemplate = start.year == end.year && start.year == calendar.component(.year, from: model.clock()) ? "MMMMd" : "yMMMd"
        return formatter.string(from: first, to: last)
    }

    private func weekStep(_ offset: Int, start: MealDay, calendar: Calendar) -> some View {
        // MealDay.date is local noon. Adding calendar days keeps the same civil weekday through DST.
        let target = start.date.flatMap { calendar.date(byAdding: .day, value: offset, to: $0) }
        return Button {
            if let target { weekStart = target }
        } label: {
            Image(systemName: offset < 0 ? "chevron.backward" : "chevron.forward")
                .font(.body.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
                .background(Theme.surface, in: Circle()).contentShape(Rectangle())
        }
        .buttonStyle(.borderless).disabled(target == nil)
        .accessibilityLabel(dinnerText(offset < 0 ? "Previous week" : "Next week"))
        .accessibilityIdentifier(offset < 0 ? "dinner.weekPrevious" : "dinner.weekNext")
    }

    private func weekTools(start: MealDay?) -> some View {
        Section {
            if pickup.selectedID == shopID, pickup.journey?.basket?.phase == .reportedPlaced {
                NavigationLink(pTr("Record what came home")) {
                    if samePlanner, model.accessAvailable, pickup.selectedID == shopID,
                       pickup.journey?.basket?.phase == .reportedPlaced {
                        PickupArrivalView(model: pickup)
                    } else { pickupChanged }
                }.accessibilityIdentifier("week.arrival")
            }
            if let start, model.localIdeaWorkspaceID != nil, model.basketPrepAccess() {
                DinnerDecisionButton(model: model, title: HouseholdTool.weekRepair.title, identifier: "week.repair",
                                     systemImage: HouseholdTool.weekRepair.symbol,
                                     detail: weekRepairText("Move dinners and prep around a change of plans.")) {
                    DinnerWeekRepairView(model: model, start: start)
                }.disabled(!model.editable)
            }
            if model.phaseProvider(shopID) == .draft {
                DinnerDecisionButton(model: model, title: dinnerText("Repeat last week"), identifier: "week.repeat",
                                     systemImage: "calendar.badge.clock") {
                    DinnerRepeatWeekView(model: model, initialDate: weekStart, useSelectedStart: true)
                }.disabled(!model.editable)
            }
            if let start, model.localIdeaWorkspaceID != nil, model.basketPrepAccess() {
                DinnerCalendarFitEntry(model: model, start: start)
            }
            Button { destination = .reservation } label: {
                Label(dinnerText("Protect a lunch or side"), systemImage: "lock")
            }.disabled(!model.editable)
        } header: {
            DinnerSectionTitle(dinnerText("For this week"), symbol: "calendar")
        } footer: {
            if let start {
                Text(dinnerFormat("Week time zone: %@", DinnerWeekDate.zoneLabel(start, locale: locale)))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                    .accessibilityIdentifier("dinner.weekZone")
            }
        }
    }

    private func weekGrid(_ days: [DinnerMealWeek.Day], in shop: ShoppingLedger, current: DinnerCurrentMeals) -> some View {
        ForEach(days.indices.filter { $0.isMultiple(of: 2) }, id: \.self) { start in
            HStack(alignment: .top, spacing: 12) {
                ForEach(days[start..<min(start + 2, days.count)], id: \.day) { day in
                    dayContent(day, in: shop, current: current, stacked: true)
                    if day.day == days[start].day, start + 1 < days.count {
                        Divider().accessibilityHidden(true)
                    }
                }
            }
        }
    }

    private var pickupChanged: some View {
        ContentUnavailableView(dinnerText("Pickup selection changed"), systemImage: "arrow.triangle.2.circlepath",
            description: Text(dinnerText("Return to the original pickup to review this week.")))
    }

    private func dayContent(_ day: DinnerMealWeek.Day, in shop: ShoppingLedger, current: DinnerCurrentMeals, stacked: Bool) -> some View {
        let meals = current.on(day.day)
        let cooked = current.cooked(on: day.day)
        let occupied = !meals.isEmpty || !cooked.isEmpty
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                             : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return layout {
            dayMarker(day.day, stacked: stacked, occupied: occupied)
            VStack(alignment: .leading, spacing: 4) {
                if DinnerWeekDate.changesOffset(on: day.day, weekStart: weekStart) {
                    Text(dinnerFormat("Time change: %@", DinnerWeekDate.zoneLabel(day.day, locale: locale)))
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
                ForEach(meals) { meal in mealLink(meal, calendarDay: day.day) }
                ForEach(cooked) { claim in
                    Button { destination = .cooked(claim.id) } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 4) {
                                DinnerCookedPortionsLabel(claim: claim)
                                savedZone(claim.cookedDinner?.day, calendarZone: day.day.timeZoneIdentifier)
                            }
                            disclosureArrow
                        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityValue(DinnerWeekDate.label(day.day, locale: locale))
                    .accessibilityIdentifier("dinner.leftover.\(claim.id)")
                }
                dayNotes(day, shop: shop)
                dayActions(day, occupied: occupied, stacked: stacked)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 3)
    }

    private func dayMarker(_ day: MealDay, stacked: Bool, occupied: Bool) -> some View {
        let isToday = today == day
        let fullDate = DinnerWeekDate.label(day, locale: locale)
        let title = isToday ? dinnerText("Today") + " · " + fullDate : fullDate
        return Group {
            if let date = day.date, let zone = TimeZone(identifier: day.timeZoneIdentifier), !stacked {
                VStack(spacing: 1) {
                    Text(isToday ? dinnerText("Today") : date.formatted(Date.FormatStyle(locale: locale, timeZone: zone).weekday(.abbreviated)))
                        .font(.caption2.bold()).textCase(.uppercase)
                    Text(date.formatted(Date.FormatStyle(locale: locale, timeZone: zone).day())).font(.title3.bold())
                }.padding(.horizontal, 5).frame(minWidth: 52, minHeight: 52).fixedSize()
            } else {
                let shortDate = day.date.map { date in
                    date.formatted(Date.FormatStyle(locale: locale, timeZone: TimeZone(identifier: day.timeZoneIdentifier) ?? .current)
                        .weekday(.abbreviated).month(.abbreviated).day())
                } ?? day.iso8601
                Text(isToday ? dinnerText("Today") + " · " + shortDate : shortDate)
                    .font(.headline).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8).padding(.vertical, 5)
            }
        }
        .foregroundStyle(isToday ? Theme.onAction : Theme.ink)
        .background(isToday ? Theme.action : occupied ? DinnerTint.sage : DinnerTint.lavender,
                    in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func dayNotes(_ day: DinnerMealWeek.Day, shop: ShoppingLedger) -> some View {
        ForEach(day.notes) { note in
            VStack(alignment: .leading, spacing: 3) {
                Label(dinnerNoteKind(note.kind), systemImage: note.kind == .away ? "moon" : "note.text")
                    .font(.subheadline.bold()).foregroundStyle(Theme.secondary)
                if !note.text.isEmpty { Text(verbatim: note.text) }
                savedZone(note.day, calendarZone: day.day.timeZoneIdentifier)
            }.accessibilityElement(children: .combine)
        }
        ForEach(day.protectedContributionIDs, id: \.self) { id in
            if let source = shop.contributions.first(where: { $0.id == id && $0.removedAt == nil }),
               case .protectedNeed(let purpose) = source.source {
                VStack(alignment: .leading, spacing: 4) {
                    Label(dinnerFormat("Protected: %@ · %@", source.productName, dinnerQuantity(source.quantity)),
                          systemImage: "lock.fill").font(.subheadline.weight(.semibold))
                    Text(dinnerFormat("Purpose: %@", purpose)).font(.subheadline).foregroundStyle(Theme.secondary)
                    let savedDay = model.state.protectedDays.first { $0.shopID == shop.id && $0.contributionID == id }?.day
                    savedZone(savedDay, calendarZone: day.day.timeZoneIdentifier)
                }.accessibilityElement(children: .combine).accessibilityIdentifier("dinnerProtected-\(id)")
            }
        }
    }

    private func dayActions(_ day: DinnerMealWeek.Day, occupied: Bool, stacked: Bool) -> some View {
        let date = DinnerWeekDate.label(day.day, locale: locale)
        let layout = stacked || dynamicTypeSize > .large
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            if model.phaseProvider(shopID) == .draft {
                Button {
                    guard samePlanner, model.editable, model.phaseProvider(shopID) == .draft,
                          (try? model.currentMeals(pickup: pickup)) != nil else { return }
                    destination = .addMeal(day.day)
                } label: {
                    dayActionText(dinnerText(occupied ? "Add another dinner" : "Plan a dinner"), icon: "plus")
                        .font(.subheadline.weight(.semibold))
                }
                .disabled(!model.editable)
                .accessibilityLabel(dinnerFormat(occupied ? "Add another dinner for %@" : "Plan a dinner for %@", date))
                .accessibilityIdentifier("dinnerDayAdd-\(day.day.iso8601)")
            }
            Button { destination = .note(day.day) } label: {
                dayActionText(dinnerText(day.notes.isEmpty ? "Add note" : "Day notes"),
                              icon: "square.and.pencil").font(.subheadline).foregroundStyle(Theme.secondary)
            }
            .accessibilityLabel(dinnerFormat(day.notes.isEmpty ? "Add a note for %@" : "View or edit notes for %@", date))
            .accessibilityIdentifier("dinnerDayNote-\(day.day.year)-\(day.day.month)-\(day.day.day)")
        }.buttonStyle(.borderless)
    }

    private func dayActionText(_ title: String, icon: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: icon).accessibilityHidden(true)
            }
            Text(verbatim: title).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
    }

    @ViewBuilder private var disclosureArrow: some View {
        if !dynamicTypeSize.isAccessibilitySize {
            Image(systemName: "chevron.forward").font(.subheadline.weight(.semibold)).accessibilityHidden(true)
        }
    }

    @ViewBuilder private func savedZone(_ day: MealDay?, calendarZone: String) -> some View {
        if let day, day.timeZoneIdentifier != calendarZone {
            Text(dinnerFormat("Saved time zone: %@", DinnerWeekDate.zoneLabel(day, locale: locale))).font(.caption)
        }
    }

    private func mealLink(_ meal: DinnerCurrentMeal, calendarDay: MealDay? = nil) -> some View {
        // A List row may hold several independent buttons, including two days in Grid.
        Button { destination = .meal(meal.id) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: meal.title).font(Theme.editorialFont(.title3)).foregroundStyle(Theme.ink)
                    Text(dinnerFormat("Servings: %@", meal.servings.description)).font(.subheadline).foregroundStyle(Theme.secondary)
                    if case .original(let original) = meal, original.carryover != nil {
                        Label(pTr("Physical carryover"), systemImage: "arrow.turn.down.right").font(.subheadline)
                    }
                    if let calendarDay { savedZone(meal.scheduledDay, calendarZone: calendarDay.timeZoneIdentifier) }
                    if meal.isHidden { Text(dinnerText("Hidden dinner")) }
                }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                disclosureArrow
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityValue(calendarDay.map { DinnerWeekDate.label($0, locale: locale) } ?? dinnerText("Unscheduled"))
        .accessibilityIdentifier("dinnerOccurrence-\(meal.id)")
    }
}
