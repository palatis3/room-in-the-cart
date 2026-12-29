import WidgetKit
import ActivityKit
import AppIntents
import SwiftUI
import DeviceSurfaces

private struct CaptureEntry: TimelineEntry {
    let date: Date
    let url: URL?
}
private struct CaptureProvider: TimelineProvider {
    var inStore = false
    func placeholder(in context: Context) -> CaptureEntry { CaptureEntry(date: Date(), url: nil) }
    func getSnapshot(in context: Context, completion: @escaping (CaptureEntry) -> Void) { completion(entry()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<CaptureEntry>) -> Void) { completion(Timeline(entries: [entry()], policy: .never)) }
    private func entry() -> CaptureEntry {
        guard let urls = try? IOSSurfaceContainers.urls() else { return CaptureEntry(date: Date(), url: nil) }
        if inStore { return CaptureEntry(date: Date(), url: urls.inStoreURL) }
        let projection = try? WidgetProjectionFile(directory: IOSSurfaceContainers.directory(groupKey: SurfaceInfo.widgetGroupKey)).read()
        return CaptureEntry(date: Date(), url: urls.url(handle: projection?.routeHandle))
    }
}

struct RoomInTheCartWidget: Widget {
    let kind = "RoomInTheCartCapture"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CaptureProvider()) { entry in
            CaptureWidgetView()
                .widgetURL(entry.url)
                .containerBackground(for: .widget) { Color("surface") }
        }.configurationDisplayName(SurfaceCopy.text("Grocery entry"))
            .description(SurfaceCopy.text("Open the app to review an entry. Private details stay in the app."))
            .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

private struct InStoreWidget: Widget {
    let kind = "RoomInTheCartInStore"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CaptureProvider(inStore: true)) { entry in
            CaptureWidgetView(inStore: true)
                .widgetURL(entry.url)
                .containerBackground(for: .widget) { Color("surface") }
        }.configurationDisplayName(SurfaceCopy.text("Shop in store"))
            .description(SurfaceCopy.text("Open the current list in store mode after unlocking."))
            .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

private struct CaptureWidgetView: View {
    var inStore = false
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let title = SurfaceCopy.text(inStore ? "Shop in store" : "Open grocery entry")
        let symbol = inStore ? "cart" : "cart.badge.plus"
        switch family {
        case .systemSmall:
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    entryTitle(title)
                    if renderingMode == .fullColor {
                        Image(decorative: "MarketGroceries")
                            .resizable().scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 48, alignment: .trailing)
                    } else {
                        Image(systemName: symbol)
                            .font(.title2).widgetAccentable().accessibilityHidden(true)
                    }
                }
                entryTitle(title)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .foregroundStyle(renderingMode == .fullColor ? Color("ink") : Color.primary)
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: symbol).font(.title3.weight(.semibold)).widgetAccentable()
            }.accessibilityElement(children: .ignore).accessibilityLabel(title)
        case .accessoryRectangular:
            Label {
                Text(title).font(.system(.headline, design: .serif, weight: .semibold))
            } icon: {
                Image(systemName: symbol).widgetAccentable()
            }
        default:
            Label(title, systemImage: symbol)
        }
    }

    private func entryTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(.title3, design: .serif, weight: .semibold))
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct FoodEntry: TimelineEntry {
    let date: Date
    let summary: AdultFoodSummaryProjection?
    // An expired timeline entry keeps only its opaque route so a tap reaches the
    // app's unavailable destination after its own current-authority check.
    var expiredRoute: RouteHandle? = nil
}

private struct FoodProvider: TimelineProvider {
    let kind: AdultFoodSummaryKind
    func placeholder(in context: Context) -> FoodEntry { FoodEntry(date: Date(), summary: nil) }
    func getSnapshot(in context: Context, completion: @escaping (FoodEntry) -> Void) {
        completion(placeholder(in: context))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<FoodEntry>) -> Void) {
        let now = Date()
        guard context.family == .systemMedium, !context.isPreview,
              let directory = try? IOSSurfaceContainers.directory(groupKey: SurfaceInfo.widgetGroupKey),
              let value = try? AdultFoodSummaryFile(directory: directory, kind: kind).read(),
              value.isFresh(at: now, zone: .current) else {
            completion(Timeline(entries: [FoodEntry(date: now, summary: nil)], policy: .never)); return
        }
        completion(Timeline(entries: [FoodEntry(date: now, summary: value),
                                      FoodEntry(date: value.expiresAt, summary: nil, expiredRoute: value.route)], policy: .atEnd))
    }
}

private protocol AdultFoodWidget: Widget { var kind: AdultFoodSummaryKind { get } }

private extension AdultFoodWidget {
    var title: String { SurfaceCopy.text(kind == .useSoon ? "Use soon" : "Tonight") }
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind.widgetKind, provider: FoodProvider(kind: kind)) { entry in
            AdultSummaryWidgetView(kind: kind, title: title, entry: entry)
        }.configurationDisplayName(title)
            .description(SurfaceCopy.text("Show a private summary after turning it on in the app."))
            .supportedFamilies([.systemMedium])
            .containerBackgroundRemovable(false)
            .disfavoredLocations([.lockScreen, .standBy, .iPhoneWidgetsOnMac], for: [.systemMedium])
    }
}

private struct AdultSummaryWidgetView: View {
    let kind: AdultFoodSummaryKind
    let title: String
    let entry: FoodEntry
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.redactionReasons) private var redaction
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale

    var body: some View {
        let summary = entry.summary.flatMap { value in
            !redaction.contains(.privacy) && value.isFresh(at: Date(), zone: .current) ? value : nil
        }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: kind == .useSoon ? "calendar" : "fork.knife")
                    .foregroundStyle(renderingMode == .fullColor ? Color("on_selection") : Color.primary)
                    .accessibilityHidden(true)
                Text(title).accessibilityAddTraits(.isHeader)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, typeSize.isAccessibilitySize ? 0 : 9)
            .padding(.vertical, typeSize.isAccessibilitySize ? 0 : 3)
            .foregroundStyle(renderingMode == .fullColor ? Color("on_selection") : Color.primary)
            .background(renderingMode == .fullColor && !typeSize.isAccessibilitySize ? Color("selection") : Color.clear, in: Capsule())
            .widgetAccentable()
            if let summary {
                VStack(alignment: .leading, spacing: 2) {
                    if let meal = summary.reviewedTitle {
                        Text(verbatim: meal)
                            .font(.system(.title3, design: .serif, weight: .semibold))
                            .lineLimit(2)
                    }
                    Text(summaryText(summary))
                        .font(summary.reviewedTitle == nil ? .system(.title3, design: .serif, weight: .semibold) : .body)
                    Spacer(minLength: 0)
                    let time = summary.writtenAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale))
                    Text(String(format: SurfaceCopy.text("Updated at %@"), locale: locale, time))
                        .font(.caption)
                        .foregroundStyle(renderingMode == .fullColor ? Color("secondary") : Color.secondary)
                }
                .privacySensitive()
            } else {
                Text(SurfaceCopy.text("Open the app to review this item"))
                    .font(.body)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(renderingMode == .fullColor ? Color("ink") : Color.primary)
        .widgetURL((entry.summary?.route ?? entry.expiredRoute).flatMap { (try? IOSSurfaceContainers.urls())?.url(handle: $0) })
        .containerBackground(for: .widget) { Color("surface") }
    }

    private func summaryText(_ summary: AdultFoodSummaryProjection) -> String {
        if summary.plannedDinner == true, summary.count == 1 { return SurfaceCopy.text("Planned for tonight") }
        let key = kind == .useSoon ? "Batches to check today or earlier: %lld"
            : summary.plannedDinner == true ? "%lld dinners planned" : "Reviewed meal options: %lld"
        return String(format: SurfaceCopy.text(key), locale: locale, Int64(summary.count))
    }
}

private struct TonightWidget: AdultFoodWidget { let kind = AdultFoodSummaryKind.tonight }
private struct UseSoonWidget: AdultFoodWidget { let kind = AdultFoodSummaryKind.useSoon }

struct ShoppingWidgetPackages: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] { [ShoppingActivityIntents.self] }
}

private struct LiveShoppingCount: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ShoppingCountAttributes.self) { context in
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    ShoppingCountLabel(context: context).fixedSize()
                    Spacer(minLength: 0)
                    stop.fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    ShoppingCountLabel(context: context)
                    stop
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .widgetURL(try? IOSSurfaceContainers.urls().inStoreURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.center) { ShoppingCountLabel(context: context) }
                DynamicIslandExpandedRegion(.bottom) { stop }
            } compactLeading: {
                Image(systemName: "cart").accessibilityHidden(true)
            } compactTrailing: {
                ShoppingCountLabel(context: context, compact: true)
            } minimal: {
                ShoppingCountLabel(context: context, compact: true)
            }
            .widgetURL(try? IOSSurfaceContainers.urls().inStoreURL)
        }
    }

    private var stop: some View {
        Button(intent: StopShoppingCount()) {
            Text(SurfaceCopy.text("Stop showing")).frame(minHeight: 44)
        }.buttonStyle(.bordered)
    }
}

private struct ShoppingCountLabel: View {
    let context: ActivityViewContext<ShoppingCountAttributes>
    var compact = false
    @Environment(\.redactionReasons) private var redaction
    @Environment(\.locale) private var locale

    var body: some View {
        let count = context.state.remaining
        if context.isStale || count < 1 || redaction.contains(.privacy) {
            let title = SurfaceCopy.text("Check the list")
            if compact {
                Image(systemName: "cart").accessibilityLabel(title)
            } else {
                Label(title, systemImage: "cart")
            }
        } else {
            let title = count == 1 ? SurfaceCopy.text("1 item left") :
                String(format: SurfaceCopy.text("%lld items left"), locale: locale, Int64(count))
            if compact {
                Text(count.formatted(.number.locale(locale)))
                    .monospacedDigit().accessibilityLabel(title).privacySensitive()
            } else {
                Label(title, systemImage: "cart")
                    .font(.headline).monospacedDigit().privacySensitive()
            }
        }
    }
}

@main struct GroceryWidgets: WidgetBundle {
    var body: some Widget {
        RoomInTheCartWidget()
        UseSoonWidget()
        TonightWidget()
        InStoreWidget()
        LiveShoppingCount()
    }
}
