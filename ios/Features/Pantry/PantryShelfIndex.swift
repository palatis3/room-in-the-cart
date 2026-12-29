import CoreDomain
import SwiftUI

/// A shelf filter narrows the visible batches and their check dates. A dinner
/// always uses the full authorized inventory, even when looking in one drawer.
enum PantryShelfFilter: Hashable {
    case all, storage(InventoryLocation), place(PantryPlace)

    var title: String {
        switch self {
        case .all: pantryText("All locations")
        case .storage(let type): pantryStorageTypeName(type)
        case .place(let place):
            if place.namedPlace == nil && place.location != .cupboard {
                pantryStorageTypeName(place.location) + " · " + pantryTodayText("No label")
            } else { place.shortPath }
        }
    }

    func includes(_ lot: InventoryLot) -> Bool {
        switch self {
        case .all: true
        case .storage(let type): type == lot.location
        case .place(let place): place.matches(lot)
        }
    }

    /// Keep searches and storage filters intact. A retired exact label must
    /// not hide the food that was just moved, renamed or cleared.
    func retainingPlace(in lots: [InventoryLot]) -> Self {
        guard case .place(let place) = self, !lots.contains(where: place.matches) else { return self }
        return .storage(place.location)
    }

    static let physicalOrder: [InventoryLocation] = [.fridge, .freezer, .cupboard]

    struct Group: Identifiable {
        let id: PantryPlace
        let lots: [InventoryLot]
        let repeatedNames: Set<String>

        init(id: PantryPlace, lots: [InventoryLot]) {
            self.id = id
            self.lots = lots
            var seen = Set<String>(), repeated = Set<String>()
            for lot in lots {
                let name = lot.name.lowercased()
                if !seen.insert(name).inserted { repeated.insert(name) }
            }
            repeatedNames = repeated
        }

        var symbol: String {
            switch id.location {
            case .fridge: "refrigerator"
            case .freezer: "snowflake"
            case .cupboard: "cabinet"
            }
        }
    }

    func groups(in lots: [InventoryLot], matching query: String = "") -> [Group] {
        PantryShelfIndex(lots: lots).groups(for: self, matching: query)
    }
}

/// One authorized snapshot in display order. Localized search uses the original
/// printed names and paths so each word can match a different part of the label.
struct PantryShelfIndex {
    private struct Shelf {
        let group: PantryShelfFilter.Group
        let labels: [String]

        init(place: PantryPlace, lots: [InventoryLot]) {
            let rows = lots.sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
            }
            group = .init(id: place, lots: rows)
            let suffix = " " + place.path + " " + pantryStorageTypeName(place.location)
            labels = rows.map { $0.name + suffix }
        }
    }

    let locale = Locale.current
    let availabilityByID: [UUID: InventoryLotAvailability]
    private let shelves: [Shelf]

    init(lots: [InventoryLot], availability: [InventoryLotAvailability] = []) {
        availabilityByID = Dictionary(uniqueKeysWithValues: availability.map { ($0.id, $0) })
        let grouped = Dictionary(grouping: lots) {
            PantryPlace(location: $0.location, namedPlace: $0.namedPlace)
        }
        shelves = PantryShelfFilter.physicalOrder.flatMap { type in
            grouped.keys.filter { $0.location == type }.sorted {
                if ($0.namedPlace == nil) != ($1.namedPlace == nil) { return $0.namedPlace == nil }
                return $0.path.localizedStandardCompare($1.path) == .orderedAscending
            }.map { place in
                Shelf(place: place, lots: grouped[place, default: []])
            }
        }
    }

    func groups(for filter: PantryShelfFilter, matching query: String = "") -> [PantryShelfFilter.Group] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return shelves.compactMap { shelf in
            let group = shelf.group
            guard let first = group.lots.first, filter.includes(first) else { return nil }
            guard !terms.isEmpty else { return group }
            let matches = shelf.labels.indices.filter { index in
                terms.allSatisfy { shelf.labels[index].localizedStandardContains($0) }
            }
            guard !matches.isEmpty else { return nil }
            if matches.count == group.lots.count { return group }
            return .init(id: group.id, lots: matches.map { group.lots[$0] })
        }
    }

    func hasMatch(inAnyLocation query: String) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return shelves.contains { shelf in
            shelf.labels.contains { label in terms.allSatisfy { label.localizedStandardContains($0) } }
        }
    }
}

struct PantryShelfSelection: View {
    @Binding var selected: PantryShelfFilter
    let lots: [InventoryLot]
    var allowsAllLocations = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            JournalList {
                if allowsAllLocations { choice(.all) }
                Section(pantryText("Storage type")) {
                    ForEach(PantryShelfFilter.physicalOrder, id: \.self) { choice(.storage($0)) }
                }
                let named = PantryPlace.saved(in: lots)
                if !named.isEmpty {
                    Section(pantryText("Specific places")) {
                        ForEach(PantryShelfFilter.physicalOrder, id: \.self) { type in
                            if (type == .cupboard || named.contains { $0.location == type }),
                               lots.contains(where: { $0.location == type && $0.namedPlace == nil }) {
                                choice(.place(PantryPlace(location: type)))
                            }
                        }
                        ForEach(named, id: \.self) { choice(.place($0)) }
                    }
                }
            }
            .navigationTitle(pantryText("Filter by location"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(pantryText("Cancel")) { dismiss() }
                        .accessibilityIdentifier("pantry.cancelLocationFilter")
                }
            }
        }.privacySensitive()
    }

    private func choice(_ value: PantryShelfFilter) -> some View {
        Button {
            selected = value
            dismiss()
        } label: {
            HStack(spacing: 12) {
                switch value {
                case .all: PantrySectionIcon("square.grid.2x2")
                case .storage(let type): PantrySectionIcon(type.batchSymbol)
                case .place: PantrySectionIcon("tag")
                }
                Text(verbatim: value.title).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if selected == value { Image(systemName: "checkmark.circle.fill").accessibilityHidden(true) }
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: value.title))
        .accessibilityAddTraits(selected == value ? .isSelected : [])
    }
}
