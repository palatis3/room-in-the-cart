import SwiftUI
import EventKit
import CoreDomain

func dinnerFitText(_ key: String) -> String { String(localized: String.LocalizationValue(key), table: "DinnerCalendarFit") }
func dinnerFitFormat(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: dinnerFitText(key), locale: .current, arguments: arguments)
}

struct DinnerCalendarFitEntry: View {
    @ObservedObject var model: DinnerFeatureModel
    let start: MealDay
    var body: some View {
        DinnerDecisionButton(model: model, title: HouseholdTool.busyWeek.title,
            identifier: "week.calendarFit", systemImage: HouseholdTool.busyWeek.symbol,
            detail: dinnerFitText("Find quicker dinners and quieter times to prep.")) {
                DinnerCalendarFitView(model: model, start: start)
            }
            .disabled(!model.editable)
    }
}

private struct DinnerCalendarFitView: View {
    struct Review {
        let basis: DinnerWeekBasis
        let plan: DinnerCalendarFit.Plan
    }
    @ObservedObject var model: DinnerFeatureModel
    let start: MealDay
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scene
    @Environment(\.closeDinnerDecision) private var close
    @StateObject private var reader = DinnerBusyReader()
    @State private var origin: DinnerFeatureModel.ChosenMealsOrigin?
    @State private var from = 17
    @State private var until = 20
    @State private var choices = DinnerCalendarFit.Choices()
    @State private var review: Review?
    @State private var skipped = Set<UUID>()
    @State private var instructions: [UUID: String] = [:]
    @State private var undo: DinnerWeekUndo?
    @State private var savedPlan: DinnerCalendarFit.Plan?
    @State private var notice: String?
    @State private var saving = false
    @FocusState private var editing: UUID?
    @AccessibilityFocusState private var focused: Bool

    init(model: DinnerFeatureModel, start: MealDay) {
        self.model = model
        self.start = start
        _origin = State(initialValue: model.chosenMealsOrigin)
    }

    private var zone: TimeZone { TimeZone(identifier: start.timeZoneIdentifier) ?? .current }
    private var fit: DinnerCalendarFit? {
        guard let origin, model.chosenMealsOrigin == origin else { return nil }
        return try? model.calendarFit(start: start, from: from, until: until, pickup: pickup)
    }
    private var permitted: Bool {
        origin != nil && model.chosenMealsOrigin == origin && model.paid &&
            model.basketPrepAccess() && model.localIdeaWorkspaceID != nil
    }
    private var available: Bool { !reader.loading && !saving && model.editable && scene == .active }

    var body: some View {
        Group {
            if let fit {
                if let undo { saved(undo) }
                else if let review { results(review) }
                else { editor(fit) }
            } else {
                Text(dinnerText("Planning access changed or expired. Reconnect and review again."))
            }
        }
        .environment(\.timeZone, zone)
        .navigationTitle(dinnerFitText("Busy nights"))
        .navigationBarTitleDisplayMode(.inline)
        .keyboardDoneAction(visible: editing != nil, title: ledgerText("Done"), identifier: "week.calendarFit.done") { editing = nil }
        .privacySensitive()
        .opacity(scene == .active ? 1 : 0).accessibilityHidden(scene != .active)
        .disabled(saving)
        .dinnerAccess(model, keepsOrigin: true)
        .interactiveDismissDisabled(saving)
        .onChange(of: permitted) { _, allowed in
            if !allowed { reader.disconnect() }
            review = nil
        }
        .onChange(of: scene) { _, phase in
            if phase == .active { refreshCalendar() }
            else { reader.suspend() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
            if scene == .active { refreshCalendar() }
        }
        .onDisappear { reader.disconnect() }
    }

    private func editor(_ fit: DinnerCalendarFit) -> some View {
        WorkingForm {
            if let notice {
                Section {
                    Text(verbatim: notice).foregroundStyle(Theme.warning)
                    reviewButton
                }.accessibilityFocused($focused)
            }
            DinnerBanner(dinnerFitText("When can you cook?"),
                detail: dinnerFitText("Mark busy times. We’ll look for shorter meals on tight nights and space to prep earlier."), pose: .date)
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            if let shop = model.shop {
                JournalSourceLabel(kind: .shoppingList, title: dinnerDestinationLabel(shop, in: model.workspace))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            if fit.nights.contains(where: { !$0.fixed && $0.meal != nil && $0.window.end > model.clock() }) {
                Section {
                    DisclosureGroup {
                        Picker(dinnerFitText("Start"), selection: $from) {
                            ForEach(12..<until, id: \.self) { hour in Text(hourText(hour)).tag(hour) }
                        }
                        Picker(dinnerFitText("End"), selection: $until) {
                            ForEach((from + 1)..<24, id: \.self) { hour in Text(hourText(hour)).tag(hour) }
                        }
                    } label: {
                        LabeledContent(dinnerFitText("Dinner hours"), value: hourText(from) + " – " + hourText(until))
                    }
                    .onChange(of: from) { _, _ in refreshCalendar() }
                    .onChange(of: until) { _, _ in refreshCalendar() }
                } footer: {
                    Text(DinnerWeekDate.zoneLabel(start, locale: locale))
                }
                ForEach(fit.nights) { night in
                    if night.window.end > model.clock() {
                        nightSection(night, fit: fit)
                    }
                }
                if permitted { calendarSection(fit) }
                Section {
                    if notice == nil { reviewButton }
                } footer: {
                    Text(dinnerFitText("Busy times stay on this screen. Only approved dinner dates and prep tasks are saved."))
                }
            } else {
                Section {
                    Text(dinnerFitText("Choose a dinner on an upcoming night first. Away nights, guest meals and meals with protected portions or a serving schedule stay in place."))
                    backToWeek
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func nightSection(_ night: DinnerCalendarFit.Night, fit: DinnerCalendarFit) -> some View {
        let day = night.day
        let label = DinnerWeekDate.label(day, locale: locale)
        let manual = choices.manual[day] ?? []
        let minutes = fit.available(night, choices: choices, calendar: reader.blocks, now: model.clock())
        return Section {
            if night.fixed {
                Label(dinnerFitText("Kept as planned"), systemImage: "lock")
            } else {
                if let meal = night.meal {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: meal.title).font(.headline)
                        HStack {
                            Text(dinnerFitText("Minutes needed"))
                            Spacer()
                            TextField(dinnerFitText("Min"), text: Binding(get: {
                                choices.minutes[meal.id] ?? meal.leadTimeMinutes.map(String.init) ?? ""
                            }, set: { choices.minutes[meal.id] = $0 }))
                            .keyboardType(.numberPad).textFieldStyle(WorkingInputStyle())
                            .multilineTextAlignment(.trailing).frame(maxWidth: 92)
                            .focused($editing, equals: meal.id)
                            .accessibilityLabel(dinnerFitFormat("Minutes for %@", meal.title))
                        }
                        if choices.duration(meal) == nil {
                            Text(dinnerFitText("Enter 1 to 1,440 minutes to include this dinner.")).font(.footnote).foregroundStyle(Theme.secondary)
                        }
                    }
                    if night.prep == nil {
                        Toggle(dinnerFitText("Keep this dinner here"), isOn: Binding(get: { choices.pinned.contains(meal.id) },
                            set: { if $0 { choices.pinned.insert(meal.id) } else { choices.pinned.remove(meal.id) } }))
                    } else {
                        Label(dinnerFitText("Dinner date kept with its prep task"), systemImage: "lock")
                    }
                } else {
                    Text(dinnerFitText("Open for prep")).foregroundStyle(Theme.secondary)
                }
                Toggle(isOn: Binding(get: { !manual.isEmpty }, set: { value in
                    choices.manual[day] = value ? [defaultBlock(night)] : nil
                })) {
                    Text(dinnerFitText("Busy time"))
                }
                .accessibilityLabel(dinnerFitFormat("Busy time on %@", label))
                .accessibilityIdentifier("week.calendarFit.busy." + day.iso8601)
                ForEach(manual.indices, id: \.self) { index in
                    blockEditor(night, index: index, block: manual[index])
                }
                if !manual.isEmpty {
                    Button(dinnerFitText("Add another busy time")) { choices.manual[day, default: []].append(defaultBlock(night)) }
                }
                ForEach(reader.blocks.filter { $0.start >= night.window.start && $0.end <= night.window.end }, id: \.self) { block in
                    Label(time(block.start) + " – " + time(block.end), systemImage: "calendar")
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
        } header: {
            DinnerSectionTitle(label, symbol: "calendar")
        } footer: {
            if !night.fixed {
                Text(dinnerFitFormat("Longest opening · %lld min", Int64(minutes)))
                    .monospacedDigit().foregroundStyle(Theme.secondary)
            }
        }
    }

    private func blockEditor(_ night: DinnerCalendarFit.Night, index: Int, block: DateInterval) -> some View {
        // A changed dinner window must never erase the shopper's entered times.
        let bounds = DinnerCalendarFit.window(night.day, from: 12, until: 23) ?? block
        return VStack(alignment: .leading) {
            DatePicker(dinnerFitText("Busy from"), selection: Binding(get: { block.start }, set: { date in
                guard date < block.end, choices.manual[night.day]?.indices.contains(index) == true else { return }
                choices.manual[night.day]?[index] = DateInterval(start: date, end: block.end)
            }), in: bounds.start...block.end.addingTimeInterval(-60), displayedComponents: .hourAndMinute)
            DatePicker(dinnerFitText("Until"), selection: Binding(get: { block.end }, set: { date in
                guard date > block.start, choices.manual[night.day]?.indices.contains(index) == true else { return }
                choices.manual[night.day]?[index] = DateInterval(start: block.start, end: date)
            }), in: block.start.addingTimeInterval(60)...bounds.end, displayedComponents: .hourAndMinute)
            if (choices.manual[night.day]?.count ?? 0) > 1 {
                Button(dinnerFitText("Remove time")) {
                    guard choices.manual[night.day]?.indices.contains(index) == true else { return }
                    choices.manual[night.day]?.remove(at: index)
                }.buttonStyle(.borderless)
            }
        }
    }

    private func defaultBlock(_ night: DinnerCalendarFit.Night) -> DateInterval {
        DateInterval(start: night.window.start, end: night.window.end.addingTimeInterval(-1800))
    }

    private func windows(_ fit: DinnerCalendarFit) -> [DateInterval] {
        let now = model.clock()
        return fit.nights.filter { !$0.fixed && $0.window.end > now }.map(\.window)
    }

    private func calendarSection(_ fit: DinnerCalendarFit) -> some View {
        Section {
            Text(dinnerFitText("iOS requires full Calendar access to read events. Choose calendars to check only these dinner hours. Event names stay private."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            if reader.sources.isEmpty {
                Button(dinnerFitText("Choose calendars")) {
                    guard permitted, available else { return }
                    Task { await reader.refresh(windows: [], requestAccess: true) }
                }.accessibilityIdentifier("week.calendarFit.connect")
            } else {
                ForEach(reader.sources) { source in
                    Toggle(isOn: Binding(get: { reader.selected.contains(source.id) }, set: { on in
                        guard permitted, available else { return }
                        var ids = reader.selected
                        if on { ids.insert(source.id) } else { ids.remove(source.id) }
                        Task { await reader.refresh(windows: windows(fit), selecting: ids) }
                    })) { Text(verbatim: source.title) }
                }
                Button(dinnerFitText("Disconnect calendars")) { reader.disconnect() }
            }
            if reader.unavailable {
                Text(dinnerFitText("Calendar is unavailable. Mark busy times above or check Calendar access in Settings."))
                    .foregroundStyle(Theme.warning)
            }
            if reader.loading { ProgressView() }
        } header: {
            DinnerSectionTitle(dinnerFitText("Use Calendar for this week"), symbol: "calendar.badge.plus")
        } footer: {
            Text(dinnerFitText("Optional. We check again while this screen is open. Closing it disconnects the selected calendars."))
        }
        .disabled(reader.loading)
    }

    private func refreshCalendar() {
        guard !reader.sources.isEmpty else { return }
        guard permitted, let fit else { reader.disconnect(); review = nil; return }
        Task {
            let same = await reader.refresh(windows: windows(fit))
            if !same && !reader.loading { calendarChanged() }
        }
    }

    private func calendarChanged() {
        review = nil
        notice = dinnerFitText("Your busy times changed. Check the new openings and review the week again.")
        focused = true
    }

    private var reviewButton: some View {
        Button(dinnerFitText("Review this week")) {
            guard available, let fit else { return }
            do {
                let basis = try DinnerWeekBasis(model: model, pickup: pickup)
                let plan = fit.suggest(choices, calendar: reader.blocks, now: model.clock(),
                                       instruction: dinnerFitText("Check ingredients and set out equipment"))
                if !plan.moves.isEmpty || !plan.prep.isEmpty {
                    _ = try model.previewWeekChange(moves: plan.moves, prep: plan.prep.map(\.task), pickup: pickup)
                }
                editing = nil
                skipped.removeAll()
                instructions.removeAll()
                notice = nil
                review = Review(basis: basis, plan: plan)
                focused = true
            } catch { stale() }
        }
        .buttonStyle(PrimaryAction()).disabled(!available)
        .accessibilityIdentifier("week.calendarFit.review")
    }

    private func results(_ review: Review) -> some View {
        let plan = review.plan
        let changed = !plan.moves.isEmpty || !plan.prep.isEmpty
        return WorkingForm {
            DinnerBanner(dinnerFitText(changed ? "Review your new week" : "Your dinner times"),
                detail: dinnerFitText("Dinner dates and prep can change. Groceries and protected portions stay the same."), pose: .cook)
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).accessibilityFocused($focused)
            if let notice { Text(verbatim: notice).foregroundStyle(Theme.warning) }
            Section {
                ForEach(plan.dinners) { dinner in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: dinner.meal.title).font(.headline)
                        if let day = dinner.meal.scheduledDay, dinner.moved {
                            Label(dinnerFitFormat("Move from %@ to %@", dateLabel(day), dateLabel(dinner.day)), systemImage: "arrow.right")
                                .foregroundStyle(Theme.action)
                        } else { Text(dateLabel(dinner.day)) }
                        if let minutes = dinner.minutes {
                            Text(dinnerFitFormat("%lld min needed · %lld min open", Int64(minutes), Int64(dinner.available)))
                                .font(.subheadline).monospacedDigit().foregroundStyle(Theme.secondary)
                        } else {
                            Text(dinnerFitText("Time unknown. Date kept.")).foregroundStyle(Theme.secondary)
                        }
                        if dinner.conflict {
                            Label(dinnerFitText("Still short on time. Check this dinner separately."), systemImage: "exclamationmark.triangle")
                                .foregroundStyle(Theme.warning)
                        }
                        if plan.unresolvedPrep.contains(dinner.id) {
                            Text(dinnerFitText("Prep still overlaps a busy time.")).foregroundStyle(Theme.warning)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            } header: {
                DinnerSectionTitle(dinnerFitText("Dinner dates"), symbol: "calendar")
            } footer: {
                Text(dinnerFitText("We favor quick dinners when you have half the evening or less. Only dinners with known times can switch dates."))
            }
            if !plan.prep.isEmpty {
                Section {
                    ForEach(plan.prep) { prep in prepRow(prep) }
                } header: {
                    DinnerSectionTitle(dinnerFitText("Prep ahead"), symbol: "clock")
                } footer: {
                    Text(dinnerFitText("Each suggestion uses a 30-minute opening. We keep the full dinner time in the estimate."))
                }
            }
            Section {
                if changed && model.paid {
                    Button(dinnerFitText("Save reviewed changes")) { Task { await apply(review) } }
                        .buttonStyle(PrimaryAction()).disabled(!available || !canApply(plan))
                        .accessibilityIdentifier("week.calendarFit.apply")
                } else if changed {
                    Text(dinnerFitText("Household saves these changes together and can check your calendar. You can always move one dinner at a time for free."))
                    HouseholdDiscoveryLink(household: household, accessibilityID: "week.calendarFit.membership", origin: .busyWeek)
                } else {
                    Text(dinnerFitText("No helpful switches or earlier prep times found. Your week is unchanged."))
                }
                Button(dinnerFitText("Edit availability")) { self.review = nil; notice = nil }
                backToWeek
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func prepRow(_ prep: DinnerCalendarFit.Prep) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { !skipped.contains(prep.id) }, set: { on in
                if on { skipped.remove(prep.id) } else { skipped.insert(prep.id) }
            })) { Text(verbatim: prep.meal.title).font(.headline) }
            if let due = try? prep.task.dueDate() {
                let when = dinnerStoreSlot(due, zoneID: zone.identifier, locale: locale)
                if let prior = prep.previous, let old = try? prior.dueDate() {
                    Text(dinnerFitFormat("Move from %@ to %@", dinnerStoreSlot(old, zoneID: zone.identifier, locale: locale), when))
                } else { Text(when) }
            }
            if prep.previous != nil {
                Text(verbatim: prep.task.instruction).font(.subheadline)
            } else if !skipped.contains(prep.id) {
                TextField(dinnerFitText("Prep task"), text: Binding(get: { instruction(prep) }, set: { instructions[prep.id] = $0 }), axis: .vertical)
                    .textFieldStyle(WorkingInputStyle()).focused($editing, equals: prep.id)
                if !valid(prep) { Text(dinnerFitText("Enter a short prep task.")).foregroundStyle(Theme.warning) }
            }
        }
    }

    private func instruction(_ prep: DinnerCalendarFit.Prep) -> String { instructions[prep.id] ?? prep.task.instruction }
    private func valid(_ prep: DinnerCalendarFit.Prep) -> Bool {
        let value = instruction(prep)
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= 512
    }
    private func canApply(_ plan: DinnerCalendarFit.Plan) -> Bool {
        let active = plan.prep.filter { !skipped.contains($0.id) }
        return (!active.isEmpty || !plan.moves.isEmpty) && active.allSatisfy(valid)
    }

    @MainActor private func apply(_ review: Review) async {
        guard available, permitted, canApply(review.plan), let fit else { return }
        saving = true
        defer { saving = false }
        editing = nil
        if !reader.selected.isEmpty {
            guard await reader.refresh(windows: windows(fit)) else { calendarChanged(); return }
        }
        guard scene == .active, permitted, self.review != nil,
              (try? DinnerWeekBasis(model: model, pickup: pickup)) == review.basis else { stale(); return }
        let plan = review.plan
        let fresh = fit.suggest(choices, calendar: reader.blocks, now: model.clock(), instruction: "")
        guard fresh.moves == plan.moves, fresh.dinners.map(\.conflict) == plan.dinners.map(\.conflict) else { stale(); return }
        let prep = plan.prep.filter { !skipped.contains($0.id) }
        guard prep.allSatisfy({ original in fresh.prep.contains {
            $0.id == original.id && $0.task.hour == original.task.hour && $0.task.daysBefore == original.task.daysBefore
        } }) else { stale(); return }
        let tasks = prep.map { row in
            DinnerPrepTask(id: row.task.id, shopID: row.task.shopID, occurrenceID: row.id, instruction: instruction(row),
                           daysBefore: row.task.daysBefore, hour: row.task.hour, dinnerDay: row.task.dinnerDay)
        }
        do {
            let change = try model.previewWeekChange(moves: plan.moves, prep: tasks, pickup: pickup)
            let token = reader.token
            guard let saved = await model.applyWeekChange(change, pickup: pickup, authorize: { [weak reader] in
                scene == .active && reader?.permits(token) == true && UIApplication.shared.isProtectedDataAvailable
            }) else { stale(); return }
            savedPlan = plan
            undo = saved
            self.review = nil
            notice = nil
        } catch { stale() }
    }

    private func stale() {
        review = nil
        notice = dinnerFitText("The week or your access changed. Check this list and review the week again.")
        focused = true
    }

    private func saved(_ saved: DinnerWeekUndo) -> some View {
        WorkingForm {
            DinnerBanner(dinnerFitText("Changes saved"),
                         detail: dinnerFitText("Find your dinner dates in This week and your tasks in Dinner prep."), pose: .checked)
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            if let savedPlan {
                LabeledContent(dinnerFitText("Dinner dates changed"), value: savedPlan.moves.count.formatted())
                LabeledContent(dinnerFitText("Prep tasks saved"), value: savedPlan.prep.filter { !skipped.contains($0.id) }.count.formatted())
                let conflicts = savedPlan.dinners.filter(\.conflict)
                if !conflicts.isEmpty {
                    Label(dinnerFitFormat("Still short on time for %@", conflicts.map(\.meal.title).joined(separator: ", ")),
                          systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warning)
                }
            }
            if let notice { Text(verbatim: notice).foregroundStyle(Theme.warning) }
            Button(dinnerFitText("Undo changes")) {
                Task {
                    guard available else { return }
                    saving = true
                    defer { saving = false }
                    guard await model.undoWeekChange(saved, pickup: pickup) else { stale(); return }
                    undo = nil
                    notice = dinnerFitText("Changes undone.")
                }
            }.disabled(!available).accessibilityIdentifier("week.calendarFit.undo")
            Button(dinnerFitText("Check this week again")) { undo = nil; notice = nil }
            backToWeek
        }.preference(key: DinnerScheduleReceiptVisible.self, value: true)
    }

    private var backToWeek: some View {
        Button(dinnerFitText("Back to this week")) { close?() }
    }
    private func time(_ value: Date) -> String {
        value.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: zone))
    }
    private func hourText(_ hour: Int) -> String {
        guard let interval = DinnerCalendarFit.window(start, from: hour - 1, until: hour) else { return String(hour) }
        return time(interval.end)
    }
    private func dateLabel(_ day: MealDay) -> String {
        day.date?.formatted(Date.FormatStyle(locale: locale, timeZone: zone).weekday(.abbreviated).month(.abbreviated).day()) ?? day.iso8601
    }
}
