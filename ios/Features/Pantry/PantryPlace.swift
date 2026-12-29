import CoreDomain
import SwiftUI

/// A private label refines a physical storage type. Only the type informs food guidance.
struct PantryPlace: Codable, Hashable {
    let location: InventoryLocation
    var namedPlace: InventoryNamedPlace? = nil

    var path: String { pantryPlacePath(location, namedPlace) }

    var shortPath: String {
        if location == .cupboard, let namedPlace, namedPlace.drawer.isEmpty,
           ["Pantry", "Shelf", "Counter"].map(pantryText).contains(namedPlace.storage) {
            return namedPlace.storage
        }
        return path
    }

    func matches(_ lot: InventoryLot) -> Bool {
        location == lot.location && namedPlace == lot.namedPlace
    }

    static func saved(in lots: [InventoryLot]) -> [Self] {
        let places = lots.compactMap { lot in
            lot.namedPlace.map { Self(location: lot.location, namedPlace: $0) }
        }
        return Set(places).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}

/// Only the unit and place can carry over to a separately reviewed batch.
struct PantryRepeatBatchDetails: Equatable {
    let unit: UnitOfMeasure
    let place: PantryPlace

    init?(foodID: UUID, lots: [InventoryLot], receiptAcquiredLots: Set<UUID>) {
        let matches = lots.filter { $0.foodID == foodID }
        guard let first = matches.first else { return nil }
        let place = PantryPlace(location: first.location, namedPlace: first.namedPlace)
        guard matches.allSatisfy({ lot in
            guard lot.unit == first.unit, lot.count.quantity?.unit == lot.unit,
                  place.matches(lot), lot.spreadsheetRow == nil else { return false }
            // Legacy receipt and manual migrations can assign a fallback cupboard.
            switch lot.source {
            case .manual(_, let sourceID): return sourceID == lot.id
            case .receipt: return receiptAcquiredLots.contains(lot.id)
            }
        }) else { return nil }
        unit = first.unit
        self.place = place
    }
}

func pantryStorageTypeName(_ location: InventoryLocation) -> String {
    location == .cupboard ? pantryText("Room temperature") : pantryLocationName(location)
}

func pantryPlacePath(_ location: InventoryLocation, _ place: InventoryNamedPlace?) -> String {
    guard let place else { return pantryLocationName(location) }
    let name = [place.storage, place.drawer].filter { !$0.isEmpty }.joined(separator: " › ")
    return location == .cupboard ? name + " · " + pantryStorageTypeName(location)
        : pantryStorageTypeName(location) + " › " + name
}

struct PantryPlacePicker: View {
    @Binding var selection: PantryPlace?
    let lots: [InventoryLot]
    let id: String
    var physicalOnly = false
    var restrictedTo: InventoryLocation?
    var title = pantryText("Storage place")
    @State private var presented = false
    @AccessibilityFocusState private var focused: Bool

    var body: some View {
        PantryPlaceButton(selection: selection, id: id, title: title) { presented = true }
            .accessibilityFocused($focused)
            .sheet(isPresented: $presented, onDismiss: { focused = true }) {
                PantryPlaceSheet(selection: $selection, lots: lots, physicalOnly: physicalOnly, restrictedTo: restrictedTo)
            }
    }
}

struct PantryPlaceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selection: PantryPlace?
    let lots: [InventoryLot]
    let physicalOnly: Bool
    var restrictedTo: InventoryLocation?
    var shortTitle = false

    var body: some View {
        NavigationStack {
            PantryPlaceChoices(selected: selection, saved: physicalOnly ? [] : PantryPlace.saved(in: lots),
                               physicalOnly: physicalOnly, restrictedTo: restrictedTo, shortTitle: shortTitle) { choice in
                selection = choice
                dismiss()
            }
        }
        .privacySensitive()
    }
}

struct PantryPlaceButton: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let selection: PantryPlace?
    let id: String
    var title = pantryText("Storage place")
    var compact = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if compact {
                // A drawer name can be several lines at AX5. Keep the action reachable
                // beside Done, with the complete path spoken and visible in review.
                HStack(spacing: 6) {
                    Text(pantryText("Place"))
                    if selection != nil {
                        Image(systemName: "checkmark").font(.footnote.bold()).accessibilityHidden(true)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 44, minHeight: 44)
            } else if typeSize.isAccessibilitySize {
                // Don’t repeat “place” across several lines on the smallest phones.
                // Specific destination prompts still belong to their receipt or package.
                VStack(alignment: .leading, spacing: 3) {
                    if selection != nil || title != pantryText("Storage place") {
                        Text(verbatim: title).font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    Text(verbatim: selection?.path ?? pantryText("Choose a place"))
                        .font(.headline).foregroundStyle(Theme.action)
                }
                .multilineTextAlignment(.leading).lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            } else {
                HStack(spacing: 12) {
                    PantryRouteLabel(title, detail: selection?.path ?? pantryText("Choose a place"),
                                     systemImage: selection?.location.batchSymbol ?? "mappin")
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Theme.secondary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
        }
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: selection?.path ?? pantryText("Choose a place")))
        .accessibilityInputLabels([Text(verbatim: title), Text(verbatim: selection?.path ?? pantryText("Choose a place")),
                                   Text(pantryText("Place"))])
        .accessibilityIdentifier(id)
    }
}

private struct PantryPlaceChoices: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let selected: PantryPlace?
    let saved: [PantryPlace]
    let physicalOnly: Bool
    let restrictedTo: InventoryLocation?
    let shortTitle: Bool
    let choose: (PantryPlace) -> Void
    @Environment(\.dismiss) private var dismiss

    private var additional: [PantryPlace] {
        let current = selected.flatMap { $0.namedPlace == nil ? nil : $0 }
        var places = saved
        if let current, !places.contains(current) { places.insert(current, at: 0) }
        let presets = ["Pantry", "Shelf", "Counter"].map { InventoryNamedPlace(storage: pantryText($0)) }
        return places.filter {
            (restrictedTo == nil || $0.location == restrictedTo) &&
                !($0.location == .cupboard && $0.namedPlace.map(presets.contains) == true)
        }
    }

    var body: some View {
        JournalList {
            if restrictedTo == nil || restrictedTo == .cupboard {
                Section(pantryText("Room temperature")) {
                    if !physicalOnly {
                        ambient("Pantry", "pantry")
                        ambient("Shelf", "shelf")
                    }
                    physical(.cupboard)
                    if !physicalOnly { ambient("Counter", "counter") }
                }
            }
            if restrictedTo != .cupboard {
                Section(pantryText("Cold storage")) {
                    if restrictedTo != .freezer { physical(.fridge) }
                    if restrictedTo != .fridge { physical(.freezer) }
                }
            }
            if !physicalOnly {
                Section {
                    NavigationLink {
                        PantryCustomPlace(selected: selected, restrictedTo: restrictedTo, choose: choose)
                    } label: {
                        JournalActionLabel(pantryText("Name a place"), systemImage: "plus")
                    }.accessibilityIdentifier("pantry.place.custom")
                }
                if !additional.isEmpty {
                    Section(pantryText("Saved places")) {
                        ForEach(additional, id: \.self) { place in
                            option(place.path, place: place, id: "saved")
                        }
                    }
                }
            }
        }
        .navigationTitle(pantryText(shortTitle ? "Place" : "Storage place"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(pantryText("Cancel")) { dismiss() } }
        }
    }

    private func ambient(_ key: String, _ id: String) -> some View {
        let title = pantryText(key)
        return option(title, place: .init(location: .cupboard, namedPlace: .init(storage: title)), id: id)
    }

    private func physical(_ location: InventoryLocation) -> some View {
        let retained = physicalOnly && selected?.location == location ? selected?.namedPlace : nil
        return option(pantryLocationName(location), place: .init(location: location, namedPlace: retained), id: location.rawValue)
    }

    private func option(_ title: String, place: PantryPlace, id: String) -> some View {
        let active = selected == place
        return Button { choose(place) } label: {
            HStack(spacing: 12) {
                if !typeSize.isAccessibilitySize {
                    PantrySectionIcon(id == "counter" ? "table.furniture" : id == "saved" ? "tag" : place.location.batchSymbol)
                }
                Text(verbatim: title).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if active {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.onSelection)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("pantry.place." + id)
    }
}

private struct PantryCustomPlace: View {
    let restrictedTo: InventoryLocation?
    let choose: (PantryPlace) -> Void
    @State private var location: InventoryLocation?
    @State private var storage: String
    @State private var drawer: String
    @FocusState private var editing: Bool

    init(selected: PantryPlace?, restrictedTo: InventoryLocation?, choose: @escaping (PantryPlace) -> Void) {
        self.restrictedTo = restrictedTo
        self.choose = choose
        _location = State(initialValue: restrictedTo ?? selected?.location)
        _storage = State(initialValue: selected?.namedPlace?.storage ?? "")
        _drawer = State(initialValue: selected?.namedPlace?.drawer ?? "")
    }

    private var label: InventoryNamedPlace { .init(storage: storage, drawer: drawer) }
    private var valid: Bool { (try? label.validate()) != nil }

    var body: some View {
        JournalList {
            Section(pantryText("Storage type")) {
                ForEach(InventoryLocation.allCases.filter { restrictedTo == nil || $0 == restrictedTo }, id: \.self) { type in
                    Button {
                        location = type
                        editing = false
                    } label: {
                        HStack {
                            Text(pantryStorageTypeName(type)).foregroundStyle(Theme.ink)
                            Spacer()
                            if location == type { Image(systemName: "checkmark").accessibilityHidden(true) }
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(location == type ? .isSelected : [])
                    .accessibilityIdentifier("pantry.place.type." + type.rawValue)
                }
            }
            Section {
                WorkingField(pantryText("Storage name")) {
                    TextField(pantryText("Storage name"), text: $storage, prompt: Text(""))
                        .focused($editing).accessibilityIdentifier("pantry.place.storageName")
                }
                WorkingField(pantryText("Shelf, drawer or bin (optional)")) {
                    TextField(pantryText("Shelf, drawer or bin (optional)"), text: $drawer, prompt: Text(""))
                        .focused($editing).accessibilityIdentifier("pantry.place.drawer")
                }
                if let location, valid {
                    Text(verbatim: pantryPlacePath(location, label)).foregroundStyle(Theme.secondary)
                } else if !storage.isEmpty || !drawer.isEmpty, !valid {
                    Text(pantryText("Enter a storage name. Keep both names short and on one line."))
                }
            } footer: {
                Text(pantryText("For example, enter “Kitchen pantry” and “Top shelf”."))
            }
            Button(pantryText("Use this place")) {
                guard let location, valid else { return }
                choose(.init(location: location, namedPlace: label))
            }
            .disabled(location == nil || !valid)
            .accessibilityIdentifier("pantry.place.use")
        }
        .navigationTitle(pantryText("Name a place"))
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onSubmit { editing = false }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(pantryText("Done")) { editing = false }
            }
        }
    }
}
