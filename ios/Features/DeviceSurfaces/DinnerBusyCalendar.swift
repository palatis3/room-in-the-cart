import Combine
import EventKit
import Foundation

struct DinnerBusyCalendar: Sendable {
    struct Source: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
    }
    let sources: [Source]
    let blocks: [DateInterval]

    static func busyTime(start: Date?, end: Date?, status: EKEventStatus,
                         availability: EKEventAvailability, in window: DateInterval) -> DateInterval? {
        guard status != .canceled, availability != .free, let start, let end else { return nil }
        let lower = max(start, window.start)
        let upper = min(end, window.end)
        guard lower < upper else { return nil }
        return DateInterval(start: lower, end: upper)
    }
}

/// Keep EventKit objects and synchronous predicate queries off the main actor.
/// The initial request returns only calendar choices. No event query is made
/// until the user selects a calendar, and every predicate names those calendars.
private actor DinnerEventStore {
    private let store = EKEventStore()

    func read(requestAccess: Bool, selected: Set<String>, windows: [DateInterval]) async throws -> DinnerBusyCalendar? {
        if requestAccess, EKEventStore.authorizationStatus(for: .event) != .fullAccess {
            guard try await store.requestFullAccessToEvents() else { return nil }
        }
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return nil }
        let available = store.calendars(for: .event)
        let sources = available.map { DinnerBusyCalendar.Source(id: $0.calendarIdentifier, title: $0.title) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let calendars = available.filter { selected.contains($0.calendarIdentifier) }
        guard calendars.count == selected.count else { return nil }
        var blocks: [DateInterval] = []
        if !calendars.isEmpty {
            for window in windows {
                try Task.checkCancellation()
                guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return nil }
                let predicate = store.predicateForEvents(withStart: window.start, end: window.end, calendars: calendars)
                for event in store.events(matching: predicate) {
                    guard let id = event.calendar?.calendarIdentifier, selected.contains(id),
                          let block = DinnerBusyCalendar.busyTime(start: event.startDate, end: event.endDate,
                              status: event.status, availability: event.availability, in: window) else { continue }
                    blocks.append(block)
                }
            }
        }
        return DinnerBusyCalendar(sources: sources, blocks: blocks)
    }
}

/// A connection lasts only while the private week editor is open. Invalidate
/// the save token immediately on change, even if a refresh is still in flight.
@MainActor final class DinnerBusyReader: ObservableObject {
    typealias Read = (Bool, Set<String>, [DateInterval]) async throws -> DinnerBusyCalendar?
    private let read: Read
    private let permitted: () -> Bool
    @Published private(set) var sources: [DinnerBusyCalendar.Source] = []
    @Published private(set) var selected: Set<String> = []
    @Published private(set) var blocks: [DateInterval] = []
    @Published private(set) var loading = false
    @Published private(set) var unavailable = false
    private(set) var token = UUID()

    init(read: Read? = nil, permitted: @escaping () -> Bool = { EKEventStore.authorizationStatus(for: .event) == .fullAccess }) {
        let events = DinnerEventStore()
        self.read = read ?? { try await events.read(requestAccess: $0, selected: $1, windows: $2) }
        self.permitted = permitted
    }

    func suspend() {
        // Invalidate any pending save or query while private data is covered.
        // The system's own access prompt may temporarily make the scene inactive.
        if loading && sources.isEmpty && selected.isEmpty { return }
        token = UUID()
        loading = false
    }

    func disconnect() {
        token = UUID()
        loading = false
        unavailable = false
        sources = []
        selected = []
        blocks = []
    }

    func permits(_ reviewed: UUID) -> Bool {
        reviewed == token && !loading && (selected.isEmpty || permitted())
    }

    /// Return true only when a previously reviewed selection still has the
    /// same busy intervals. Permission loss and deleted calendars fail closed.
    @discardableResult
    func refresh(windows: [DateInterval], selecting ids: Set<String>? = nil, requestAccess: Bool = false) async -> Bool {
        let selection = ids ?? selected
        guard requestAccess || !sources.isEmpty else { return false }
        guard selection.isSubset(of: Set(sources.map(\.id))) else { disconnect(); return false }
        let request = UUID()
        token = request
        loading = true
        let snapshot = try? await read(requestAccess, selection, selection.isEmpty ? [] : windows)
        guard request == token else { return false }
        guard let snapshot, permitted(), !snapshot.sources.isEmpty,
              selection.isSubset(of: Set(snapshot.sources.map(\.id))) else {
            disconnect()
            unavailable = true
            return false
        }
        var next: [DateInterval] = []
        for block in snapshot.blocks.sorted(by: { $0.start < $1.start }) {
            if let prior = next.last, prior.end >= block.start {
                next[next.count - 1] = DateInterval(start: prior.start, end: max(prior.end, block.end))
            } else { next.append(block) }
        }
        let unchanged = selection == selected && next == blocks
        sources = snapshot.sources
        selected = selection
        blocks = next
        unavailable = false
        loading = false
        return unchanged
    }
}
