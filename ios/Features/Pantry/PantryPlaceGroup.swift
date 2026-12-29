import CoreDomain
import LocalStore
import SwiftUI

/// A place is the full label and drawer under one physical location. No names
/// are stored separately from the inventory. Every write uses PantryPutaway.
struct PantryPlaceGroup: Identifiable {
    let id = UUID()
    let place: PantryPlace
    let label: InventoryNamedPlace
    let basis: InventoryState
    let selection: Set<UUID>
    private let revisions: [UUID: Int64]
    private let otherNames: Set<InventoryNamedPlace>

    init?(place: PantryPlace, lots: [InventoryLot], basis: InventoryState) {
        guard basis.active, let label = place.namedPlace else { return nil }
        let scoped = lots.filter { $0.location == place.location && $0.source.originID == basis.workspaceID }
        let exact = scoped.filter(place.matches)
        guard !exact.isEmpty, Set(exact.map(\.id)).count == exact.count else { return nil }
        self.place = place
        self.label = label
        self.basis = basis
        revisions = Dictionary(uniqueKeysWithValues: exact.map { ($0.id, $0.revision) })
        selection = Set(revisions.keys)
        otherNames = Set(scoped.compactMap(\.namedPlace)).subtracting([label])
    }

    var allowsAll: Bool { selection.count <= 64 }
    var count: String {
        selection.count == 1 ? pantryText("1 batch") : pantryFormat("%lld batches", Int64(selection.count))
    }

    func duplicates(_ candidate: InventoryNamedPlace) -> Bool {
        func normalized(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        }
        return otherNames.contains {
            normalized($0.storage) == normalized(candidate.storage) && normalized($0.drawer) == normalized(candidate.drawer)
        }
    }

    func proposal(_ destination: InventoryNamedPlace?, lots: [InventoryLot], current: InventoryState) throws -> PantryPutaway {
        guard basis == current, allowsAll,
              let live = Self(place: place, lots: lots, basis: current), live.revisions == revisions,
              destination.map(live.duplicates) != true else { throw InventoryError.stale }
        return try PantryPutaway(storage: place.location, destination: destination, selection: selection,
                                  lots: lots, basis: current)
    }
}

struct PantryPlaceRename: View {
    let group: PantryPlaceGroup
    let stage: (InventoryNamedPlace) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var storage: String
    @State private var drawer: String

    init(group: PantryPlaceGroup, stage: @escaping (InventoryNamedPlace) -> Void) {
        self.group = group
        self.stage = stage
        _storage = State(initialValue: group.label.storage)
        _drawer = State(initialValue: group.label.drawer)
    }

    var body: some View {
        let name = InventoryNamedPlace(storage: storage, drawer: drawer)
        let valid = (try? name.validate()) != nil
        let duplicate = group.duplicates(name)
        NavigationStack {
            WorkingForm {
                Section(pantryText("Current place")) {
                    Text(verbatim: group.place.path).font(.headline)
                    Text(verbatim: group.count)
                }
                Section(pantryText("New place")) {
                    WorkingField(pantryText("Storage name")) {
                        TextField("", text: $storage).textFieldStyle(WorkingInputStyle())
                            .accessibilityLabel(pantryText("Storage name")).accessibilityIdentifier("pantry.rename.name")
                    }
                    WorkingField(pantryText("Shelf, drawer or bin (optional)")) {
                        TextField("", text: $drawer).textFieldStyle(WorkingInputStyle())
                            .accessibilityLabel(pantryText("Shelf, drawer or bin (optional)"))
                            .accessibilityIdentifier("pantry.rename.drawer")
                    }
                    if !valid {
                        Text(pantryText("Enter a storage name. Keep both names short and on one line."))
                            .foregroundStyle(Theme.warning)
                    } else if duplicate {
                        Text(pantryTodayText("That place already exists here. Choose another name or move the batches to it."))
                            .foregroundStyle(Theme.warning)
                    } else {
                        Text(verbatim: pantryPlacePath(group.place.location, name)).foregroundStyle(Theme.secondary)
                    }
                }
                Button(pantryText("Review place change")) { stage(name) }
                    .buttonStyle(PrimaryAction()).disabled(!valid || duplicate || name == group.label)
                    .accessibilityIdentifier("pantry.rename.review")
            }
            .privacySensitive()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(pantryTodayText("Rename place")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(pantryText("Cancel")) { dismiss() } }
            }
        }
    }
}
