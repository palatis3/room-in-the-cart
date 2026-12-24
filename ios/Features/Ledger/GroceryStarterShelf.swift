import CoreDomain
import SwiftUI

/// Use the Pantry and dinner vocabulary for known food forms. Aliases here
/// suppress duplicate suggestions only. They never merge or rename groceries.
enum GroceryStarterShelf {
    struct Item: Identifiable, Equatable {
        let id: String
        let name: String
        let aisle: GroceryDepartment
        let aliases: [String]
        init(_ id: String, _ name: String, _ aisle: GroceryDepartment, _ aliases: [String]) {
            self.id = id
            self.name = name
            self.aisle = aisle
            self.aliases = [name] + aliases
        }
    }

    static let items: [Item] = [
        Item("milk", listCostText("Milk"), .dairy, ["milk", "leche"]),
        Item("eggs", dinnerText("Eggs"), .dairy, ["egg", "eggs", "huevo", "huevos"]),
        Item("tortillas", dinnerText("Tortillas"), .pantry, ["tortilla", "tortillas"]),
        Item("bread", listCostText("Bread"), .bakery, ["bread", "pan"]),
        Item("apples", listCostText("Apples"), .produce, ["apple", "apples", "manzana", "manzanas"]),
        Item("cheese", listCostText("Cheese"), .dairy, ["cheese", "queso"]),
        Item("bananas", listCostText("Bananas"), .produce, ["banana", "bananas", "plátano", "plátanos"]),
        Item("spinach", threeText("Spinach"), .produce, ["spinach", "espinaca", "espinacas"]),
        Item("potatoes", dinnerText("Potatoes"), .produce, ["potatoes", "potato", "papa", "papas"]),
        Item("dryRice", listCostText("Dry rice"), .pantry, ["dry rice", "arroz crudo"]),
        Item("cookedRice", dinnerText("Cooked rice"), .pantry, ["cooked rice", "arroz cocido"]),
        Item("dryBeans", listCostText("Dry beans"), .pantry, ["dry beans", "frijoles secos"]),
        Item("cookedBeans", dinnerText("Cooked beans"), .pantry, ["cooked beans", "frijoles cocidos"])
    ]

    private static let aliases = Dictionary(items.flatMap { item in
        item.aliases.map { (key($0), item.id) }
    }, uniquingKeysWith: { first, _ in first })

    private static func key(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    static func available(recent: [String], listed: [String]) -> (quick: [Item], byAisle: [Item]) {
        func identity(_ name: String) -> String { aliases[key(name)] ?? "literal-" + key(name) }
        var seen = Set(listed.map(identity))
        let shelf = items.filter { !seen.contains($0.id) }
        var quick: [Item] = []
        for (index, name) in recent.enumerated() where QuickGrocery.plainName(name) != nil {
            guard seen.insert(identity(name)).inserted else { continue }
            let id = aliases[key(name)] ?? "recent-\(index)"
            quick.append(Item(id, name, GroceryDepartment.suggested(for: name) ?? .pantry, []))
        }
        quick += shelf.filter { seen.insert($0.id).inserted }
        return (Array(quick.prefix(5)), shelf)
    }
}

struct GroceryStarterButtons: View {
    let recent: [String]
    let listed: [String]
    let add: (String) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    // Horizontal scrolling left half-visible actions beside the screen edge.
    // Wrap the shelf as the phone gets narrower or the shopper increases type.
    private var columns: [GridItem] {
        if typeSize.isAccessibilitySize { return [GridItem(.flexible())] }
        return [GridItem(.adaptive(minimum: typeSize >= .xxLarge ? 132 : 94), spacing: 8)]
    }

    var body: some View {
        let choices = GroceryStarterShelf.available(recent: recent, listed: listed)
        if !choices.quick.isEmpty {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                if !choices.byAisle.isEmpty {
                    Menu {
                        ForEach(GroceryDepartment.allCases, id: \.self) { aisle in
                            let group = choices.byAisle.filter { $0.aisle == aisle }
                            if !group.isEmpty {
                                Section(aisle.label(spanish: GroceryDepartment.usesSpanish)) {
                                    ForEach(group) { item in
                                        Button(item.name) { add(item.name) }
                                            .accessibilityIdentifier("quickGrocery.aisle.\(item.id)")
                                    }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "square.grid.2x2")
                            .foregroundStyle(Theme.action)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.controlEdge))
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(listCostText("Browse groceries by aisle"))
                    .accessibilityIdentifier("quickGrocery.aisles")
                }
                ForEach(choices.quick) { item in
                    Button {
                        add(item.name)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus").font(.caption.weight(.semibold))
                                .accessibilityHidden(true)
                            Text(verbatim: item.name)
                                .font(.subheadline.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(Theme.onSelection)
                        .padding(.horizontal, 6).padding(.vertical, 5)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Theme.selection, in: RoundedRectangle(cornerRadius: 16))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(listCostFormat("Add %@", item.name))
                    .accessibilityIdentifier("quickGrocery.starter.\(item.id)")
                }
            }
            .privacySensitive()
        }
    }
}
