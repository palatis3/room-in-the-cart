import SwiftUI

/// Keep the return action separate from checkout, even when the text fills the screen.
extension View {
    func membershipExit() -> some View {
        buttonStyle(MembershipReturnButtonStyle())
            .frame(maxWidth: 560)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(.bar)
    }

    func membershipCard(padding inset: CGFloat = 16) -> some View {
        let outline = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return padding(inset)
            .background(Theme.surface, in: outline)
            .overlay {
                outline.strokeBorder(Theme.divider)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
    }
}

struct MembershipNotice<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .font(.subheadline)
            .foregroundStyle(Theme.ink)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Theme.warningSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Inside a scroll view a navigation link has no native disclosure mark.
struct MembershipRoute: View {
    let title: String
    var detail: String? = nil
    let symbol: String
    var tint: Color = DinnerTint.lavender
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 8) {
            HistoryRouteLabel(title, detail: detail, symbol: symbol, tint: tint)
            if !typeSize.isAccessibilitySize {
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.secondary).accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }
}

struct MembershipIntro: View {
    let origin: MembershipOrigin

    private var title: String {
        switch origin {
        case .priorStaples: mtr("Bring back your staples")
        case .rotations: mtr("Keep a dinner rotation")
        case .basket: mtr("Shop once for three dinners")
        case .comparison, .example: mtr("From dinners to groceries")
        case .dinners: mtr("Plan dinners together")
        case .household, .help, .settings: mtr("Household Annual")
        case .tool(let tool): tool.title
        }
    }

    private var detail: String {
        switch origin {
        case .priorStaples: mtr("Review staples from an earlier trip and pick what to add. You can always add groceries by hand for free.")
        case .rotations: mtr("Save a set of dinners and choose when to repeat them. You can reuse three favorites for free.")
        case .basket: mtr("See which groceries three dinners need together. You can plan individual dinners for free.")
        case .comparison, .example: mtr("Compare the groceries for different dinners before you change your plan.")
        case .settings, .help, .household, .dinners: mtr("Save a dinner rotation or plan with another adult. You can keep planning by hand for free.")
        case .tool(let tool): tool.summary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if case let .tool(tool) = origin {
                HistoryPanel(title, detail: detail, pose: tool.area.pose, tint: tool.area.tint)
            } else {
                HistoryPanel(title, detail: detail, pose: origin.isDinnerPlanning ? .cook : .book)
            }
            Text(mtr("Annual plan for up to two named adult planners"))
                .font(.headline)
                .accessibilityIdentifier("membership.annualSeats")
            Text(mtr("Planners suggest meals. Only the assigned shopper approves grocery changes."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
                .accessibilityIdentifier("membership.dinnerApproval")
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

enum MembershipAccessTask {
    case invitation, restore

    var title: String {
        self == .invitation ? mtr("I have an adult invitation") : mtr("Already have a plan?")
    }

    var detail: String {
        self == .invitation ? mtr("How to join and check your role") : mtr("Restore a purchase or check access if someone else paid")
    }
}

/// This page offers instructions and the existing account route. It never processes
/// a code, starts a transaction, or guesses whether a saved account exists.
struct MembershipAccessGuide<Setup: View>: View {
    @ObservedObject var household: HouseholdModel
    let task: MembershipAccessTask
    @ViewBuilder var setup: () -> Setup
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        MembershipPage {
            if household.canOpenMembership, child?.presented != true {
                if task == .invitation {
                    HistoryPanel(mtr("Use an adult invitation"),
                                 detail: mtr("Open your own adult account. In Household, enter the full invitation code. Check the household name and your role before joining."),
                                 pose: .book)
                    Text(mtr("Joining is free. To plan a shared dinner, the payer assigns you a planning seat and the shopper grants access to that shop."))
                    Label(mtr("If the code expired, ask the organizer for a new invitation. Keep the code private."), systemImage: "lock")
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                } else {
                    HistoryPanel(mtr("Restore a purchase"),
                                 detail: mtr("Open the adult account and household you used to buy the plan. Choose Restore Purchases in Membership with the same Apple Account."),
                                 pose: .search)
                    Text(mtr("If someone else paid, ask them to check your planning seat. Refresh your access in Membership. You don’t need to buy again."))
                }
                switch household.membershipEntryRoute {
                case .savedAccountOnly:
                    MembershipNotice {
                        Text(mtr("No account saved on this iPhone?")).font(.headline)
                        Text(mtr("Email sign-in is unavailable here. Use a device with your saved adult account or get help signing in."))
                            .accessibilityIdentifier("membership.guide.savedOnly")
                    }
                    setup()
                case .chooseHousehold, .signIn:
                    setup()
                case .unavailable:
                    Text(mtr("This view is unavailable."))
                }
                NavigationLink { HelpSupportView() } label: {
                    MembershipRoute(title: mtr("Get membership help"), symbol: "lifepreserver", tint: DinnerTint.honey)
                }
                .buttonStyle(.plain).accessibilityIdentifier("membership.guide.help")
            } else {
                Text(mtr("This view is unavailable."))
            }
        }
        .navigationTitle(task.title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button(mtr("Back to membership")) { dismiss() }
                .accessibilityIdentifier("membership.guide.back").membershipExit()
        }
    }
}
