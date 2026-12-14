import SwiftUI

enum DinnerTint {
    static let lavender = Color("DinnerLavender")
    static let sage = Color("DinnerSage")
    static let honey = Color("DinnerHoney")
}

struct DinnerPear: View {
    enum Pose: String {
        case cook = "DinnerPearCook"
        case date = "PantryPearDate"
        case book = "ShopPearList"
        case search = "ShopPearSearch"
        case basket = "ShopPearBasket"
        case checked = "ShopPearChecked"
        case math = "ShopPearMath"
    }

    let pose: Pose
    let size: CGFloat
    let acknowledgement: Int?
    @Environment(\.accessibilityReduceMotion) private var reduced

    init(_ pose: Pose, size: CGFloat = 72, acknowledgement: Int? = nil) {
        self.pose = pose
        self.size = size
        self.acknowledgement = acknowledgement
    }

    var body: some View {
        Group {
            if let acknowledgement, !reduced {
                artwork.phaseAnimator([false, true], trigger: acknowledgement) { image, lifted in
                    image.rotationEffect(.degrees(lifted ? -6 : 0), anchor: .bottom)
                        .offset(y: lifted ? -min(5, size * 0.07) : 0)
                } animation: { lifted in .easeInOut(duration: lifted ? 0.13 : 0.2) }
            } else {
                artwork
            }
        }
        .allowsHitTesting(false)
        .accessibilityRepresentation { EmptyView() }
    }

    private var artwork: some View {
        Image(decorative: pose.rawValue).resizable().scaledToFit()
            .frame(width: size, height: size)
    }
}

extension View {
    func dinnerPaper(_ tint: Color = DinnerTint.lavender) -> some View {
        padding(.horizontal, 16).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(LinearGradient(colors: [tint.opacity(0.68), tint], startPoint: .topLeading, endPoint: .bottomTrailing))
            }
    }
}

struct DinnerBanner: View {
    let title: String
    let detail: String?
    let pose: DinnerPear.Pose
    let acknowledgement: Int?
    @Environment(\.dynamicTypeSize) private var typeSize
    init(_ title: String, detail: String? = nil, pose: DinnerPear.Pose = .cook, acknowledgement: Int? = nil) {
        self.title = title
        self.detail = detail
        self.pose = pose
        self.acknowledgement = acknowledgement
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: title).marketJournalTitle(.title2)
                if let detail, !detail.isEmpty {
                    Text(verbatim: detail).font(.subheadline).foregroundStyle(Theme.ink)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !typeSize.isAccessibilitySize {
                DinnerPear(pose, size: 72, acknowledgement: acknowledgement)
            }
        }
        .multilineTextAlignment(.leading)
        .dinnerPaper(pose == .checked || pose == .basket ? DinnerTint.sage : DinnerTint.lavender)
    }
}

struct DinnerSectionTitle: View {
    let title: String
    let symbol: String
    init(_ title: String, symbol: String) {
        self.title = title
        self.symbol = symbol
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.action).accessibilityHidden(true)
            Text(verbatim: title).marketJournalTitle(.title3)
        }
        .textCase(nil).accessibilityAddTraits(.isHeader)
    }
}

struct DinnerPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reducedMotion && configuration.isPressed ? 0.978 : 1)
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.55)
            .animation(reducedMotion ? nil : .easeOut(duration: 0.13), value: configuration.isPressed)
    }
}

struct DinnerShortcut: View {
    let title: String
    let hint: String
    let symbol: String
    let tint: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Image(systemName: symbol).font(.title3.weight(.medium))
                Spacer()
                Image(systemName: "arrow.up.forward").font(.footnote.weight(.bold))
            }.foregroundStyle(Theme.action).accessibilityHidden(true).padding(.bottom, 5)
            Text(verbatim: title).font(.headline).foregroundStyle(Theme.ink)
            Text(verbatim: hint).font(.subheadline).foregroundStyle(Theme.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .dinnerPaper(tint)
        .contentShape(Rectangle())
    }
}
