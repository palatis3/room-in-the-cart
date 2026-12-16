import SwiftUI
import HouseholdClient

struct DinnerAgreementEditor: View {
    let page: DinnerAgreementPage
    let send: (DinnerAgreementAction) -> Void

    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var type
    @State private var shortlist: DinnerShortlistDraft
    @State private var invitation: DinnerAgreementAction?
    @State private var ballot = DinnerBallot()
    @State private var roster = [DinnerAgreementNight]()
    @State private var confirmingWithdrawal = false
    @AccessibilityFocusState private var headingFocused: Bool

    init(page: DinnerAgreementPage, send: @escaping (DinnerAgreementAction) -> Void) {
        self.page = page
        self.send = send
        _shortlist = State(initialValue: DinnerShortlistDraft(dinners: page.dinners))
    }

    private var previewing: Bool { invitation != nil || !roster.isEmpty }

    var body: some View {
        JournalList {
            if let plan = page.agreement {
                if let rows = plan.proposal {
                    sharedRoster(plan, rows: rows)
                } else if page.shopper {
                    banner(agreementText("Waiting for a plan"),
                           agreementText("Your planner can pick dinners and offer to cook. You’ll review one plan here."), pose: .date)
                    shortlistSummary(ids: plan.occurrenceIds, days: plan.days, shopperDays: plan.shopperDays, expiry: plan.expiry)
                } else if roster.isEmpty {
                    ballotEditor(plan)
                } else {
                    rosterPreview
                }
                if !previewing {
                    Button(agreementText("Withdraw plan"), role: .destructive) { confirmingWithdrawal = true }
                        .accessibilityIdentifier("dinnerAgreement.withdraw")
                }
            } else if page.shopper {
                if let invitation, case let .shortlist(_, ids, days, shopperDays, expiry) = invitation {
                    banner(agreementText("Ready to ask?"),
                           agreementText("Your planner will see these dinners, dates and the nights you can cook."), pose: .book)
                    shortlistSummary(ids: ids, days: days, shopperDays: shopperDays, expiry: expiry)
                    Button(agreementText("Send dinner options")) { send(invitation) }
                        .buttonStyle(PrimaryAction(journal: true))
                        .accessibilityIdentifier("dinnerAgreement.send")
                    Button(agreementText("Edit options")) { self.invitation = nil }
                } else {
                    shortlistEditor
                }
            } else {
                banner(agreementText("Waiting for dinner options"),
                       agreementText("Your shopper can send a few ideas from the shared shop. Check back here to choose."), pose: .date)
            }
        }
        .id(previewing)
        .onChange(of: previewing) { _, _ in headingFocused = true }
        .confirmationDialog(agreementText("Withdraw this plan for both of you?"),
                            isPresented: $confirmingWithdrawal, titleVisibility: .visible) {
            Button(agreementText("Withdraw plan"), role: .destructive) { send(.withdraw) }
            Button(ht("Cancel"), role: .cancel) {}
        } message: {
            Text(agreementText("Both of you will lose this plan. Saved meals and groceries will stay as they are."))
        }
    }

    private func banner(_ title: String, _ detail: String, pose: DinnerPear.Pose) -> some View {
        Section {
            HistoryPanel(title, detail: detail, pose: pose, tint: pose == .checked ? DinnerTint.sage : DinnerTint.lavender)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($headingFocused)
        }
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func dayText(_ day: String) -> String {
        guard let date = sharedMealDate(day) else { return day }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("EEEE MMM d")
        return formatter.string(from: date)
    }

    private func dinnerLabel(_ meal: DinnerAgreementPage.Dinner) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: meal.label).font(.headline)
            HStack(spacing: 5) {
                if meal.fixedDay { Image(systemName: "lock.fill").accessibilityHidden(true) }
                Text(verbatim: localizedDate(meal))
            }
            .font(.subheadline).foregroundStyle(Theme.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func localizedDate(_ meal: DinnerAgreementPage.Dinner) -> String {
        let when = sharedMealScheduleText(meal.day, locale: locale)
        return meal.fixedDay ? agreementText("Fixed date") + " · " + when : when
    }

    @ViewBuilder private var shortlistEditor: some View {
        banner(agreementText("Which nights work?"),
               agreementText("Pick up to seven nights. Your schedule expires at midnight after the last dinner."), pose: .date)
        Section {
            DatePicker(agreementText("Start date"), selection: Binding(get: { shortlist.start }, set: {
                shortlist.reset(start: $0, dinners: page.dinners)
            }), in: shortlist.startRange, displayedComponents: .date)
                .environment(\.timeZone, calendar.timeZone)
                .environment(\.calendar, calendar)
                .accessibilityIdentifier("dinnerAgreement.start")
            ForEach(shortlist.week, id: \.self) { day in
                let title = dayText(day)
                choiceRow(title, picker: Picker(title, selection: Binding(
                    get: { shortlist.nights[day] ?? .skip },
                    set: { shortlist.set($0, day: day, dinners: page.dinners) }
                )) {
                    Text(agreementText("Skip")).tag(DinnerShortlistDraft.Night.skip)
                    Text(agreementText("Include")).tag(DinnerShortlistDraft.Night.plan)
                    Text(agreementText("I can cook")).tag(DinnerShortlistDraft.Night.cook)
                })
                .accessibilityIdentifier("dinnerAgreement.night." + day)
            }
        } header: { HistoryHeading(agreementText("Dinner nights"), symbol: "calendar") }

        Section {
            Text(agreementText("Choose up to 21 options. Include the original night for a dinner with a fixed date."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            ForEach(page.dinners) { dinner in
                Toggle(isOn: Binding(get: { shortlist.selected.contains(dinner.id) }, set: { selected in
                    if selected { shortlist.selected.insert(dinner.id) }
                    else { shortlist.selected.remove(dinner.id) }
                })) { dinnerLabel(dinner) }
                    .padding(.vertical, 3)
                    .disabled((dinner.fixedDay && !shortlist.days.contains(where: dinner.fits)) ||
                              (!shortlist.selected.contains(dinner.id) && shortlist.selected.count >= 21))
                    .accessibilityIdentifier("dinnerAgreement.option." + dinner.id.uuidString.lowercased())
            }
        } header: { HistoryHeading(agreementText("From the shared shop"), symbol: "fork.knife") }
        Button(agreementText("Preview invitation")) { invitation = shortlist.preview() }
            .buttonStyle(PrimaryAction(journal: true))
            .disabled(shortlist.days.isEmpty || shortlist.selected.isEmpty)
            .accessibilityIdentifier("dinnerAgreement.preview")
    }

    @ViewBuilder private func choiceRow<Choices: View>(_ title: String, picker: Choices) -> some View {
        if type >= .xxLarge {
            picker.pickerStyle(.menu).frame(minHeight: 44)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title).font(.headline).accessibilityHidden(true)
                picker.pickerStyle(.segmented).labelsHidden().frame(minHeight: 44)
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder private func shortlistSummary(ids: [UUID], days: [String], shopperDays: [String], expiry: Date?) -> some View {
        Section {
            if let planner = page.plannerAdult { LabeledContent(agreementText("Planner"), value: planner.label) }
            expiryRow(expiry)
        }
        Section {
            ForEach(days, id: \.self) { day in
                LabeledContent(dayText(day), value: shopperDays.contains(day) ?
                               agreementText("I can cook") : agreementText("Open"))
            }
        } header: { HistoryHeading(agreementText("Dinner nights"), symbol: "calendar") }
        Section {
            ForEach(page.dinners.filter { ids.contains($0.id) }) { dinnerLabel($0) }
        } header: { HistoryHeading(agreementText("Dinner options"), symbol: "fork.knife") }
    }

    @ViewBuilder private func expiryRow(_ expiry: Date?) -> some View {
        if let expiry {
            LabeledContent(agreementText("Visible until"), value: expiry.formatted(date: .abbreviated, time: .shortened))
                .accessibilityIdentifier("dinnerAgreement.expires")
        }
    }

    @ViewBuilder private func ballotEditor(_ plan: DinnerAgreementPage.Agreement) -> some View {
        banner(agreementText("Choose in private"),
               agreementText("Your answers stay on this iPhone while you decide. You’ll share just the plan you review."), pose: .cook)
        Section {
            LabeledContent(agreementText("Shopper"), value: page.shopperAdult.label)
            expiryRow(plan.expiry)
            ForEach(plan.days, id: \.self) { day in
                Toggle(isOn: Binding(get: { ballot.available.contains(day) }, set: { yes in
                    if yes { ballot.available.insert(day) } else { ballot.available.remove(day) }
                })) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: dayText(day)).font(.headline)
                        Text(agreementText(plan.shopperDays.contains(day) ? "Shopper can cook" : "Open"))
                            .foregroundStyle(Theme.secondary).font(.subheadline)
                    }
                }
                .frame(minHeight: 44)
                .accessibilityLabel(dayText(day) + " · " + agreementText("I can cook"))
                .accessibilityHint(agreementText(plan.shopperDays.contains(day) ? "Shopper can cook" : "Open"))
                .accessibilityIdentifier("dinnerAgreement.cook." + day)
            }
        } header: { HistoryHeading(agreementText("I can cook"), symbol: "calendar.badge.checkmark") }
        Section {
            Text(agreementText("Choose Yes or Pass for each dinner. A pass keeps that meal out of the plan."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            ForEach(page.dinners) { dinner in
                VStack(alignment: .leading, spacing: 5) {
                    dinnerLabel(dinner)
                    let picker = Picker(dinner.label, selection: Binding(
                        get: { ballot.votes[dinner.id] ?? .undecided },
                        set: { ballot.votes[dinner.id] = $0 }
                    )) {
                        Text(agreementText("Decide")).tag(DinnerBallot.Vote.undecided)
                        Text(agreementText("Yes")).tag(DinnerBallot.Vote.yes)
                        Text(agreementText("Pass")).tag(DinnerBallot.Vote.pass)
                    }
                    if type >= .xxLarge {
                        picker.pickerStyle(.menu).labelsHidden().frame(minHeight: 44)
                    } else {
                        picker.pickerStyle(.segmented).labelsHidden().frame(minHeight: 44)
                    }
                }
                .accessibilityIdentifier("dinnerAgreement.vote." + dinner.id.uuidString.lowercased())
            }
        } header: { HistoryHeading(agreementText("Private choices"), symbol: "lock.fill") }
        Button(agreementText("Preview a plan")) { roster = ballot.suggest(page) ?? [] }
            .buttonStyle(PrimaryAction(journal: true))
            .disabled(!ballot.reviewed(page))
            .accessibilityIdentifier("dinnerAgreement.resolve")
    }

    @ViewBuilder private var rosterPreview: some View {
        banner(agreementText("Your proposed week"),
               agreementText("Check the cooks and backups. Only these nights and their assignments will be sent."), pose: .book)
        rosterSection(roster, editable: true)
        Button(agreementText("Send plan to shopper")) {
            if let action = ballot.proposal(roster, page: page) { send(action) }
        }
        .buttonStyle(PrimaryAction(journal: true))
        .disabled(ballot.proposal(roster, page: page) == nil)
        .accessibilityIdentifier("dinnerAgreement.propose")
        Button(agreementText("Change private choices")) { roster = [] }
    }

    @ViewBuilder private func sharedRoster(_ plan: DinnerAgreementPage.Agreement, rows: [DinnerAgreementNight]) -> some View {
        if plan.approved {
            banner(agreementText("Dinner plan agreed"),
                   agreementText("Your cooking schedule is saved here. Meal dates and groceries stay unchanged."), pose: .checked)
        } else if page.shopper {
            banner(agreementText("Review your week"),
                   agreementText("Approving saves this cooking schedule here. Meal dates and groceries stay unchanged."), pose: .book)
        } else {
            banner(agreementText("Plan sent"),
                   agreementText("Your shopper can approve this schedule. You can withdraw it to start again."), pose: .checked)
        }
        rosterSection(rows, editable: false)
        if page.shopper && !plan.approved {
            Button(agreementText("Approve cooking schedule")) { send(.approve) }
                .buttonStyle(PrimaryAction(journal: true))
                .accessibilityIdentifier("dinnerAgreement.approve")
        }
    }

    private func rosterSection(_ rows: [DinnerAgreementNight], editable: Bool) -> some View {
        let claimed = rows.filter { $0.cookId != nil }.count
        return Section {
            expiryRow(page.agreement?.expiry)
            ProgressView(value: Double(claimed), total: Double(rows.count)) {
                Text(verbatim: String(format: agreementText("Cooks assigned · %d of %d"), claimed, rows.count))
            }
            .padding(.vertical, 4)
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: dayText(row.day)).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondary)
                    if let meal = page.dinners.first(where: { $0.id == row.occurrenceId }), let cook = row.cookId {
                        Text(verbatim: meal.label).font(.headline)
                        Label(assignedCook(for: cook), systemImage: "person.fill")
                    } else if let fallback = row.fallback {
                        Label(fallback.title, systemImage: "arrow.triangle.branch").font(.headline)
                        Text(agreementText("Backup")).font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    if editable { editMenu(row, rows: rows) }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: editable ? .contain : .combine)
                .accessibilityIdentifier("dinnerAgreement.assignment." + row.day)
            }
        } header: { HistoryHeading(agreementText("Cooking schedule"), symbol: "person.2") }
    }

    private func assignedCook(for id: UUID) -> String {
        let shopper = id == page.shopperAdult.id
        let label = shopper ? page.shopperAdult.label : page.plannerAdult?.label ?? ""
        let role = agreementText(shopper ? "Shopper" : "Planner")
        return label + " · " + role
    }

    private func editMenu(_ row: DinnerAgreementNight, rows: [DinnerAgreementNight]) -> some View {
        let cooks = ballot.cooks(on: row.day, page: page)
        let meals = ballot.alternatives(on: row.day, in: rows, page: page)
        return Menu {
            if !cooks.isEmpty {
                ForEach(meals) { meal in
                    Section(meal.label + " · " + localizedDate(meal)) {
                        ForEach(cooks) { cook in
                            Button(assignedCook(for: cook.id)) {
                                replace(.init(day: row.day, occurrenceId: meal.id, cookId: cook.id))
                            }
                        }
                    }
                }
            }
            Section(agreementText("Backup")) {
                ForEach(DinnerAgreementNight.Fallback.allCases, id: \.self) { option in
                    Button(option.title) { replace(.init(day: row.day, fallback: option)) }
                }
            }
        } label: {
            Label(agreementText("Change"), systemImage: "arrow.left.arrow.right").frame(minHeight: 44)
        }
        .accessibilityLabel(agreementText("Change") + " · " + dayText(row.day))
        .accessibilityIdentifier("dinnerAgreement.change." + row.day)
    }

    private func replace(_ row: DinnerAgreementNight) {
        guard let position = roster.firstIndex(where: { $0.day == row.day }) else { return }
        roster[position] = row
    }
}

private extension DinnerAgreementNight.Fallback {
    var title: String {
        switch self {
        case .leftovers: return agreementText("Use leftovers")
        case .noCook: return agreementText("No-cook dinner")
        case .takeout: return agreementText("Order takeout")
        }
    }
}
