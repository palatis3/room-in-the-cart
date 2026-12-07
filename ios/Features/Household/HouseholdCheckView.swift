import HouseholdClient
import SwiftUI

func checkText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "AdultChecks")
}

extension AdultCheckAnswer {
    var reviewPrompt: String {
        switch self {
        case .home: "Include this adult when you review dinner portions."
        case .latePlate: "Set aside a dinner portion for later. Check which portions are already reserved for lunch."
        case .out: "Review how many people are eating. Keep any portions already promised for lunch."
        case .enough: "Check the amount you plan to buy against what’s at home."
        case .low: "Review whether the planned packs will cover what you need."
        case .cannotCheck: "The amount at home is still unknown. You can leave the grocery on your list."
        }
    }
    var label: String {
        switch self {
        case .home: checkText("Eating with you")
        case .latePlate: checkText("Save me a plate")
        case .out: checkText("Eating elsewhere")
        case .enough: checkText("Enough")
        case .low: checkText("Running low")
        case .cannotCheck: checkText("Can’t check")
        }
    }
}

enum AdultTaskAccess {
    static func notice(for error: Error) -> String? {
        if let publication = sharedPublicationNotice(error) { return publication }
        switch error as? ClientError {
        case .service(403, "membership_inactive", _, _):
            return checkText("This trip needs an active Household seat and access to the selected shop.")
        case .service(503, "billing_unavailable", _, _):
            return checkText("We couldn’t check your planning seat. Refresh in a moment.")
        case .accessEnded, .sessionNeeded, .service(404, _, _, _), .service(403, _, _, _):
            return checkText("The shopper or your access may have changed. Refresh the household and check the selected pickup.")
        default:
            return nil
        }
    }
}

struct HouseholdCheckLink: View {
    @ObservedObject var household: HouseholdModel
    var dinner: UUID? = nil

    var body: some View {
        if let shop = household.selectedRequestPickupID ?? household.projection?.shopId.flatMap(UUID.init(uuidString:)),
           household.adultRequestScope(shop: shop, capability: "adult_checks") != nil {
            NavigationLink {
                PrivateAdultRequestSurface(household: household, shopID: shop, capability: "adult_checks") { scope in
                    HouseholdCheckView(household: household, scope: scope, dinner: dinner)
                }
            } label: {
                if dinner == nil {
                    WorkingRouteLabel(checkText("Dinner and cupboard questions"),
                        detail: checkText("Who’s eating? Is there enough of an ingredient at home?"),
                        systemImage: "bubble.left.and.bubble.right")
                } else {
                    Label(checkText("Ask who’s eating this dinner"), systemImage: "bubble.left.and.bubble.right")
                }
            }.accessibilityIdentifier("household.adultChecks")
        }
    }
}

private struct HouseholdCheckView: View {
    @ObservedObject var household: HouseholdModel
    let scope: AdultRequestViewScope
    let dinner: UUID?
    @State private var page: AdultCheckPage?
    @State private var loading = false
    @State private var message: String?
    @State private var lifetime = UUID()
    @State private var kind = AdultCheckKind.attendance
    @State private var selected: UUID?
    @State private var pendingAsk: Ask?
    @State private var pendingReply: Reply?
    @State private var withdrawing: AdultCheckPage.Check?
    @State private var observedExpiry = false
    @State private var grocery: SharedGroceryTarget?
    @State private var dinnerReview: AdultCheckPage.Check?
    @State private var preparedShopReview = false
    @State private var showingShopReview = false
    @State private var reviewPacks = false
    private func quantityText(_ quantity: AdultCheckPage.Quantity) -> String {
        let number = Decimal(string: quantity.value, locale: Locale(identifier: "en_US_POSIX"))
        let value = number?.formatted(.number.locale(locale)) ?? quantity.value
        if quantity.unit == "count" { return value }
        return value + " " + checkText(quantity.unit)
    }

    private struct Reply: Identifiable {
        let check: AdultCheckPage.Check
        let answer: AdultCheckAnswer
        var id: UUID { check.id }
    }
    @Environment(\.locale) private var locale

    private struct ReplyForm: View {
        let title: String
        let reply: Reply
        let loading: Bool
        let cancel: () -> Void
        let send: (AdultCheckAnswer, AdultCheckPage.Quantity?) -> Void
        @State private var answer: AdultCheckAnswer
        @Environment(\.locale) private var locale
        @State private var amount = ""
        @State private var unit = "count"
        private let units = ["count", "gram", "kilogram", "milliliter", "liter"]
        private var quantity: AdultCheckPage.Quantity? {
            let text = amount.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = text.replacingOccurrences(of: locale.decimalSeparator ?? ".", with: ".")
            guard normalized.range(of: #"^[0-9]{1,6}(\.[0-9]{1,3})?$"#, options: .regularExpression) != nil,
                  let number = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX")), number > 0 else { return nil }
            return .init(value: NSDecimalNumber(decimal: number).stringValue, unit: unit)
        }

        init(title: String, reply: Reply, loading: Bool, cancel: @escaping () -> Void,
             send: @escaping (AdultCheckAnswer, AdultCheckPage.Quantity?) -> Void) {
            self.title = title
            self.reply = reply
            self.loading = loading
            self.cancel = cancel
            self.send = send
            _answer = State(initialValue: reply.answer)
        }

        var body: some View {
            WorkingForm {
                Text(verbatim: title).marketJournalTitle(.title2).privacySensitive()
                if let previous = reply.check.answer {
                    LabeledContent(checkText("Previous reply"), value: previous.label)
                    Text(checkText("The shopper will see both replies and can review your change."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    Picker(checkText("Your reply"), selection: $answer) {
                        ForEach([AdultCheckAnswer.home, .latePlate, .out], id: \.self) { option in
                            Text(option.label).tag(option)
                        }
                    }.pickerStyle(.inline)
                } else {
                    LabeledContent(checkText("Reply"), value: answer.label)
                }
                if answer == .enough || answer == .low {
                    Text(checkText("Only your reply, including any amount you enter, goes to the shopper."))
                    WorkingField(checkText("Amount on hand (optional)")) {
                        TextField(checkText("Amount on hand (optional)"), text: $amount)
                            .textFieldStyle(WorkingInputStyle()).keyboardType(.decimalPad)
                    }
                    if !amount.isEmpty {
                        Picker(checkText("Unit"), selection: $unit) {
                            ForEach(units, id: \.self) { Text(checkText($0)).tag($0) }
                        }
                        if quantity == nil { Text(checkText("Enter a positive amount or leave it blank.")) }
                    }
                }
                if answer == .cannotCheck {
                    Text(checkText("The shopper will know the amount is still unknown."))
                }
                Text(checkText("Replies leave portions, groceries and pantry amounts unchanged."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                Button(checkText(reply.check.answer == nil ? "Send reply" : "Send updated reply")) {
                    send(answer, quantity)
                }.buttonStyle(PrimaryAction()).disabled(loading || (!amount.isEmpty && quantity == nil) || reply.check.answer == answer)
                Button(checkText("Cancel"), action: cancel)
            }.navigationTitle(checkText("Review reply"))
        }
    }

    private struct Ask {
        let id, source, recipient: UUID
        let kind: AdultCheckKind
        let shopRevision, authorityEpoch, pairRevision: Int
        let expires: Date
    }

    var body: some View {
        WorkingForm {
            if let page, let deadline = page.deadline, deadline > Date() {
                if page.shopper {
                    compose(page)
                } else {
                    WorkingRecordHeading(checkText("Questions from the shopper"),
                        detail: checkText("Replies leave portions, groceries and pantry amounts unchanged."),
                        systemImage: "bubble.left.and.bubble.right")
                }
                if observedExpiry {
                    Label(checkText("A question expired. It no longer accepts replies."), systemImage: "clock")
                        .accessibilityIdentifier("adultChecks.expired")
                }
                let checks = page.checks.filter { dinner == nil || ($0.kind == .attendance && $0.sourceId == dinner) }
                Section(checkText("Questions for this trip")) {
                    if checks.isEmpty { Text(checkText("No questions for this trip yet.")) }
                    ForEach(checks) { check in
                        if let expiry = check.deadline, expiry > Date() {
                            checkRow(check, page: page)
                        }
                    }
                }
            }
            if let message { Text(message).accessibilityIdentifier("adultChecks.notice") }
            if loading { ProgressView(checkText("Checking household…")) }
            else { Button(checkText("Refresh questions")) { Task { await reload() } } }
        }
        .navigationTitle(checkText("Dinner and cupboard questions"))
        .task {
            await reload()
            while !Task.isCancelled {
                let now = Date()
                let earliestExpiry = page?.checks.compactMap(\.deadline).filter { $0 > now }.min()
                let deadline = [earliestExpiry, page?.deadline].compactMap { $0 }.min()
                // Renew the short access lease before it interrupts someone typing a reply.
                if let deadline, deadline.timeIntervalSince(now) <= 10, deadline > now, !loading {
                    Task { await reload() }
                }
                let wait = deadline.map { max(0.1, $0.timeIntervalSince(now)) } ?? 10
                do { try await Task.sleep(for: .seconds(min(10, wait))) } catch { return }
                if let current = page?.deadline, current <= Date() {
                    if page?.checks.contains(where: { ($0.deadline ?? .distantFuture) <= Date() }) == true {
                        observedExpiry = true
                    }
                    self.page = nil
                    pendingReply = nil; withdrawing = nil; dinnerReview = nil
                    await reload()
                }
            }
        }
        .navigationDestination(isPresented: $showingShopReview) { HouseholdShopView(model: household, reviewPreparedPacks: reviewPacks) }
        .sheet(item: $grocery, onDismiss: {
            if preparedShopReview {
                preparedShopReview = false
                showingShopReview = true
            }
        }) { target in
            NavigationStack {
                SharedGroceryLineView(household: household, target: target) {
                    reviewPacks = true
                    preparedShopReview = true
                    grocery = nil
                }
            }
        }
        .sheet(item: $dinnerReview, onDismiss: {
            if preparedShopReview {
                preparedShopReview = false
                showingShopReview = true
            }
        }) { dinner in
            NavigationStack {
                SharedMealChangesView(household: household, selectedDinner: .attendance(dinner.sourceId, dinner.attendanceBasis), onReviewOpened: {
                    reviewPacks = false
                    preparedShopReview = true
                    dinnerReview = nil
                }).toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(checkText("Cancel")) { dinnerReview = nil }
                    }
                }
            }.task {
                if let shop = household.sharedShop, shop.shop == nil { await shop.load() }
            }
        }
        .sheet(item: $pendingReply) { reply in
            NavigationStack {
                ReplyForm(title: title(reply.check.label, day: reply.check.day), reply: reply, loading: loading,
                          cancel: { pendingReply = nil }) { answer, observed in
                    pendingReply = nil
                    Task {
                        if reply.check.answer != nil {
                            await perform { try await $0.correctAttendance(in: $1, check: reply.check, answer: answer) }
                        } else {
                            await perform { try await $0.answerAdultCheck(in: $1, check: reply.check, answer: answer, quantity: observed) }
                        }
                    }
                }
            }.privacySensitive()
        }
        .alert(checkText("Withdraw this question?"), isPresented: Binding(
            get: { withdrawing != nil }, set: { if !$0 { withdrawing = nil } }
        ), presenting: withdrawing) { check in
            Button(checkText("Withdraw question"), role: .destructive) {
                Task {
                    guard let page, let expiry = page.deadline, expiry > Date(),
                          page.checks.contains(where: { $0.id == check.id && $0.answeredAt == check.answeredAt }) else { return }
                    await perform { try await $0.withdrawAdultCheck(in: $1, id: check.id) }
                }
            }
            Button(checkText("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(checkText("This removes the question and any reply for both of you. Groceries and portions stay the same."))
        }
        .onDisappear {
            lifetime = UUID(); page = nil; selected = nil; pendingAsk = nil
            pendingReply = nil; withdrawing = nil; observedExpiry = false; loading = false
        }
    }

    @ViewBuilder private func compose(_ page: AdultCheckPage) -> some View {
        Section(checkText("Ask the other adult")) {
            if let recipient = page.recipient {
                WorkingRecordHeading(recipient.label,
                    detail: checkText("Only this adult receives your question. You decide whether to change portions or groceries."),
                    systemImage: "person.2")
                    .privacySensitive()
                if dinner == nil {
                    Picker(checkText("Question"), selection: $kind) {
                        Text(checkText("Who’s eating?")).tag(AdultCheckKind.attendance)
                        Text(checkText("Check one ingredient")).tag(AdultCheckKind.cupboard)
                    }.onChange(of: kind) { _, _ in selected = nil; pendingAsk = nil }
                }
                let choices = (kind == .attendance ? page.dinners : page.items).filter { dinner == nil || $0.id == dinner }
                if choices.isEmpty {
                    Text(checkText(dinner != nil ? "This dinner is no longer available for a question." : (kind == .attendance ? "Add a dinner to the shared shop first." : "Add an item to the shared shop first.")))
                } else {
                    if let dinner, let item = choices.first(where: { $0.id == dinner }) {
                        Text(verbatim: title(item.label, day: item.day)).font(.headline)
                    } else {
                        Picker(checkText(kind == .attendance ? "Dinner" : "Grocery"), selection: $selected) {
                            Text(checkText("Choose one")).tag(UUID?.none)
                            ForEach(choices) { choice in
                                Text(verbatim: title(choice.label, day: choice.day)).tag(Optional(choice.id))
                            }
                        }
                    }
                    if let item = choices.first(where: { $0.id == (dinner ?? selected) }) {
                        if let packs = item.shoppingPacks { LabeledContent(checkText("Packs on the shopping list"), value: packs.formatted()) }
                        Text(checkText(kind == .attendance ? "Ask whether to count one dinner portion. The question expires in 24 hours." : "Ask about this ingredient only. The question expires in two hours."))
                        if page.checks.contains(where: { $0.kind == kind && $0.sourceId == item.id }) {
                            Text(checkText("You’ve already asked about this. See the question below."))
                        } else {
                            Button(checkText("Send question")) { ask(page, item: item, recipient: recipient.id) }
                                .disabled(loading).accessibilityIdentifier("adultChecks.send")
                        }
                    }
                }
            } else {
                WorkingRecordHeading(checkText("No one available to answer"),
                    detail: checkText("Both adults need a planning seat and access to this pickup. You can still review groceries yourself."),
                    systemImage: "person.2")
                    .accessibilityIdentifier("adultChecks.noRecipient")
            }
        }
    }

    private func title(_ label: String, day: String?) -> String {
        guard let day else { return label }
        return label + " · " + sharedMealScheduleText(day, locale: locale)
    }

    @ViewBuilder private func checkRow(_ check: AdultCheckPage.Check, page: AdultCheckPage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title(check.label, day: check.day)).marketJournalTitle(.title3)
                .accessibilityAddTraits(.isHeader)
            if !page.shopper {
                Text(checkText(check.kind == .attendance ? "Will you be eating this dinner?" : "Is there enough of this ingredient at home?"))
            } else {
                Text(checkText(check.kind == .attendance ? "Who’s eating?" : "Check one ingredient"))
                    .foregroundStyle(Theme.secondary)
            }
            if let packs = check.shoppingPacks { LabeledContent(checkText("Packs on the shopping list"), value: packs.formatted()) }
            if let expiry = check.deadline { LabeledContent(checkText("Expires"), value: expiry.formatted(date: .abbreviated, time: .shortened)) }
            if let answer = check.answer {
                if let previous = check.previousAnswer {
                    LabeledContent(checkText("Previous reply"), value: previous.label)
                }
                LabeledContent(checkText("Reply"), value: answer.label)
                if let time = check.answeredAt.flatMap(serviceDate) {
                    LabeledContent(checkText("Received"), value: time.formatted(date: .abbreviated, time: .shortened))
                }
                if !page.shopper, check.attendanceBasis != nil {
                    Button { pendingReply = Reply(check: check, answer: answer) } label: {
                        checkAction("Change my reply")
                    }.accessibilityIdentifier("adultChecks.correct")
                    if check.previousAnswer != nil {
                        Text(checkText("The shopper can review your updated reply."))
                    }
                }
                if let q = check.quantity { LabeledContent(checkText("Amount at home"), value: quantityText(q)) }
                if page.shopper {
                    if let recipient = page.recipient { LabeledContent(checkText("Reply from"), value: recipient.label) }
                    Text(checkText(answer.reviewPrompt))
                    if check.kind == .attendance, household.sharedMealChangeScope != nil {
                        Button { dinnerReview = check } label: { checkAction("Review this dinner") }
                            .buttonStyle(.bordered)
                    } else if check.kind == .cupboard, household.sharedShop?.canManage == true, let answered = check.answeredAt {
                        Button {
                            grocery = SharedGroceryTarget(shopID: page.shopId, rowID: check.sourceId,
                                revision: page.shopRevision, authorityEpoch: page.authorityEpoch,
                                reply: .init(id: check.id, pairRevision: page.pairRevision, answeredAt: answered))
                        } label: { checkAction("Review this grocery") }
                        .buttonStyle(.bordered).accessibilityIdentifier("adultChecks.openGrocery")
                    } else if check.kind == .attendance, household.sharedShop?.canManage == true {
                        NavigationLink(checkText("Review shared groceries")) { HouseholdShopView(model: household) }
                    }
                    if check.reviewed { Label(checkText("Reply reviewed"), systemImage: "checkmark.circle") }
                    else {
                        Text(checkText("Marking a reply reviewed leaves portions and groceries unchanged."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                        Button {
                            Task { await perform { try await $0.reviewAdultCheck(in: $1, check: check) } }
                        } label: { checkAction("Mark reply reviewed") }
                        .buttonStyle(.borderless)
                    }
                }
            } else if check.canAnswer {
                let answers: [AdultCheckAnswer] = check.kind == .attendance ? [.home, .latePlate, .out] : [.enough, .low, .cannotCheck]
                ForEach(answers, id: \.rawValue) { answer in
                    Button { pendingReply = Reply(check: check, answer: answer) } label: {
                        Text(answer.label).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }.buttonStyle(.bordered)
                }
            } else { Text(checkText("Waiting for a reply")) }
            Button(role: .destructive) { withdrawing = check } label: {
                checkAction("Withdraw question")
            }
            .buttonStyle(.borderless).accessibilityIdentifier("adultChecks.withdraw")
        }.disabled(loading)
    }

    private func checkAction(_ key: String) -> some View {
        Text(checkText(key))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }

    private func ask(_ page: AdultCheckPage, item: AdultCheckPage.Choice, recipient: UUID) {
        let request: Ask
        if let old = pendingAsk, old.source == item.id, old.recipient == recipient, old.kind == kind,
           old.shopRevision == page.shopRevision, old.pairRevision == page.pairRevision,
           old.authorityEpoch == page.authorityEpoch, old.expires > Date() { request = old }
        else {
            request = Ask(id: UUID(), source: item.id, recipient: recipient, kind: kind,
                          shopRevision: page.shopRevision, authorityEpoch: page.authorityEpoch, pairRevision: page.pairRevision,
                          expires: Date().addingTimeInterval(kind == .attendance ? 86400 : 7200))
            pendingAsk = request
        }
        Task {
            await perform { service, session in
                try await service.askAdultCheck(in: session, page: page, id: request.id, kind: request.kind, source: request.source, expires: request.expires)
            }
            if self.page?.checks.contains(where: { $0.id == request.id }) == true {
                pendingAsk = nil; selected = nil; observedExpiry = false
            }
        }
    }

    private func reload() async { await perform { try await $0.fetchAdultChecks(in: $1) } }

    @MainActor private func perform(_ action: (HouseholdService, AdultShopRequestSession) async throws -> AdultCheckPage) async {
        guard !loading, let service = household.service, let projection = household.projection,
              household.adultRequestScope(shop: scope.shop, capability: "adult_checks") == scope else { return }
        let started = lifetime
        loading = true; message = nil
        defer { if lifetime == started { loading = false } }
        do {
            let session = try await service.adultShopRequestSession(projection, shopID: scope.shop)
            let result = try await action(service, session)
            guard lifetime == started, UIApplication.shared.isProtectedDataAvailable, UIApplication.shared.applicationState == .active,
                  household.adultRequestScope(shop: scope.shop, capability: "adult_checks") == scope else { return }
            guard let valid = result.deadline, valid > Date() else { throw ClientError.accessEnded }
            if let page, page.pairRevision != result.pairRevision || page.authorityEpoch != result.authorityEpoch ||
                page.shopRevision != result.shopRevision || page.recipient?.id != result.recipient?.id {
                selected = nil; pendingAsk = nil; pendingReply = nil; withdrawing = nil; dinnerReview = nil
                message = checkText("The pickup or the adults changed. Check who can answer before asking again.")
            }
            if let withdrawing, !result.checks.contains(where: { $0.id == withdrawing.id && $0.answeredAt == withdrawing.answeredAt }) {
                self.withdrawing = nil
            }
            page = result
            if let dinnerReview, !result.checks.contains(where: { $0.id == dinnerReview.id && $0.answeredAt == dinnerReview.answeredAt }) {
                self.dinnerReview = nil
                message = checkText("The dinner reply changed. Review the latest answer.")
            }
            if let reply = pendingReply, !result.checks.contains(where: {
                $0.id == reply.id && (reply.check.answer == nil ? $0.canAnswer : $0.attendanceBasis == reply.check.attendanceBasis)
            }) {
                pendingReply = nil
            }
        } catch {
            guard lifetime == started else { return }
            page = nil
            pendingReply = nil; withdrawing = nil
            dinnerReview = nil
            if let problem = AdultTaskAccess.notice(for: error) {
                pendingAsk = nil; selected = nil
                message = problem
            } else if case ClientError.service(409, _, _, _) = error {
                message = checkText("The question changed. Refresh to see the latest reply.")
            } else {
                message = checkText("Couldn’t confirm the latest questions. Refresh before trying again.")
            }
        }
    }
}
