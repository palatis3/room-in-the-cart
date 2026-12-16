import SwiftUI
import HouseholdClient

func agreementText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "DinnerAgreement")
}

struct DinnerAgreementView: View {
    @ObservedObject var household: HouseholdModel
    let scope: SharedMealChangeScope
    @Environment(\.scenePhase) private var scene
    var access = SharedWeekAccess()

    private enum SetupRoute: Hashable { case membership, access, shop }
    private struct Review: Identifiable {
        let id: UUID
        let session: DinnerAgreementSession
        let page: DinnerAgreementPage
    }
    @State private var review: Review?
    @State private var reviewedSeat: SharedWeekSeat?
    @State private var generation = UUID()
    @State private var working = false
    @State private var notice: String?

    private var inScope: Bool {
        household.sharedMealChangeScope == scope && household.membershipSession != nil &&
        household.projection?.capabilities.contains("dinner_agreement") == true &&
        household.projection?.selectionRequired != true
    }
    private var seat: SharedWeekSeat? { inScope ? access.seat(in: household) : nil }

    var body: some View {
        Group {
            if scene != .active || !inScope {
                Text(ht("Planning access changed or expired. Reconnect and review again."))
            } else if seat == nil {
                JournalList {
                    Text(savedWeekText("An active Household planning seat is required. Check membership and refresh the week."))
                    Button(agreementText("Check access")) { Task { await access.verify(in: household) } }
                    membershipLink
                }
            } else if let review, reviewedSeat == seat, let end = review.page.deadline, end > Date() {
                if review.page.phase != .draft && review.page.agreement == nil {
                    JournalList {
                        HistoryPanel(agreementText("No agreed schedule"),
                            detail: agreementText("Only schedules approved before shopping started are available here."),
                            pose: .date)
                    }
                } else if review.page.phase == .draft && (review.page.plannerAdult == nil ||
                          (review.page.shopper && !review.page.dinners.contains { !$0.fixedDay || $0.day != nil })) {
                    setup(review.page)
                } else {
                    DinnerAgreementEditor(page: review.page) { action in
                        Task { await run(action, reviewID: review.id) }
                    }
                    .id(review.id)
                }
            } else if let notice {
                JournalList {
                    Text(verbatim: notice).accessibilityIdentifier("dinnerAgreement.notice")
                    Button(agreementText("Refresh plan")) { Task { await run() } }
                }
            } else { ProgressView(agreementText("Checking dinner plans…")) }
        }
        .privacySensitive()
        .disabled(working)
        .navigationTitle(agreementText("Agree on dinners"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: SetupRoute.self) { route in
            if inScope {
                switch route {
                case .membership: MembershipEntryView(household: household, origin: .tool(.agreement))
                case .access: SharedMealMovesView(household: household)
                case .shop: HouseholdShopView(model: household)
                }
            }
        }
        .toolbar {
            if seat != nil, review != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    if working { ProgressView() }
                    else {
                        Button(agreementText("Refresh plan"), systemImage: "arrow.clockwise") {
                            Task { await run() }
                        }
                        .accessibilityIdentifier("dinnerAgreement.refresh")
                    }
                }
            }
        }
        .task(id: access.deadline(in: household)) { await access.observeExpiry(in: household) }
        .task(id: seat) {
            clear()
            reviewedSeat = seat
            if seat != nil { await run() }
        }
        .task(id: review?.page.deadline) {
            // Renew the short read lease while the screen is visible. Preserve an
            // unfinished private ballot only across an identical, authorized read.
            guard let end = review?.page.deadline, let id = review?.id else { return }
            let delay = end.timeIntervalSinceNow
            guard delay > 15 else { return }
            do { try await Task.sleep(for: .seconds(delay - 12)) } catch { return }
            guard review?.id == id, !Task.isCancelled, !working else { return }
            await run()
        }
        .task(id: review?.page.deadline) {
            guard let end = review?.page.deadline else { return }
            do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) } catch { return }
            guard !Task.isCancelled, review?.page.deadline == end else { return }
            clear()
            reviewedSeat = seat
            notice = agreementText("The review expired. Refresh to see the current plan.")
        }
        .onDisappear { clear() }
    }

    private var membershipLink: some View {
        NavigationLink(mtr("Named adult seats"), value: SetupRoute.membership)
    }

    private func setup(_ page: DinnerAgreementPage) -> some View {
        JournalList {
            if page.plannerAdult == nil {
                HistoryPanel(agreementText("Choose a second planner"),
                    detail: agreementText("Give the other adult a Household seat and planning access for this shop."),
                    pose: .book)
                membershipLink
                NavigationLink(ht("Meal planning access"), value: SetupRoute.access)
            } else if !page.dinners.isEmpty {
                HistoryPanel(agreementText("Set a date for protected dinners"),
                    detail: agreementText("Each dinner needs a fixed date before you can include it."), pose: .date)
                NavigationLink(ht("Open shared household shop"), value: SetupRoute.shop)
            } else {
                HistoryPanel(agreementText("Add dinners to your shop"),
                    detail: agreementText("Once you save a dinner in the shared shop, you can invite your planner to choose."),
                    pose: .basket)
                NavigationLink(ht("Open shared household shop"), value: SetupRoute.shop)
            }
        }
    }

    private func clear() {
        generation = UUID()
        review = nil
        reviewedSeat = nil
        working = false
        notice = nil
    }

    @MainActor private func run(_ action: DinnerAgreementAction? = nil, reviewID: UUID? = nil) async {
        guard let expected = seat, reviewedSeat == expected, !working, let service = household.service,
              let projection = household.projection, action == nil || review?.id == reviewID else { return }
        let token = generation
        func current() -> Bool { generation == token && seat == expected && reviewedSeat == expected && !Task.isCancelled }
        working = true
        defer { if current() { working = false } }
        do {
            let session: DinnerAgreementSession
            let page: DinnerAgreementPage
            if let action, let review {
                session = review.session
                page = try await service.updateDinnerAgreement(in: session, reviewed: review.page, action: action)
            } else {
                session = try await service.dinnerAgreementSession(projection)
                guard current() else { return }
                page = try await service.dinnerAgreement(in: session)
            }
            guard current() else { return }
            let id = review.flatMap {
                $0.session == session && $0.page.sameDinnerReview(as: page) ? $0.id : nil
            } ?? UUID()
            review = Review(id: id, session: session, page: page)
            notice = nil
        } catch {
            guard current() else { return }
            review = nil
            if case ClientError.service(409, _, _, _) = error {
                notice = agreementText("The plan changed. Refresh before deciding again.")
            } else {
                notice = SharedPlanningAccess.notice(for: error) ??
                    agreementText("We couldn’t confirm the plan. Refresh to see what was saved.")
            }
            if case ClientError.service(403, "membership_inactive", _, _) = error { await access.verify(in: household) }
            if let value = error as? ClientError, value == .accessEnded || value == .sessionNeeded { await household.refresh() }
        }
    }
}

extension DinnerAgreementPage {
    // A shopper's new invitation is bound to the shop revision. The planner's
    // ballot is instead bound to the active round and each dinner's revision.
    func sameDinnerReview(as other: Self) -> Bool {
        householdId == other.householdId && memberId == other.memberId && shopId == other.shopId &&
        shopper == other.shopper && shopperAdult == other.shopperAdult && plannerAdult == other.plannerAdult &&
        phase == other.phase && authorityEpoch == other.authorityEpoch &&
        (shopRevision == other.shopRevision || (!shopper && phase == .draft && agreement != nil)) &&
        pairRevision == other.pairRevision && grantRevision == other.grantRevision &&
        dinners == other.dinners && agreement == other.agreement
    }
}
