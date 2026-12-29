import Foundation

extension SurfaceURLCodec {
    /// A public request to open the current adult's in-store view. Carries no
    /// location, list, person or session. It cannot start a Live Activity.
    public var inStoreURL: URL {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = "surface"
        parts.path = "/in-store"
        return parts.url!
    }
}

#if os(iOS)
import ActivityKit
import AppIntents

/// The private owner, list and inventory binding never leaves the app process.
public struct ShoppingCountAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public let remaining: Int
        public init(remaining: Int) { self.remaining = remaining }
    }
    public init() {}
}

public struct ShoppingActivityIntents: AppIntentsPackage {}

/// The only interaction available without opening the app can remove data
/// from display. There is only one count and no command to resume or edit it.
public struct StopShoppingCount: LiveActivityIntent {
    public static var title: LocalizedStringResource = LocalizedStringResource("Stop showing", table: "DeviceSurfaces")
    public static var isDiscoverable: Bool { false }
    public init() {}
    public func perform() async throws -> some IntentResult {
        for activity in Activity<ShoppingCountAttributes>.activities {
            await activity.end(.init(state: .init(remaining: 0), staleDate: .distantPast), dismissalPolicy: .immediate)
        }
        return .result()
    }
}
#endif
