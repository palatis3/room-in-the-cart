import Foundation
import CoreDomain
import RecordArchive

/// The source stays in the editor. Only individually approved, edited recipes can enter either review.
struct MealPrepDish: Identifiable, Equatable {
    let id = UUID()
    let source: String
    var title: String { didSet { approved = false } }
    var yieldText: String { didSet { approved = false } }
    var ingredients: String { didSet { approved = false } }
    var steps: String { didSet { approved = false } }
    var notes: String { didSet { approved = false } }
    var link: String { didSet { approved = false } }
    var approved = false

    private func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    func recipe() throws -> ImportedRecipe {
        let url = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let recipe = try ImportedRecipe(title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            yieldText: yieldText.trimmingCharacters(in: .whitespacesAndNewlines), ingredients: lines(ingredients),
            steps: lines(steps), sourceURL: url.isEmpty ? nil : url, notes: notes).validated()
        guard !recipe.ingredients.isEmpty, recipe.ingredients.count <= CaptureLimits.lines,
              recipe.ingredients.allSatisfy({ $0.utf8.count <= StagedListImport.maximumOriginalLineBytes })
        else { throw ScanFailure.needsReview }
        return recipe
    }

    static func measured(_ line: String) -> MealIngredient? {
        let item = ImportedRecipe.ingredientDraft(line, classifiedAsIngredient: true)
        guard let quantity = item.quantity, item.name.utf8.count <= 512,
              !item.name.contains("://"), !CaptureLimits.containsExclusion(line),
              !item.name.contains(where: \.isNumber),
              GroceryCountMeasure(quantity: quantity, literal: quantity.originalLiteral, name: item.name) != .unresolved
        else { return nil }
        return item
    }

    var unclear: [String] { lines(ingredients).filter { Self.measured($0) == nil } }
}

enum MealPrepPost {
    static func limit(paid: Bool) -> Int { paid ? 12 : 3 }

    /// Never split merely because a cooking step starts with a number. A bare title needs
    /// evidence of a new ingredient list. A line of three dashes is an explicit boundary.
    private static let heading = #"(?i)^(?:recipe|dish|dinner|meal|receta|platillo|plato|cena|comida)\s*#?\d{0,2}\s*[:.\-–—]\s*"#
    private static let ordinal = #"^(?:#?\d{1,2}[.)]|#{1,3})\s+"#
    private static let yield = #"(?i)^(?:serves|servings|yield|rinde|porciones|raciones)(?:\s*:\s*|\s+)"#
    private static let url = #"(?i)^(?:(?:source|fuente|link|enlace)\s*:\s*)?(https?://\S+)$"#

    static func split(_ text: String, sourceURL: String = "") throws -> [MealPrepDish] {
        try ScanLimits.text(text)
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var groups: [[String]] = []
        var current: [String] = []
        var blank = false
        func flush() {
            if !current.isEmpty { groups.append(current) }
            current = []
        }
        for (index, line) in lines.enumerated() {
            if line.isEmpty { blank = true; continue }
            if line == "---" { flush(); blank = false; continue }
            let next = lines.dropFirst(index + 1).first(where: { !$0.isEmpty }) ?? ""
            let explicit = line.range(of: heading, options: .regularExpression) != nil
            let numbered = line.range(of: ordinal, options: .regularExpression) != nil
            let label = line.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            let hasTitle = line.contains(where: \.isLetter) && !line.contains("://")
                && !["ingredients", "ingredientes", "steps", "instructions", "directions", "pasos", "instrucciones", "preparación"].contains(label)
                && line.range(of: yield, options: .regularExpression) == nil
                && (numbered || line.first?.isNumber == false)
            let startsList = ["ingredients", "ingredientes"].contains(next.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ": ")))
                || next.range(of: yield, options: .regularExpression) != nil
            if (explicit && current.contains(where: { sourceLink($0) == nil })) || (current.count >= 2 && hasTitle &&
                (startsList || ((blank || numbered) && MealPrepDish.measured(next) != nil))) {
                flush()
            }
            current.append(line)
            blank = false
        }
        flush()
        guard !groups.isEmpty, groups.count <= limit(paid: true) else { throw ScanFailure.tooLarge }
        let links = Set(groups.flatMap { $0 }.compactMap(sourceLink))
        let fallback = sourceURL.isEmpty && links.count == 1 ? links.first ?? "" : sourceURL
        return try groups.compactMap { group in
            let local = group.compactMap(sourceLink)
            var lines = group.filter { sourceLink($0) == nil }.map {
                $0.replacingOccurrences(of: #"^[•·*\-]\s+"#, with: "", options: .regularExpression)
            }
            guard !lines.isEmpty else { return nil }
            let title = lines[0].replacingOccurrences(of: heading, with: "", options: .regularExpression)
                .replacingOccurrences(of: ordinal, with: "", options: .regularExpression)
            if !title.isEmpty { lines[0] = title }
            let text = lines.joined(separator: "\n")
            let draft = try RecipeOCRParser.draft(text, familyNote: true)
            var notes = [String]()
            if draft.prepMinutes != nil,
               let original = lines.first(where: { $0.range(of: #"(?i)^(prep(?:aration)? time|tiempo de preparaci[oó]n)\s*:"#, options: .regularExpression) != nil }) {
                notes.append(original)
            }
            if !draft.unclassifiedText.isEmpty { notes.append(draft.unclassifiedText) }
            notes += local.dropFirst()
            let portion = lines.first { $0.range(of: yield, options: .regularExpression) != nil }
            return MealPrepDish(source: group.joined(separator: "\n"), title: draft.title,
                yieldText: draft.servings.isEmpty ? "" : portion ?? "",
                ingredients: draft.ingredientText, steps: draft.notes, notes: notes.joined(separator: "\n"),
                link: local.first ?? fallback)
        }
    }

    private static func sourceLink(_ line: String) -> String? {
        guard line.range(of: url, options: .regularExpression) != nil,
              let start = line.range(of: "http", options: .caseInsensitive)?.lowerBound else { return nil }
        return String(line[start...])
    }
}

struct MealPrepBatch: Identifiable {
    let id = UUID()
    let recipes: [ImportedRecipe]
    let shopping: MealTemplate
    let omitted: [String]
    let merged: [String]

    init(_ drafts: [MealPrepDish], paid: Bool, title: String) throws {
        let chosen = drafts.filter(\.approved)
        guard !chosen.isEmpty, chosen.count <= MealPrepPost.limit(paid: paid) else { throw ScanFailure.needsReview }
        let recipes = try chosen.map { try $0.recipe() }
        guard Set(recipes.map(\.id)).count == recipes.count else { throw ScanFailure.replay }
        var items: [MealIngredient] = []
        var omitted: [String] = []
        var merged = IndexSet()
        for recipe in recipes {
            for line in recipe.ingredients {
                guard let item = MealPrepDish.measured(line), let addition = item.quantity else {
                    omitted.append(recipe.title + " · " + line)
                    continue
                }
                guard let index = items.firstIndex(where: { Self.matches($0, item) }),
                      let original = items[index].quantity, let amount = try addition.converted(to: original.unit) else {
                    items.append(item)
                    continue
                }
                let total = try original.amount.adding(amount)
                items[index].quantity = original.projectedBalance(total, named: items[index].name)
                items[index].originalWording = nil
                merged.insert(index)
            }
        }
        // One unit of shopping demand represents every approved recipe exactly once. It is never
        // offered as a serving count, saved as a favorite, or used to create a meal occurrence.
        shopping = MealTemplate(title: title, ingredients: items)
        try shopping.validate()
        self.recipes = recipes
        self.omitted = omitted
        self.merged = merged.map { items[$0].name }
    }

    private static func matches(_ a: MealIngredient, _ b: MealIngredient) -> Bool {
        guard let first = a.quantity, let second = b.quantity,
              first.unit.dimension == second.unit.dimension, a.suggestedShoppingExtra == b.suggestedShoppingExtra,
              groceryName(a) == groceryName(b) else { return false }
        let original = GroceryCountMeasure(quantity: first, literal: first.originalLiteral, name: a.name)
        return original.agrees(with: GroceryCountMeasure(quantity: second, literal: second.originalLiteral, name: b.name))
    }

    /// Plurals are explicit and only apply to the complete name of a counted food.
    /// Keep preparations, brands and package names distinct.
    private static func groceryName(_ item: MealIngredient) -> String {
        let name = item.name.lowercased()
        guard item.quantity?.unit == .count else { return name }
        switch name {
        case "eggs", "huevos", "tortillas", "onions", "cebollas", "tomates", "limones", "lemons",
             "carrots", "zanahorias", "papas", "bananas", "plátanos", "manzanas", "apples", "pitas":
            return name == "limones" ? "limón" : String(name.dropLast())
        case "tomatoes", "potatoes": return String(name.dropLast(2))
        default: return name
        }
    }

    /// JSON-LD is passed directly to the private file importer in memory. It never fetches a URL.
    func libraryDocument() throws -> Data {
        let nodes = recipes.map { recipe -> [String: Any] in
            var node: [String: Any] = ["@type": "Recipe", "name": recipe.title, "recipeYield": recipe.yieldText,
                "recipeIngredient": recipe.ingredients, "recipeInstructions": recipe.steps, "notes": recipe.notes]
            node["url"] = recipe.sourceURL
            return node
        }
        let data = try JSONSerialization.data(withJSONObject: nodes)
        guard try RecipeImporter.stage(data).recipes == recipes else { throw ArchiveError.invalidRecipe }
        return data
    }
}
