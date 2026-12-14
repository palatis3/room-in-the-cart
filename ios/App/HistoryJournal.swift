import SwiftUI

/// A label remains part of its system link, including when the icon gives way to larger type.
struct HistoryRouteLabel: View {
    let title: String
    let detail: String?
    let symbol: String
    let tint: Color
    @Environment(\.dynamicTypeSize) private var type

    init(_ title: String, detail: String? = nil, symbol: String, tint: Color = DinnerTint.lavender) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.tint = tint
    }

    var body: some View {
        HStack(spacing: 12) {
            if !type.isAccessibilitySize {
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.action)
                    .frame(width: 40, height: 40)
                    .background(tint, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).font(.headline).foregroundStyle(Theme.ink)
                if let detail {
                    Text(verbatim: detail).font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.leading)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct HistoryHeading: View {
    let title: String
    let symbol: String
    @Environment(\.dynamicTypeSize) private var type

    init(_ title: String, symbol: String) {
        self.title = title
        self.symbol = symbol
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if !type.isAccessibilitySize {
                Image(systemName: symbol).font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.action).accessibilityHidden(true)
            }
            Text(verbatim: title).marketJournalTitle(.title3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .textCase(nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Support one action per panel. Feedback is tied to the caller's completed event.
struct HistoryPanel: View {
    let title: String
    let detail: String?
    let pose: DinnerPear.Pose
    let tint: Color
    let acknowledgement: Int?
    let accessory: String?
    @Environment(\.dynamicTypeSize) private var type

    init(_ title: String, detail: String? = nil, pose: DinnerPear.Pose = .search,
         tint: Color = DinnerTint.lavender, acknowledgement: Int? = nil, accessory: String? = nil) {
        self.title = title
        self.detail = detail
        self.pose = pose
        self.tint = tint
        self.acknowledgement = acknowledgement
        self.accessory = accessory
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: title).marketJournalTitle(.title2)
                if let detail {
                    Text(verbatim: detail).font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            if !type.isAccessibilitySize {
                DinnerPear(pose, size: type >= .xxLarge ? 54 : 76, acknowledgement: acknowledgement)
            }
            if let accessory {
                Image(systemName: accessory).font(.body.weight(.semibold))
                    .foregroundStyle(Theme.action).accessibilityHidden(true)
            }
        }
        .multilineTextAlignment(.leading)
        .dinnerPaper(tint)
        .contentShape(Rectangle())
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }
}

/// A single link with a perforated receipt edge, even when the screen reader is active.
struct HistoryReceiptLabel: View {
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.historyPressed) private var pressing
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 8) {
                Label(recordsText("On this iPhone"), systemImage: "lock.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.action)
                Text(recordsText("Find a receipt")).marketJournalTitle(.title)
                Text(recordsText("Add a receipt, finish a draft or review a purchase."))
                    .font(.subheadline).foregroundStyle(Theme.ink)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !type.isAccessibilitySize {
                DinnerPear(.search, size: type >= .xxLarge ? 72 : 104)
                    .rotationEffect(.degrees(pressing && !reduceMotion ? -7 : 0), anchor: .bottom)
                    .offset(y: pressing && !reduceMotion ? -4 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: pressing)
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 4)
        .padding(.top, 16)
        .padding(.bottom, 22)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct HistoryPressKey: EnvironmentKey {
    static let defaultValue = false
}
private extension EnvironmentValues {
    var historyPressed: Bool {
        get { self[HistoryPressKey.self] }
        set { self[HistoryPressKey.self] = newValue }
    }
}

struct HistoryReceiptStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.environment(\.historyPressed, configuration.isPressed)
            .opacity(configuration.isPressed ? 0.76 : 1)
    }
}

struct HistoryReceiptPaper: View {
    var body: some View {
        LinearGradient(colors: [DinnerTint.lavender.opacity(0.6), DinnerTint.lavender],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(alignment: .bottom) {
                Canvas { context, size in
                    let count = max(1, Int(size.width / 13))
                    let width = size.width / CGFloat(count)
                    var edge = Path()
                    edge.move(to: CGPoint(x: 0, y: size.height))
                    for n in 0..<count {
                        edge.addLine(to: CGPoint(x: (CGFloat(n) + 0.5) * width, y: 0))
                        edge.addLine(to: CGPoint(x: CGFloat(n + 1) * width, y: size.height))
                    }
                    context.fill(edge, with: .color(Theme.canvas))
                }.frame(height: 6)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
