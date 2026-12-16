import SwiftUI
import CoreDomain

func weekRepairText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "DinnerWeekRepair")
}

func weekRepairFormat(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: weekRepairText(key), locale: .current, arguments: arguments)
}

struct DinnerWeekRepairView: View {
    @ObservedObject var model: DinnerFeatureModel
    let start: MealDay
    var fromPickup = false
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scene
    @State private var review: DinnerWeekRepair?
    @State private var selectedNight: MealDay?
    @State private var replenishing = false
    @State private var locked: Set<UUID> = []
    @State private var options: [DinnerWeekRepair.Option] = []
    @State private var choice = 0
    @State private var saved: DinnerWeekUndo?
    @State private var restored = false
    @State private var opened = Date()
    @State private var elapsed = 0
    @AccessibilityFocusState private var receiptFocused: Bool

    private var canRead: Bool {
        model.basketPrepAccess() && model.accessAvailable &&
            (!fromPickup || (pickup.selectedID == model.shop?.id && pickup.journey?.closedAt == nil))
    }

    var body: some View {
        WorkingForm {
            if canRead, let review, review.basis.origin == model.chosenMealsOrigin {
                if saved != nil || restored {
                    receipt(review)
                } else if current(review) || model.busy {
                    if review.dinners.isEmpty {
                        Text(weekRepairText("Choose a week with upcoming dinners to see which nights can move."))
                    } else {
                        settings(review)
                        proposals(review)
                        foodAndHolds(review)
                        actions(review)
                        manual(review)
                    }
                } else { unavailable }
            } else { unavailable }
            DinnerFeedback(model: model)
        }
        .navigationTitle(HouseholdTool.weekRepair.title)
        .navigationBarTitleDisplayMode(.inline)
        .dinnerAccess(model, keepsOrigin: true)
        .preference(key: DinnerScheduleReceiptVisible.self, value: saved != nil || restored)
        .privacySensitive()
        .opacity(scene == .active ? 1 : 0).accessibilityHidden(scene != .active)
        .disabled(model.busy)
        .onAppear { if review == nil { load() } }
        .onChange(of: model.paid) { _, _ in
            if !model.busy, saved == nil, !restored, canRead { load() }
        }
        .onChange(of: model.chosenMealsOrigin) { _, owner in
            if !model.busy, owner != review?.basis.origin { review = nil; options = []; saved = nil }
        }
    }

    private func current(_ review: DinnerWeekRepair) -> Bool {
        (try? DinnerWeekBasis(model: model, pickup: pickup)) == review.basis
    }

    private var unavailable: some View {
        Section {
            Text(weekRepairText("The list, food or planning access changed. Review the current week again."))
            Button(weekRepairText("Review again"), action: load).disabled(!canRead || !model.editable)
        }
    }

    private func date(_ day: MealDay) -> String { DinnerWeekDate.label(day, locale: locale) }
    private func slot(_ date: Date) -> String { dinnerStoreSlot(date, zoneID: start.timeZoneIdentifier, locale: locale) }
    private func nightOptions(_ review: DinnerWeekRepair) -> [MealDay] {
        if replenishing, let first = review.firstShortage {
            return review.days.filter { $0.iso8601 > first.iso8601 }
        }
        return review.dinners.filter { !$0.locked }.map(\.day)
    }

    private func settings(_ review: DinnerWeekRepair) -> some View {
        Section {
            DinnerBanner(weekRepairText("What changed?"),
                         detail: replenishing ? weekRepairText("Choose when you can get the missing food. We’ll look for dinners you can make sooner.") :
                            weekRepairText("Pick a night you can’t cook. See where dinner and prep could fit this week."),
                         pose: .date)
                .listRowInsets(EdgeInsets())
            if let shop = model.shop {
                JournalSourceLabel(kind: .shoppingList, title: dinnerDestinationLabel(shop, in: model.workspace))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            if review.firstShortage != nil {
                Toggle(weekRepairText("Pickup came up short"), isOn: Binding(get: { replenishing }, set: { value in
                    replenishing = value
                    selectedNight = nightOptions(review).first
                    locked = []
                    compare(review)
                })).accessibilityIdentifier("week.repair.shortage")
            }
            if let selectedNight {
                let title = replenishing ? weekRepairText("Earliest day to get missing food") : weekRepairText("Can’t cook on")
                DinnerOptionField(title: title) {
                    Picker(title, selection: Binding(get: { selectedNight }, set: { day in
                        self.selectedNight = day
                        locked = []
                        compare(review)
                    })) {
                        ForEach(nightOptions(review), id: \.self) { day in Text(date(day)).tag(day) }
                    }.accessibilityIdentifier("week.repair.day")
                }
                let other = review.dinners.filter { !$0.locked &&
                    (replenishing ? $0.gaps.isEmpty || $0.day.iso8601 >= selectedNight.iso8601 : $0.day != selectedNight) }
                if !other.isEmpty {
                    DisclosureGroup(weekRepairText("Keep other dinners on their dates")) {
                        ForEach(other) { dinner in
                            Toggle(isOn: Binding(get: { locked.contains(dinner.id) }, set: { keep in
                                if keep { locked.insert(dinner.id) } else { locked.remove(dinner.id) }
                                compare(review)
                            })) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: dinner.title)
                                    Text(date(dinner.day)).font(.subheadline).foregroundStyle(Theme.secondary)
                                }
                            }.accessibilityIdentifier("week.repair.lock." + dinner.id.uuidString)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func proposals(_ review: DinnerWeekRepair) -> some View {
        if options.isEmpty {
            Section {
                if !replenishing, let selectedNight, let conflict = review.fixedPrep(on: selectedNight, locked: locked) {
                    Label(weekRepairFormat("Prep for a dinner that can’t move is still due on %@. Change the prep time or let that dinner move.", date(selectedNight)),
                          systemImage: "calendar.badge.exclamationmark")
                        .accessibilityIdentifier("week.repair.unavailable")
                    Text(verbatim: conflict.instruction).font(.subheadline)
                } else {
                    Label(weekRepairText("No open night fits all the changes. Check the dates you kept or edit one dinner below."),
                          systemImage: "calendar.badge.exclamationmark")
                        .accessibilityIdentifier("week.repair.unavailable")
                }
            }
        } else if options.indices.contains(choice) {
            Section {
                ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                    Button { choice = index } label: {
                        optionCard(review, option: option, index: index)
                    }
                    .buttonStyle(DinnerPress())
                    .accessibilityAddTraits(index == choice ? .isSelected : [])
                    .accessibilityIdentifier("week.repair.option.\(index)")
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
            } header: {
                DinnerSectionTitle(weekRepairText("Choose a fix"), symbol: "arrow.triangle.swap")
            } footer: {
                Text(weekRepairText("We keep as many dinner nights as possible, then favor food marked “Use first” and fewer moves."))
            }
            let selected = options[choice]
            Section {
                ForEach(review.dinners.sorted { left, right in
                    (selected.moves[left.id] ?? left.day).iso8601 < (selected.moves[right.id] ?? right.day).iso8601
                }) { dinner in
                    dinnerRow(dinner, newDate: selected.moves[dinner.id], change: selected.review)
                }
            } header: {
                DinnerSectionTitle(weekRepairText("Your revised week"), symbol: "calendar")
            }
        }
    }

    private func optionCard(_ review: DinnerWeekRepair, option: DinnerWeekRepair.Option, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(weekRepairText(index == 0 ? "1 · Best fit" : "2 · Another option"))
                    .marketJournalTitle(.title3)
                Spacer(minLength: 10)
                Image(systemName: index == choice ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(Theme.action).accessibilityHidden(true)
            }
            ForEach(review.dinners) { dinner in
                if let day = option.moves[dinner.id] {
                    Text(verbatim: dinner.title).font(.body.weight(.semibold))
                    Text(weekRepairFormat("%@ → %@", date(dinner.day), date(day)))
                        .font(.subheadline)
                }
            }
        }
        .foregroundStyle(Theme.ink)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .dinnerPaper(index == choice ? DinnerTint.sage : DinnerTint.lavender)
        .contentShape(Rectangle())
    }

    private func dinnerRow(_ dinner: DinnerWeekRepair.Dinner, newDate: MealDay?, change: DinnerWeekChange) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(date(newDate ?? dinner.day)).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
            Text(verbatim: dinner.title).marketJournalTitle(.title3)
            if dinner.locked || locked.contains(dinner.id) {
                Label(weekRepairText("Date kept"), systemImage: "lock.fill")
            }
            if !dinner.useFirst.isEmpty {
                Label(weekRepairFormat("Use %@ first", dinner.useFirst.formatted(.list(type: .and))),
                      systemImage: "leaf").foregroundStyle(Theme.action)
            }
            ForEach(dinner.gaps) { gap in
                Label(weekRepairFormat("Short %@ of %@", dinnerQuantity(gap.amount), gap.name),
                      systemImage: "basket").foregroundStyle(Theme.warning)
            }
            if dinner.unknown { Text(weekRepairText("Check ingredient amounts before cooking.")) }
            if let task = change.prepAfter.first(where: { $0.occurrenceID == dinner.id }),
               let due = try? task.dueDate() {
                Label(task.instruction, systemImage: "timer")
                if let before = change.prepBefore.first(where: { $0.id == task.id }), let oldDue = try? before.dueDate() {
                    Text(weekRepairFormat("%@ → %@", slot(oldDue), slot(due)))
                } else { Text(slot(due)) }
            } else if let minutes = dinner.leadMinutes, minutes > 0 {
                Text(weekRepairFormat("Allow %@ min for advance prep", minutes.formatted()))
            }
            if let schedule = change.scheduleAfter.first(where: { $0.occurrenceID == dinner.id }) {
                Label(weekRepairFormat("Serve at %@", slot(schedule.serveAt)), systemImage: "clock")
            }
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("week.repair.meal." + dinner.id.uuidString)
    }

    @ViewBuilder private func foodAndHolds(_ review: DinnerWeekRepair) -> some View {
        Section {
            if review.topUps.isEmpty {
                Text(weekRepairText("Moving nights keeps grocery quantities the same."))
            } else {
                ForEach(review.topUps) { row in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: row.name).font(.headline)
                        Text(weekRepairFormat("Short by %@", dinnerQuantity(row.amount)))
                        if let size = row.packSize, let count = row.extraPacks {
                            Text(weekRepairFormat("Extra packs at the previous size · %@ × %@", count.formatted(), dinnerQuantity(size)))
                        } else { Text(weekRepairText("Check pack size before buying more.")) }
                    }.accessibilityElement(children: .combine)
                }
                Text(weekRepairText("The pickup stays as recorded. Check the missing food and prices before buying more."))
                    .foregroundStyle(Theme.secondary)
            }
            if review.hasPackReviews {
                Text(weekRepairText("Review saved packs again at checkout after changing dates."))
            }
        } header: { DinnerSectionTitle(weekRepairText("Groceries to check"), symbol: "basket") }
        if !review.protected.isEmpty {
            Section {
                ForEach(review.protected.indices, id: \.self) { Text(verbatim: review.protected[$0]) }
            } header: { DinnerSectionTitle(weekRepairText("Still set aside"), symbol: "lock.fill") }
        }
    }

    @ViewBuilder private func actions(_ review: DinnerWeekRepair) -> some View {
        if options.indices.contains(choice) {
            let selected = options[choice]
            Section {
                if selected.review.isolated {
                    Text(weekRepairText("Save linked changes with Household. You can still change one dinner at a time for free."))
                    HouseholdDiscoveryLink(household: household, accessibilityID: "week.repair.membership", origin: .weekRepair)
                } else {
                    Button(weekRepairText("Save these changes")) {
                        Task {
                            saved = await model.applyWeekChange(selected.review, pickup: pickup, authorize: { scene == .active })
                            if saved != nil {
                                elapsed = max(0, Int(model.clock().timeIntervalSince(opened)))
                                receiptFocused = true
                            }
                        }
                    }
                    .buttonStyle(PrimaryAction())
                    .disabled(!model.editable)
                    .accessibilityIdentifier("week.repair.apply")
                }
            } footer: {
                Text(weekRepairText("Only your private plan changes. Review any instructions you already shared."))
            }
        }
    }

    private func manual(_ review: DinnerWeekRepair) -> some View {
        Section {
            ForEach(review.dinners) { dinner in
                NavigationLink {
                    DinnerOccurrenceView(model: model, occurrenceID: dinner.id)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: dinner.title)
                        Text(date(dinner.day)).font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                }
            }
        } header: { DinnerSectionTitle(weekRepairText("Edit one dinner for free"), symbol: "pencil") }
    }

    private func receipt(_ review: DinnerWeekRepair) -> some View {
        Section {
            DinnerBanner(weekRepairText(restored ? "Original dates restored" : "Week updated"),
                         detail: weekRepairFormat("Dinners scheduled · %@\nReservations unchanged · %@",
                                                  review.dinners.count.formatted(), review.protected.count.formatted()),
                         pose: .checked)
                .listRowInsets(EdgeInsets()).accessibilityFocused($receiptFocused)
                .accessibilityIdentifier("week.repair.saved")
            if !restored {
                if options.indices.contains(choice) {
                    let selected = options[choice]
                    ForEach(review.dinners) { dinner in
                        if let day = selected.moves[dinner.id] {
                            dinnerRow(dinner, newDate: day, change: selected.review)
                        }
                    }
                }
                Text(weekRepairFormat("Review time · %@ sec", elapsed.formatted())).font(.footnote).foregroundStyle(Theme.secondary)
                if let saved {
                    Button(weekRepairText("Undo")) {
                        Task {
                            if await model.undoWeekChange(saved, pickup: pickup) {
                                self.saved = nil
                                restored = true
                                receiptFocused = true
                            }
                        }
                    }
                    .disabled(!model.editable)
                    .accessibilityIdentifier("week.repair.undo")
                    Text(weekRepairText("Undo is available here until the list or food changes."))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                }
            }
        }
    }

    private func load() {
        guard canRead else { return }
        do {
            let value = try model.weekRepair(start: start, pickup: pickup)
            review = value
            opened = model.clock()
            replenishing = value.firstShortage != nil
            let away = model.state.weekNotes.first { note in
                note.shopID == value.basis.origin.shopID && note.kind == .away && value.dinners.contains { $0.day == note.day && !$0.locked }
            }
            selectedNight = replenishing ? nightOptions(value).first : away?.day ?? nightOptions(value).first
            locked = []
            compare(value)
        } catch {
            review = nil
            options = []
            model.report(error)
        }
    }

    private func compare(_ review: DinnerWeekRepair) {
        choice = 0
        options = []
        guard let selectedNight else { return }
        let trigger: DinnerWeekRepair.Trigger = replenishing ? .replenish(selectedNight) : .cancelled(selectedNight)
        do {
            options = try model.weekRepairChoices(review, trigger: trigger, locked: locked, pickup: pickup)
            model.clearErrorAfterSuccessfulReview()
        } catch { model.report(error) }
    }
}
