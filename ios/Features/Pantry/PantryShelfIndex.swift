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
        case .place(let place): place.shortPath
        }
    }

    func includes(_ lot: InventoryLot) -> Bool {
        switch self {
        case .all: true
        case .storage(let type): type == lot.location
        case .place(let place): place.matches(lot)
        }
    }

    static let physicalOrder: [InventoryLocation] = [.fridge, .freezer, .cupboard]

    struct Group: Identifiable {
        let id: PantryPlace
        let lots: [InventoryLot]
        let repeatedNames: Set<String>
        var symbol: String {
            switch id.location {
            case .fridge: "refrigerator"
            case .freezer: "snowflake"
            case .cupboard: "cabinet"
            }
        }
    }

    func groups(in lots: [InventoryLot], matching query: String = "") -> [Group] {
        // Search only the authorized snapshot. Each term may match the food or
        // the printed shelf path (e.g. "cafe top" or "peas freezer").
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let matches = lots.filter { lot in
            guard includes(lot) else { return false }
            guard !terms.isEmpty else { return true }
            let place = PantryPlace(location: lot.location, namedPlace: lot.namedPlace)
            let label = [lot.name, place.path, pantryStorageTypeName(lot.location)].joined(separator: " ")
            return terms.allSatisfy { label.localizedStandardContains($0) }
        }
        let grouped = Dictionary(grouping: matches) {
            PantryPlace(location: $0.location, namedPlace: $0.namedPlace)
        }
        return Self.physicalOrder.flatMap { type in
            grouped.keys.filter { $0.location == type }.sorted {
                if ($0.namedPlace == nil) != ($1.namedPlace == nil) { return $0.namedPlace == nil }
                return $0.path.localizedStandardCompare($1.path) == .orderedAscending
            }.map { place in
                let rows = grouped[place, default: []].sorted {
                    let order = $0.name.localizedStandardCompare($1.name)
                    return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
                }
                let counts = Dictionary(grouping: rows) { $0.name.lowercased() }
                return Group(id: place, lots: rows, repeatedNames: Set(counts.filter { $0.value.count > 1 }.keys))
            }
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
                        if lots.contains(where: { $0.location == .cupboard && $0.namedPlace == nil }) {
                            choice(.place(PantryPlace(location: .cupboard)))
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
