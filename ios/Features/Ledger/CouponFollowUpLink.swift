import CoreDomain
import SwiftUI

func couponText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "CouponRecovery")
}

func couponFormat(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: couponText(key), locale: .current, arguments: arguments)
}

extension CouponRecovery {
    @MainActor func summary(_ dates: ReceiptDateDisplay) -> String {
        summary(asOf: Date()) { dates.civilDay($0.iso8601) }
    }

    @MainActor func summary(asOf now: Date? = nil, format: (MealDay) -> String) -> String {
        switch status {
        case .open(let followUp):
            guard let followUp else { return couponText("Open · No follow-up date") }
            if let now, isDue(at: now) { return couponFormat("Due for follow-up · %@", format(followUp)) }
            return couponFormat("Follow up on %@", format(followUp))
        case .closedWithoutCredit:
            return couponText("Closed without credit")
        case let .credited(amount, postedOn, _):
            return couponFormat("Credit posted · %@ · %@", moneyText(amount), format(postedOn))
        }
    }
}

/// Date-only reminders stay on the private shopping list. They require no OS notification
/// permission and cannot put receipt text on the lock screen.
struct CouponFollowUpLink: View {
    @ObservedObject var model: LedgerModel
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var access: WorkspaceAccess
    @Environment(\.scenePhase) private var scene
    @Environment(\.guardianChildCoordinator) private var child
    @State private var presenting = false
    private(set) var dates = ReceiptDateDisplay()

    private var authorized: Bool {
        scene == .active && UIApplication.shared.isProtectedDataAvailable && child?.presented != true &&
        household.projection?.grantId == nil && !model.isRecoveredCopy && model.ready &&
        !model.hasPendingLedgerDeletion && CapturePrivateIdentity.current(access: access, household: household) != nil
    }

    var body: some View {
        Group {
            if authorized {
                let summary = CouponRecoverySummary(model.workspace)
                if summary.open + summary.closedWithoutCredit + summary.credited > 0 {
                    Button { presenting = true } label: {
                        ShopActionLabel(couponText("Missing discounts"),
                                        detail: summary.nextFollowUp?.summary(dates) ?? summary.counts, systemImage: "tag")
                    }
                    .privacySensitive()
                    .accessibilityIdentifier("coupon.followUps")
                }
            }
        }
        .sheet(isPresented: $presenting) {
            PrivateShoppingSheet(model: model) { CouponFollowUps(model: model) }
        }
    }
}

private extension CouponRecoverySummary {
    var counts: String {
        couponFormat("Open %lld · Closed without credit %lld · Credited %lld",
                     Int64(open), Int64(closedWithoutCredit), Int64(credited))
    }
}

private struct CouponFollowUps: View {
    @ObservedObject var model: LedgerModel
    @Environment(\.shoppingListAuthorization) private var authorize
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        JournalList {
            if authorize() {
                let summary = CouponRecoverySummary(model.workspace)
                HistoryPanel(couponText("Missing discounts"), detail: summary.counts,
                             pose: summary.open == 0 ? .checked : .date, tint: DinnerTint.honey)
                forStatus(open: true)
                forStatus(open: false)
            }
        }
        .navigationTitle(couponText("Missing discounts"))
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(ledgerText("Done")) { dismiss() } } }
    }

    private func forStatus(open: Bool) -> some View {
        ForEach(model.workspace.shops) { shop in
            let requests = shop.lines.filter { !$0.isTrashed && $0.pinnedCoupon?.recovery?.isOpen == open }
            if !requests.isEmpty {
                Section {
                    ForEach(requests) { line in
                        CouponRecoveryLink(model: model, shopID: shop.id, line: line, authorize: authorize, showName: true)
                    }
                } header: {
                    let status = open ? couponText("Open") : couponText("Resolved")
                    HistoryHeading(status + " · " + shop.title, symbol: open ? "calendar" : "checkmark.circle")
                }
            }
        }
    }
}

struct CouponRecoveryLink: View {
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    let line: ShoppingLine
    let authorize: @MainActor () -> Bool
    var showName = false
    private(set) var dates = ReceiptDateDisplay()

    var body: some View {
        if authorize(), !model.isRecoveredCopy, let coupon = line.pinnedCoupon, coupon.missingQualifyingDiscount {
            NavigationLink {
                CouponRecoveryReview(model: model, shopID: shopID, lineID: line.id, authorize: authorize)
            } label: {
                let action = coupon.recovery == nil ? couponText("Recover missing discount") : couponText("Review missing discount")
                HistoryRouteLabel(showName ? line.name : action, detail: coupon.recovery?.summary(dates),
                                  symbol: "tag", tint: DinnerTint.honey)
            }
            .accessibilityIdentifier("coupon.recovery." + line.id.uuidString.lowercased())
        }
    }
}
