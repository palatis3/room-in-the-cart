import SwiftUI
import CoreDomain

func currentDinnerText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "DinnerRecoveryRoutes")
}

/// Date-only recovery command. The draft is bound to the displayed full meal,
/// live lease and pickup revision; Apply never edits the original ledger row.
struct PickupRecoveryCalendarView: View {
    @ObservedObject var model: PickupModel
    let original: PickupRecoveryMealDefinition
    let currentAuthority: () -> PickupRecoveryAuthority?
    @State private var draftAuthority: PickupRecoveryAuthority?
    @State private var scheduled: Bool
    @State private var date: Date
    @State private var review: PickupMealContextReview?
    @State private var error: String?
    @State private var applied = false
    @Environment(\.locale) private var locale

    init(model: PickupModel, original: PickupRecoveryMealDefinition,
         currentAuthority: @escaping () -> PickupRecoveryAuthority?) {
        self.model = model; self.original = original; self.currentAuthority = currentAuthority
        _draftAuthority = State(initialValue: currentAuthority())
        _scheduled = State(initialValue: original.meal.scheduledDay != nil)
        _date = State(initialValue: original.meal.scheduledDay?.date ?? model.stockReviewDate)
    }
    var body: some View {
        WorkingForm {
            PickupSaveStatus(model: model)
            if !authorized {
                Label(recoveryText("Return to the same unlocked private pickup to review its dinners."), systemImage: "lock")
                    .fixedSize(horizontal: false, vertical: true)
            } else if applied {
                if let saved = review?.domain.after.meals.first(where: { $0.id == original.meal.id }) {
                    DinnerBanner(saved.title, detail: dayLabel(saved.scheduledDay), pose: .checked)
                        .listRowInsets(EdgeInsets())
                }
                Text(currentDinnerText("Dinner date saved. Its food, portions, deadline and original purchase are unchanged."))
                    .accessibilityIdentifier("mealRecovery.calendarSaved")
            } else if let review {
                Section {
                    Text(verbatim: original.meal.title).marketJournalTitle(.title2)
                    PickupAmountRow(recoveryText("Before"), dayLabel(original.meal.scheduledDay))
                    if let current = review.domain.after.meals.first(where: { $0.id == original.meal.id }) {
                        PickupAmountRow(recoveryText("After"), dayLabel(current.scheduledDay))
                            .listRowBackground(DinnerTint.lavender)
                    }
                    PickupAmountRow(pTr("Time zone"), original.meal.timeZoneID)
                    preservedDeadline
                    Text(currentDinnerText("Only the current dinner date changes. Review any cook instructions already shared."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                } header: {
                    DinnerSectionTitle(dinnerText("Preview calendar change"), symbol: "calendar")
                }
                Section {
                    Button(dinnerText("Cancel")) { self.review = nil; error = nil }
                        .disabled(model.hasPendingSave).accessibilityIdentifier("mealRecovery.calendarCancel")
                    Button(currentDinnerText("Apply dinner date")) {
                        Task {
                            if await model.applyRecoveryMove(review, currentAuthority: currentAuthority) {
                                applied = true; error = nil
                            } else { error = model.error ?? currentDinnerText("The dinner or access changed. Reopen it and review the date again.") }
                        }
                    }.buttonStyle(PrimaryAction()).accessibilityIdentifier("mealRecovery.calendarApply")
                }
            } else {
                DinnerBanner(original.meal.title, detail: dayLabel(original.meal.scheduledDay), pose: .date)
                    .listRowInsets(EdgeInsets())
                Section {
                    Toggle(dinnerText("Assign a date"), isOn: $scheduled)
                    if scheduled {
                        DatePicker(dinnerText("Dinner date"), selection: $date, displayedComponents: .date)
                            .accessibilityIdentifier("mealRecovery.calendarDate")
                    }
                    PickupAmountRow(pTr("Time zone"), original.meal.timeZoneID)
                    preservedDeadline
                    if dateUnchanged {
                        Text(scheduled ? recoveryText("Choose a new day or turn off “Assign a date”.")
                                       : recoveryText("Turn on “Assign a date” to choose a day."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    Button(dinnerText("Preview calendar change"), action: prepare)
                        .buttonStyle(PrimaryAction())
                        .disabled(dateUnchanged || model.hasPendingSave).accessibilityIdentifier("mealRecovery.calendarPreview")
                }
            }
            if let error {
                Text(error).foregroundStyle(Theme.error).listRowBackground(Theme.errorSurface)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("mealRecovery.calendarError")
            }
        }
        .navigationTitle(dinnerText("Move this dinner"))
        .environment(\.timeZone, TimeZone(identifier: original.meal.timeZoneID) ?? .current)
        .disabled(model.saving)
        .onChange(of: model.journey?.revision) { _, _ in
            guard authorized, let review,
                  model.journey?.mealRecovery?.domain.contextChanges.contains(where: {
                      $0.request == review.domain.request
                  }) == true else { return }
            applied = true
            error = nil
        }
    }
    private var authorized: Bool {
        guard let draftAuthority, let current = currentAuthority() else { return false }
        return current == draftAuthority
    }
    private var dateUnchanged: Bool {
        do {
            let proposed = try DinnerEntry.date(date, zone: original.meal.timeZoneID, scheduled: scheduled)
            return proposed == original.meal.scheduledDay
        } catch { return false } // Keep Preview available to explain an invalid date.
    }
    private func dayLabel(_ day: MealDay?) -> String {
        day.map { DinnerWeekDate.label($0, locale: locale) } ?? dinnerText("Unscheduled")
    }
    @ViewBuilder private var preservedDeadline: some View {
        if let due = original.meal.due {
            PickupAmountRow(recoveryText("Needed by"), due.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened,
                timeZone: TimeZone(identifier: original.meal.timeZoneID) ?? .current)))
        } else {
            Label(recoveryText("Deadline unknown · timing remains conditional"), systemImage: "clock")
                .font(.subheadline).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func prepare() {
        do {
            guard authorized, let authority = currentAuthority(),
                  try model.recoveryDefinitions().first(where: { $0.meal.id == original.meal.id }) == original else {
                throw PickupMealRecoveryError.stale
            }
            let day = try DinnerEntry.date(date, zone: original.meal.timeZoneID, scheduled: scheduled)
            guard day != original.meal.scheduledDay else { return }
            review = try model.prepareRecoveryMove(occurrenceID: original.meal.id, to: day, operationID: UUID(), authority: authority)
            error = nil
        } catch { self.error = currentDinnerText("The dinner or access changed. Reopen it and review the date again.") }
    }
}
