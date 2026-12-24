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

/// At most six controls. Measure every label at its new width when the user
/// changes text size, including groceries that will move below the fold.
private struct GroceryShelfLayout: Layout {
    let minimumWidth: CGFloat
    private let gap: CGFloat = 8

    private func cells(width: CGFloat, subviews: Subviews) -> [CGRect] {
        let count = width >= 3 * minimumWidth + 2 * gap ? 3 : (width >= 2 * minimumWidth + gap ? 2 : 1)
        let cellWidth = max(0, (width - CGFloat(count - 1) * gap) / CGFloat(count))
        let proposal = ProposedViewSize(width: cellWidth, height: nil)
        var frames: [CGRect] = []
        var top: CGFloat = 0
        for start in stride(from: 0, to: subviews.count, by: count) {
            let row = start..<min(start + count, subviews.count)
            let height = row.reduce(CGFloat(44)) { max($0, subviews[$1].sizeThatFits(proposal).height) }
            for i in row {
                frames.append(CGRect(x: CGFloat(i - start) * (cellWidth + gap), y: top,
                                     width: cellWidth, height: height))
            }
            top += height + gap
        }
        return frames
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? (3 * minimumWidth + 2 * gap)
        return CGSize(width: width, height: cells(width: width, subviews: subviews).last?.maxY ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, cells(width: bounds.width, subviews: subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.midY),
                       anchor: .leading, proposal: ProposedViewSize(frame.size))
        }
    }
}

struct GroceryStarterButtons: View {
    let recent: [String]
    let listed: [String]
    let add: (String) -> Void
    @ScaledMetric(relativeTo: .subheadline) private var minimumWidth: CGFloat = 94

    var body: some View {
        let choices = GroceryStarterShelf.available(recent: recent, listed: listed)
        if !choices.quick.isEmpty {
            GroceryShelfLayout(minimumWidth: minimumWidth) {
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
                        Label(item.name, systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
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
