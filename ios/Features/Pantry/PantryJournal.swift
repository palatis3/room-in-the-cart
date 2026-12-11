import SwiftUI

/// Decorative website artwork. The adjacent text always explains the action.
struct PantryPear: View {
    enum Pose { case welcome, searching, dates, saved }

    let pose: Pose
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var asset: String {
        switch pose {
        case .welcome, .saved: "PantryPearHello"
        case .searching: "PantryPearPacks"
        case .dates: "PantryPearDate"
        }
    }

    var body: some View {
        Image(decorative: asset).resizable().scaledToFit()
            .frame(width: size, height: size * (pose == .welcome || pose == .saved ? 1.1 : 0.8))
            .phaseAnimator([false, true], trigger: pose) { image, up in
                let lift = !reduceMotion && pose == .saved && up
                image.rotationEffect(.degrees(lift ? 7 : 0), anchor: .bottom).offset(y: lift ? -5 : 0)
            } animation: { up in
                reduceMotion ? nil : .easeInOut(duration: up ? 0.14 : 0.21)
            }
            .accessibilityHidden(true).allowsHitTesting(false)
    }
}

/// A faint margin and rules distinguish writing space from read-only facts.
private struct PantryPaper: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .body) private var ruling: CGFloat = 28

    func body(content: Content) -> some View {
        content.padding(14)
            .background {
                let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                shape.fill(Theme.canvas)
                    .overlay {
                        if contrast != .increased {
                            Canvas { context, size in
                                var rules = Path()
                                for y in stride(from: ruling, to: size.height, by: ruling) {
                                    rules.move(to: CGPoint(x: 0, y: y))
                                    rules.addLine(to: CGPoint(x: size.width, y: y))
                                }
                                context.stroke(rules, with: .color(Theme.action.opacity(0.09)), lineWidth: 0.75)
                                var margin = Path()
                                margin.move(to: CGPoint(x: 7, y: 0))
                                margin.addLine(to: CGPoint(x: 7, y: size.height))
                                context.stroke(margin, with: .color(Theme.action.opacity(0.26)), lineWidth: 1)
                            }.clipShape(shape)
                        }
                    }
                    .overlay { shape.strokeBorder(contrast == .increased ? Theme.controlEdge : Theme.divider) }
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
    }
}

extension View {
    func pantryPaper() -> some View { modifier(PantryPaper()) }
}

struct PantrySectionIcon: View {
    let name: String
    init(_ name: String) { self.name = name }

    var body: some View {
        let highlight = ["calendar", "calendar.badge.clock", "basket", "fork.knife", "checkmark", "checklist"].contains(name)
        Image(systemName: name)
            .font(.body.weight(.semibold))
            .foregroundStyle(highlight ? Theme.onSelection : Theme.action)
            .frame(width: 34, height: 34)
            .background(highlight ? Theme.selection : Theme.action.opacity(0.09),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct PantryJournalHeading: View {
    let title: String
    var isEmpty = false
    var privacy: String?
    var recovered = false
    var saved = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 7) {
                Text(verbatim: title).marketJournalTitle(isEmpty ? .largeTitle : .title)
                    .fixedSize(horizontal: false, vertical: true)
                if let privacy {
                    BrandScopeLabel(privacy, systemImage: recovered ? "archivebox" : "lock")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !typeSize.isAccessibilitySize {
                PantryPear(pose: saved ? .saved : (isEmpty ? .welcome : .searching), size: isEmpty ? 92 : 98)
                    .frame(height: isEmpty ? 101 : 80)
            }
        }
        .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 10)
        .background {
            LinearGradient(colors: [Theme.surface, Theme.selection.opacity(0.78)], startPoint: .leading, endPoint: .trailing)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }
}

struct PantryRouteLabel: View {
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
            if !typeSize.isAccessibilitySize { PantrySectionIcon(systemImage) }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).font(.headline).foregroundStyle(Theme.ink)
                if let detail { Text(verbatim: detail).font(.subheadline).foregroundStyle(Theme.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
