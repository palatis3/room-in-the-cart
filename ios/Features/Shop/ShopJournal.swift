import CoreDomain
import SwiftUI

func shopText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "ShopJournal")
}

func shopFormat(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: shopText(key), locale: .current, arguments: arguments)
}

/// Entry from the Shop tab and from its live private list share one eligibility rule.
/// Frozen, placed and closed baskets have their own continuation paths.
@MainActor func canReviewPrivateCheckout(ledger: LedgerModel, pickup: PickupModel) -> Bool {
    guard !ledger.isRecoveredCopy, ledger.ready, !ledger.hasPendingLedgerDeletion else { return false }
    guard let shop = ledger.shop else { return true } // First-run retailer comparison.
    guard let journey = pickup.journeys.first(where: { $0.id == shop.id }) else {
        // A saved change can be reviewed before the first grocery. An empty
        // list with no prior checkout has no quantities or prices to review.
        return shop.initialCheckoutChange != nil || shop.lines.contains { !$0.isTrashed && !$0.isHandled }
    }
    return journey.closedAt == nil && (journey.basket == nil || journey.basket?.phase == .draft)
}

extension View {
    func shopPaper(verticalInset: CGFloat = 14) -> some View {
        modifier(MarketJournalPaper(verticalInset: verticalInset))
    }

    /// Keep the next grocery under the shopper's thumb while a write completes.
    /// Show progress for slower saves without adding a row above the checklist.
    func shoppingSaveProgress(_ saving: Bool) -> some View {
        overlay(alignment: .top) {
            if saving { ShoppingSaveProgress().allowsHitTesting(false) }
        }
    }
}

private struct ShoppingSaveProgress: View {
    @State private var visible = false

    var body: some View {
        ProgressView()
            .controlSize(.small)
            .tint(Theme.action)
            .padding(9)
            .background(Theme.surface, in: Circle())
            .overlay { Circle().strokeBorder(Theme.divider) }
            .accessibilityLabel(ledgerText("Saving…"))
            .accessibilityHidden(!visible)
            .opacity(visible ? 1 : 0)
            .task {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                visible = true
            }
    }
}

extension LedgerModel {
    /// A write has a pending snapshot during its normal success path, too.
    var needsListSaveRecovery: Bool { error != nil || (hasPendingSave && !saving) }
}

/// Original Room in the Cart illustrations. Status and controls always stand on their own.
struct ShopPear: View {
    enum Pose: String {
        case cart = "ShopPearCart"
        case list = "ShopPearList"
        case basket = "ShopPearBasket"
        case share = "ShopPearShare"
        case search = "ShopPearSearch"
        case math = "ShopPearMath"
        case checked = "ShopPearChecked"
    }

    let pose: Pose
    let size: CGFloat
    var acknowledgement: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // The adjacent title or result already carries the meaning. Exclude the
        // entire animated layer, including intermediate phases, from navigation.
        artwork.accessibilityRepresentation { EmptyView() }
            .allowsHitTesting(false)
    }

    @ViewBuilder private var artwork: some View {
        let image = Image(decorative: pose.rawValue).resizable().scaledToFit()
            .frame(width: size, height: size)
        // Only a confirmed action advances the counter. Opening a screen, scrolling
        // or returning from the background leaves the illustration still.
        if let acknowledgement, !reduceMotion {
            image.phaseAnimator([false, true], trigger: acknowledgement) { pear, up in
                pear.rotationEffect(.degrees(up ? -7 : 0), anchor: .bottom)
                    .offset(x: up ? -min(4, size * 0.05) : 0, y: up ? -min(5, size * 0.07) : 0)
            } animation: { up in
                .easeInOut(duration: up ? 0.14 : 0.21)
            }
        } else {
            image
        }
    }
}

struct ShopHeading: View {
    let title: String
    let detail: String?
    let pose: ShopPear.Pose?
    @Environment(\.dynamicTypeSize) private var typeSize

    init(_ title: String, detail: String? = nil, pose: ShopPear.Pose? = nil) {
        self.title = title
        self.detail = detail
        self.pose = pose
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title).marketJournalTitle(.title2)
                if let detail, !detail.isEmpty {
                    Text(verbatim: detail).font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let pose, !typeSize.isAccessibilitySize {
                ShopPear(pose: pose, size: 72)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background {
            LinearGradient(colors: [Theme.surface, Theme.selection.opacity(0.72)],
                           startPoint: .leading, endPoint: .trailing)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }
}

struct ShopActionLabel: View {
    let title: String
    let detail: String?
    let systemImage: String
    @Environment(\.dynamicTypeSize) private var typeSize

    init(_ title: String, detail: String? = nil, systemImage: String) {
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize {
                let highlight = ["scalemass", "basket", "cart", "list.star"].contains(systemImage)
                Image(systemName: systemImage)
                    .font(.body.weight(.semibold)).foregroundStyle(highlight ? Theme.onSelection : Theme.action)
                    .frame(width: 34, height: 34)
                    .background(highlight ? Theme.selection : Theme.action.opacity(0.09),
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).font(.body.weight(.semibold)).foregroundStyle(Theme.ink)
                if let detail, !detail.isEmpty {
                    Text(verbatim: detail).font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Keep the same two labels and their accessibility identities as the text
/// grows. Stack the values when either would have to wrap to fit beside the other.
struct ShopValuePair: Layout {
    var spread = true

    private func arrangement(for width: CGFloat?, subviews: Subviews) -> (AnyLayout, ProposedViewSize) {
        let gap: CGFloat = 12
        let natural = subviews.reduce(CGFloat.zero) { $0 + $1.sizeThatFits(.unspecified).width }
        let available = width ?? .infinity
        if natural + gap > available {
            return (AnyLayout(VStackLayout(alignment: .leading, spacing: 4)),
                    ProposedViewSize(width: width, height: nil))
        }
        let spacing = spread && available.isFinite ? max(gap, available - natural) : gap
        // Both values already fit at their ideal widths. Offering the stack
        // a constrained width again can wrap a fractional point of the price
        // during measurement and reserve a blank line below it at placement.
        return (AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: spacing)), .unspecified)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (layout, fit) = arrangement(for: proposal.width, subviews: subviews)
        var measurements = layout.makeCache(subviews: subviews)
        return layout.sizeThatFits(proposal: fit, subviews: subviews, cache: &measurements)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (layout, fit) = arrangement(for: bounds.width, subviews: subviews)
        var measurements = layout.makeCache(subviews: subviews)
        layout.placeSubviews(in: bounds, proposal: fit, subviews: subviews, cache: &measurements)
    }
}

/// An item may be partly in the cart and still have an outstanding amount.
/// Only fully checked rows advance the progress rule. Both kinds resume a trip.
struct ShopPickingProgress {
    enum NextStep {
        case start, resume, basket

        var title: String {
            switch self {
            case .start: shoppingText("Shop in store")
            case .resume: quickGroceryText("Resume picking")
            case .basket: shopText("Review basket")
            }
        }

        var identifier: String {
            switch self {
            case .start: "shop.startPicking"
            case .resume: "shop.resumePicking"
            case .basket: "shop.reviewBasket"
            }
        }
    }

    let remaining: Int
    let checked: Int
    let inBasket: Int

    var nextStep: NextStep? {
        if remaining == 0 { return inBasket == 0 ? nil : .basket }
        return inBasket == 0 ? .start : .resume
    }

    init(remaining: Int, picked: [ShoppingLine]) {
        self.remaining = remaining
        checked = picked.lazy.filter(\.isChecked).count
        inBasket = picked.count
    }
}
