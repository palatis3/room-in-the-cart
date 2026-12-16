import SwiftUI

/// Context for an offer or a guide. These descriptions never grant access.
enum HouseholdTool: String, CaseIterable {
    case weekPlans, weekRepair, busyWeek, agreement, cartReview, stores, packChange, recurringShop, payday

    enum Area: String, CaseIterable {
        case dinners, shop, records

        var title: String {
            switch self {
            case .dinners: mtr("Dinners")
            case .shop: mtr("At the store")
            case .records: mtr("Receipts and budgets")
            }
        }

        var pose: DinnerPear.Pose {
            switch self {
            case .dinners: .cook
            case .shop: .basket
            case .records: .math
            }
        }

        var tint: Color {
            switch self {
            case .dinners: DinnerTint.lavender
            case .shop: DinnerTint.sage
            case .records: DinnerTint.honey
            }
        }
    }

    var area: Area {
        switch self {
        case .weekPlans, .weekRepair, .busyWeek, .agreement: .dinners
        case .cartReview, .stores, .packChange: .shop
        case .recurringShop, .payday: .records
        }
    }

    var title: String {
        switch self {
        case .weekPlans: mtr("Compare two plans for the week")
        case .weekRepair: mtr("Repair this week")
        case .busyWeek: mtr("Fit dinner into busy nights")
        case .agreement: agreementText("Agree on dinners")
        case .cartReview: shelfText("Trim the cart")
        case .stores: mtr("Is another stop worth it?")
        case .packChange: packChangeText("Check pack changes")
        case .recurringShop: recurringText("Recurring shop")
        case .payday: HistoryCopy.text("Plan to payday")
        }
    }

    var summary: String {
        switch self {
        case .weekPlans: mtr("See how four dinners change your grocery total and prep time. Keep lunch portions set aside.")
        case .weekRepair: mtr("Review which meals and prep tasks would move after a change. You can still move one dinner for free.")
        case .busyWeek: mtr("Mark busy times or choose calendars on this iPhone. Review a quieter time to prep.")
        case .agreement: mtr("Decide who can cook each night. Private votes stay on the device.")
        case .cartReview: mtr("Keep essentials and see which changes could close the gap. See what would wait until another trip.")
        case .stores: mtr("Compare both stores after fees, coupons and the cost of another stop.")
        case .packChange: mtr("Compare the price per usable unit with a past purchase, even when the sticker price looks the same.")
        case .recurringShop: mtr("Review what you buy together and skip what you still have at home.")
        case .payday: mtr("Set money aside for a later trip. See what remains for each shop before payday.")
        }
    }

    var location: String {
        switch self {
        case .weekPlans, .weekRepair, .busyWeek: mtr("Dinners → This week")
        case .agreement: mtr("Dinners → Shared meal plan")
        case .cartReview: mtr("Shop → Shop in store → List options")
        case .stores: mtr("Dinners → Compare two store trips")
        case .packChange: mtr("Shop → Compare packs")
        case .recurringShop: mtr("History → Receipts and drafts")
        case .payday: mtr("History → Prices and period budgets")
        }
    }

    var returnTitle: String {
        switch self {
        case .weekPlans, .weekRepair: mtr("Back to the week")
        case .busyWeek: mtr("Back to the schedule")
        case .agreement: mtr("Back to shared dinners")
        case .cartReview: mtr("Back to the cart")
        case .stores: mtr("Back to store quotes")
        case .packChange: mtr("Back to pack prices")
        case .recurringShop: mtr("Back to purchases")
        case .payday: mtr("Back to period budgets")
        }
    }

    var symbol: String {
        switch self {
        case .weekPlans: "calendar.badge.plus"
        case .weekRepair: "arrow.triangle.swap"
        case .busyWeek: "calendar.badge.clock"
        case .agreement: "person.2"
        case .cartReview: "cart"
        case .stores: "storefront"
        case .packChange: "scalemass"
        case .recurringShop: "arrow.triangle.2.circlepath"
        case .payday: "calendar.circle"
        }
    }
}

/// Keep the price, renewal terms and free route together above this directory.
/// Each disclosure explains where to start without navigating away from a draft.
struct HouseholdToolsGuide: View {
    @State private var expanded: HouseholdTool.Area?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        MembershipPlanPanel {
            Text(mtr("Find Household tools")).marketJournalTitle(.title3)
            ForEach(HouseholdTool.Area.allCases, id: \.self) { area in
                if area != .dinners { Divider() }
                DisclosureGroup(isExpanded: Binding(
                    get: { expanded == area },
                    set: { showing in expanded = showing ? area : nil }
                )) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(HouseholdTool.allCases.filter { $0.area == area }, id: \.self) { tool in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: tool.title).font(.headline)
                                Text(verbatim: tool.summary).font(.subheadline)
                                Text(verbatim: tool.location)
                                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.action)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("membership.tool." + tool.rawValue)
                        }
                    }
                    .padding(.vertical, 12)
                } label: {
                    HStack(spacing: 10) {
                        if !typeSize.isAccessibilitySize {
                            DinnerPear(area.pose, size: 38, acknowledgement: expanded == area ? 1 : 0)
                                .padding(4)
                                .background(area.tint, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        }
                        Text(verbatim: area.title).font(.headline).foregroundStyle(Theme.ink)
                    }
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("membership.tools." + area.rawValue)
                }
            }
        }
    }
}
