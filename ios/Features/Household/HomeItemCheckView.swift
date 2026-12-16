import HouseholdClient
import SwiftUI
import UIKit

private func homeCheckText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "HomeItemChecks")
}

private extension HomeItemChecks.Answer {
    var label: String {
        switch self {
        case .enough: homeCheckText("Enough")
        case .low: homeCheckText("Low")
        case .unsure: homeCheckText("Unsure")
        }
    }
}

// Use the optional household supplied with adult handoffs. Standalone local
// shopping sheets and previews can omit it without introducing a new account.
struct HomeItemCheckLink: View {
    let item: String?
    @Environment(\.cookingHandoffHousehold) private var household

    var body: some View {
        if let household { HomeCheckEntry(household: household, item: item) }
    }
}

struct HomeCheckEntry: View {
    @ObservedObject var household: HouseholdModel
    var item: String? = nil

    var body: some View {
        if let shop = household.selectedRequestPickupID ?? household.projection?.shopId.flatMap(UUID.init(uuidString:)),
           let scope = household.adultRequestScope(shop: shop, capability: "home_item_checks"),
           item == nil || scope.role == "shopper" {
            NavigationLink {
                PrivateAdultRequestSurface(household: household, shopID: shop, capability: "home_item_checks",
                    unavailableMessage: homeCheckText("Open the current shared shop to check questions.")) { current in
                    if scope == current {
                        HomeItemCheckView(household: household, scope: scope, item: item)
                    }
                }
            } label: {
                if item == nil {
                    WorkingRouteLabel(homeCheckText("Checks at home"),
                        detail: scope.role == "shopper" ? homeCheckText("Ask one adult about a grocery and see their reply.")
                                                        : homeCheckText("Answer a private question from the shopper."),
                        systemImage: "bubble.left.and.bubble.right")
                } else {
                    Label(homeCheckText("Ask someone at home"), systemImage: "bubble.left.and.bubble.right")
                }
            }
            .accessibilityIdentifier(item == nil ? "homeCheck.inbox" : "homeCheck.item")
        }
    }
}

private struct HomeItemCheckView: View {
    @ObservedObject var household: HouseholdModel
    let scope: AdultRequestViewScope
    @State private var page: HomeItemChecks?
    @State private var item: String
    @State private var selected: UUID?
    @State private var askID = UUID()
    @State private var lifetime = UUID()
    @State private var working = false
    @State private var refreshing = false
    @State private var notice: String?
    @State private var withdrawing: HomeItemChecks.Check?

    init(household: HouseholdModel, scope: AdultRequestViewScope, item: String?) {
        self.household = household
        self.scope = scope
        _item = State(initialValue: item ?? "")
    }

    private var name: String { item.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var authorized: Bool {
        UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
            && household.adultRequestScope(shop: scope.shop, capability: "home_item_checks") == scope
    }

    var body: some View {
        WorkingForm {
            if let notice { Text(notice).accessibilityIdentifier("homeCheck.notice") }
            if let page, let deadline = page.deadline, deadline > Date() {
                ShopHeading(page.shopper ? homeCheckText("Ask someone at home") : homeCheckText("Checks at home"),
                            detail: homeCheckText("Questions expire in two hours. Replies leave your list and pantry unchanged."),
                            pose: .share)
                    .listRowInsets(EdgeInsets())
                if page.shopper { composer(page) }
                else {
                    LabeledContent(homeCheckText("Your member reference"), value: String(scope.member.uppercased().suffix(8)))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                }
                let match = page.existing(item: name)
                if let match { question(match, shopper: page.shopper) }
                ForEach(page.checks.filter { $0.id != match?.id }) { check in
                    question(check, shopper: page.shopper)
                }
                if !page.shopper && page.checks.isEmpty {
                    WorkingRecordHeading(homeCheckText("No open questions"),
                        detail: homeCheckText("Questions from the shopper appear here while this screen is open."),
                        systemImage: "bubble.left")
                }
            }
            Button { Task { await reload() } } label: {
                Label(homeCheckText("Refresh questions"), systemImage: "arrow.clockwise")
            }.disabled(working || refreshing)
            if (working || refreshing) && page == nil { ProgressView(homeCheckText("Checking household…")) }
        }
        .navigationTitle(homeCheckText("Checks at home"))
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: item) { _, _ in askID = UUID() }
        .onChange(of: selected) { _, _ in askID = UUID() }
        .task {
            await reload()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                if notice == nil && !working && withdrawing == nil { await reload() }
            }
        }
        .task(id: page?.validUntil) {
            guard let end = page?.deadline else { return }
            do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) } catch { return }
            guard page?.deadline == end else { return }
            page = nil
            withdrawing = nil
        }
        .alert(homeCheckText("Remove this question?"), isPresented: Binding(
            get: { withdrawing != nil }, set: { if !$0 { withdrawing = nil } }
        ), presenting: withdrawing) { check in
            Button(homeCheckText("Remove for both of us"), role: .destructive) {
                Task {
                    guard page?.checks.contains(check) == true else { return }
                    await perform { try await $0.withdrawHomeCheck(in: $1, id: check.id) }
                }
            }
            Button(homeCheckText("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(homeCheckText("This removes the question, reply and decision. Your list and pantry stay the same."))
        }
        .onDisappear { lifetime = UUID(); page = nil; withdrawing = nil; selected = nil; working = false; refreshing = false }
    }

    private func recipientName(_ adult: HomeItemChecks.Adult, in page: HomeItemChecks) -> String {
        let repeated = page.recipients.contains { $0.id != adult.id && $0.label.localizedCaseInsensitiveCompare(adult.label) == .orderedSame }
        return repeated ? adult.label + " · " + String(adult.id.uuidString.suffix(8)) : adult.label
    }

    @ViewBuilder private func composer(_ page: HomeItemChecks) -> some View {
        Section {
            if page.recipients.isEmpty {
                WorkingRecordHeading(homeCheckText("No adult available"),
                    detail: homeCheckText("An organizer can invite an adult contributor in People and invitations."),
                    systemImage: "person.badge.plus")
            } else {
                WorkingField(homeCheckText("One grocery")) {
                    TextField(homeCheckText("One grocery"), text: $item)
                        .textFieldStyle(WorkingInputStyle()).accessibilityIdentifier("homeCheck.name")
                }
                if page.existing(item: name) != nil {
                    Label(homeCheckText("Already asked. See the question below."), systemImage: "checkmark.bubble")
                } else {
                    Picker(homeCheckText("Ask privately"), selection: $selected) {
                        Text(homeCheckText("Choose an adult")).tag(UUID?.none)
                        ForEach(page.recipients) { adult in
                            Text(verbatim: recipientName(adult, in: page)).tag(Optional(adult.id))
                        }
                    }
                    if !name.isEmpty && !HomeItemChecks.validItem(name) {
                        Text(homeCheckText("Enter one line of up to 120 characters.")).foregroundStyle(Theme.error)
                    }
                    if let adult = page.recipients.first(where: { $0.id == selected }), HomeItemChecks.validItem(name) {
                        let display = recipientName(adult, in: page)
                        if display != adult.label {
                            Text(homeCheckText("Two adults share a name. Confirm the member reference shown on their Checks at home screen."))
                                .font(.subheadline)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            LabeledContent(homeCheckText("Only visible to"), value: display)
                            Text(verbatim: name).marketJournalTitle(.title3)
                            Text(homeCheckText("Do we have enough at home?"))
                            Text(homeCheckText("They’ll see your name and this item. Open Checks at home to see their reply."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        }.listRowBackground(DinnerTint.sage)
                        Button(homeCheckText("Send private question")) {
                            let id = askID, reviewed = name
                            Task {
                                guard askID == id, self.page?.recipients.contains(adult) == true else { return }
                                await perform { try await $0.askHomeCheck(in: $1, page: page, id: id, recipient: adult, item: reviewed) }
                                if self.page?.checks.contains(where: { $0.id == id }) == true { selected = nil }
                            }
                        }
                        .buttonStyle(PrimaryAction()).accessibilityIdentifier("homeCheck.send")
                        .disabled(refreshing)
                    }
                }
            }
        }
        .disabled(working)
    }

    @ViewBuilder private func question(_ check: HomeItemChecks.Check, shopper: Bool) -> some View {
        Section {
            HomeItemCheckCard(check: check, shopper: shopper,
                              adult: page.map { recipientName(check.adult, in: $0) } ?? check.adult.label)
            .listRowBackground(check.answer == nil ? DinnerTint.honey : DinnerTint.sage)
            if shopper, check.answer != nil {
                if let decision = check.decision {
                    Label(homeCheckText(decision == .buy ? "You chose to buy it" : "You chose to skip it"), systemImage: "checkmark.circle.fill")
                } else {
                    Text(homeCheckText("Save a private decision for this trip. Make any list changes separately."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    Button(homeCheckText("I’ll buy it")) { decide(.buy, check: check) }.disabled(refreshing)
                    Button(homeCheckText("I’ll skip it")) { decide(.skip, check: check) }.disabled(refreshing)
                }
            } else if !shopper, check.answer == nil {
                HomeCheckReply(refreshing: refreshing) { answer, count in
                    Task {
                        guard page?.checks.contains(check) == true else { return }
                        await perform { try await $0.replyHomeCheck(in: $1, check: check, answer: answer, count: count) }
                    }
                }
                .id(check.id)
            }
            if !shopper, let field = SharedMessageField(.homeItem, check.id.uuidString, 1, .item, check.item) {
                SharedSafetyButton(channel: household.sharedSafetyChannel(
                    sourceIsCurrent: { page?.checks.contains(check) == true },
                    afterBlock: { page = nil; await reload() }), fields: [field])
            }
            Button(homeCheckText("Remove question"), role: .destructive) { withdrawing = check }.disabled(refreshing)
        }
        .disabled(working)
    }

    private func decide(_ choice: HomeItemChecks.Decision, check: HomeItemChecks.Check) {
        Task {
            guard page?.checks.contains(check) == true else { return }
            await perform { try await $0.decideHomeCheck(in: $1, check: check, decision: choice) }
        }
    }

    private func reload() async { await perform(read: true) { try await $0.fetchHomeChecks(in: $1) } }

    @MainActor private func perform(read: Bool = false, _ action: (HouseholdService, AdultShopRequestSession) async throws -> HomeItemChecks) async {
        guard !working, !refreshing, authorized, let service = household.service, let projection = household.projection else { return }
        let start = lifetime
        if read { refreshing = true } else { working = true }
        defer { if start == lifetime { working = false; refreshing = false } }
        do {
            let session = try await service.adultShopRequestSession(projection, shopID: scope.shop)
            guard lifetime == start, authorized, !Task.isCancelled else { return }
            let result = try await action(service, session)
            guard lifetime == start, authorized, !Task.isCancelled else { return }
            guard let end = result.deadline, end > Date() else { throw ClientError.accessEnded }
            if page?.authorityEpoch != result.authorityEpoch || page?.recipients != result.recipients {
                selected = nil
                askID = UUID()
            }
            if let withdrawing, !result.checks.contains(withdrawing) { self.withdrawing = nil }
            page = result
            notice = nil
        } catch {
            guard start == lifetime, authorized, !Task.isCancelled else { return }
            page = nil
            withdrawing = nil
            selected = nil
            notice = AdultTaskAccess.notice(for: error) ?? homeCheckText("Couldn’t confirm the question. Refresh to see the latest reply before trying again.")
        }
    }
}

private struct HomeCheckReply: View {
    let refreshing: Bool
    let send: (HomeItemChecks.Answer, Int?) -> Void
    @State private var answer: HomeItemChecks.Answer?
    @State private var count = ""
    private var number: Int? {
        guard count.utf8.count <= 4, count.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(count)
    }

    var body: some View {
        Picker(homeCheckText("Your reply"), selection: $answer) {
            Text(homeCheckText("Choose a reply")).tag(HomeItemChecks.Answer?.none)
            ForEach(HomeItemChecks.Answer.allCases, id: \.self) { option in Text(option.label).tag(Optional(option)) }
        }.pickerStyle(.inline)
        WorkingField(homeCheckText("Count at home (optional)")) {
            TextField(homeCheckText("Count at home (optional)"), text: $count)
                .textFieldStyle(WorkingInputStyle()).keyboardType(.numberPad)
        }
        if !count.isEmpty && number == nil {
            Text(homeCheckText("Enter a whole number from 0 to 9999 or leave it blank.")).foregroundStyle(Theme.error)
        }
        Button(homeCheckText("Send reply to shopper")) {
            if let answer { send(answer, number) }
        }
        .buttonStyle(PrimaryAction())
        .disabled(refreshing || answer == nil || (!count.isEmpty && number == nil))
        .accessibilityIdentifier("homeCheck.reply")
    }
}

struct HomeItemCheckCard: View {
    let check: HomeItemChecks.Check
    let shopper: Bool
    let adult: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: check.item).marketJournalTitle(.title2).accessibilityAddTraits(.isHeader)
            Text(homeCheckText("Do we have enough at home?"))
            if let answer = check.answer, check.answered != nil {
                Label(answer.label, systemImage: "bubble.left.fill")
                    .font(.headline).foregroundStyle(Theme.action)
                if let count = check.count { fact(homeCheckText("Count at home"), count.formatted()) }
            } else if shopper {
                Label(homeCheckText("Waiting for a reply"), systemImage: "clock")
            }
            Divider()
            fact(homeCheckText(shopper ? "Asked" : "From"), adult)
            if let asked = check.asked {
                fact(homeCheckText("Sent"), asked.formatted(date: .abbreviated, time: .shortened))
            }
            if check.answer != nil, let time = check.answered {
                fact(homeCheckText("Answered"), time.formatted(date: .abbreviated, time: .shortened))
            }
            if let expiry = check.expiry {
                fact(homeCheckText("Expires"), expiry.formatted(date: .omitted, time: .shortened))
            }
        }
        .foregroundStyle(Theme.ink)
    }

    private func fact(_ title: String, _ value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(title).foregroundStyle(Theme.secondary).fixedSize()
                Spacer(minLength: 10)
                Text(verbatim: value).fontWeight(.semibold).fixedSize()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Theme.secondary)
                Text(verbatim: value).fontWeight(.semibold)
            }.fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}
