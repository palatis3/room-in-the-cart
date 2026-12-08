import Foundation
import CoreDomain
import RecordArchive

/// Positions belong to the immutable captured text, so two identical lines remain separate choices.
struct FamilyRecipeLine: Equatable, Sendable, Identifiable {
    enum Use: String, CaseIterable, Sendable { case ingredient, step, note }
    let id: Int
    let wording: String
    let suggestedUse: Use?
    var use: Use?
    var instruction: String

    init(id: Int, wording: String, suggestedUse: Use?) {
        self.id = id
        self.wording = wording
        self.suggestedUse = suggestedUse
        self.use = suggestedUse
        self.instruction = wording
    }
}

struct FamilyRecipeLineReview: Equatable, Sendable {
    var rows: [FamilyRecipeLine] = []
    private struct Change: Equatable, Sendable {
        let id: Int
        let previous: FamilyRecipeLine.Use?
    }
    private var history: [Change] = []
    init(_ rows: [FamilyRecipeLine] = []) { self.rows = rows }
    var lastChangedID: Int? { history.last?.id }
    var undecided: [FamilyRecipeLine] { rows.filter { $0.use == nil } }
    var notes: String { rows.filter { $0.use == .note }.map(\.wording).joined(separator: "\n") }
    var instructions: [String] { rows.filter { $0.use == .step }.map(\.instruction) }

    mutating func choose(_ use: FamilyRecipeLine.Use?, for id: Int) {
        guard let index = rows.firstIndex(where: { $0.id == id }),
              rows[index].suggestedUse == nil, rows[index].use != use else { return }
        history.append(Change(id: id, previous: rows[index].use))
        rows[index].use = use
    }

    @discardableResult mutating func undo() -> Int? {
        guard let change = history.popLast(),
              let index = rows.firstIndex(where: { $0.id == change.id }) else { return nil }
        rows[index].use = change.previous
        return change.id
    }
}

struct RecipeCaptureDraft: Equatable, Sendable {
    var prepMinutes: Int?
    var title = "" { didSet { confirmed = false } }
    var servings = "" { didSet { confirmed = false } }
    var sourceURL = "" { didSet { confirmed = false } }
    var notes = "" { didSet { confirmed = false } }
    var useInstructionLines = false { didSet { confirmed = false } }
    var stepEdits = RecipeStepEdits() { didSet { confirmed = false } }
    var instructionLines: [String] {
        useInstructionLines ? notes.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } : []
    }
    var ingredientLines: [String] {
        ingredientText.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    var ingredientText = "" { didSet { confirmed = false } }
    var familyLines: [FamilyRecipeLine] = []
    var unclassifiedText = ""
    var confirmed = false

    func template(captureID: UUID, target: CaptureTarget, originalText: String, kind: RecipeSourceKind,
                  hasImage: Bool, reviewedIngredients: [CaptureImportLine]) throws -> MealTemplate {
        guard confirmed, target.kind == .recipeSource, !reviewedIngredients.isEmpty else { throw ScanFailure.needsReview }
        let servings = try CaptureNumber.parse(servings)
        guard servings > .zero else { throw ScanFailure.needsReview }
        let source = sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !source.isEmpty {
            guard source.utf8.count <= 2048, let components = URLComponents(string: source),
                  ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
                  let host = components.host, !host.isEmpty, components.user == nil, components.password == nil else { throw ScanFailure.invalidText }
        }
        let ingredients = try reviewedIngredients.map { line in
            try line.validate()
            let metadata = CaptureImportMetadata(declaredQuantity: line.quantity, packCount: line.packCount,
                amountPerPack: line.amountPerPack, purpose: line.purpose, destination: line.destination,
                unresolvedFields: line.unresolvedFields)
            guard metadata.blockingFields.isEmpty else { throw ScanFailure.needsReview }
            return MealIngredient(id: line.proposedLineID, name: line.name, quantity: try metadata.resolvedQuantity(),
                notes: line.originalText, exclusions: line.exclusions)
        }
        let evidence = try RecipeSourceEvidence(captureID: captureID, originalText: originalText, kind: kind,
            localMedia: hasImage ? .init(workspaceID: target.workspaceID, mediaID: captureID) : nil)
        let template = MealTemplate(id: target.objectID, title: title, servings: servings, ingredients: ingredients,
            notes: notes, sourceURL: source.isEmpty ? nil : source, sourceEvidence: evidence,
            recipeSteps: useInstructionLines ? stepEdits.current(instructions: instructionLines,
                ingredients: reviewedIngredients.map(\.originalText)) : nil)
        try template.validate()
        return template
    }
}

/// A bounded suggestion parser, not a recipe generator. Unclassified lines stay visible for manual selection.
enum RecipeOCRParser {
    static func draft(_ original: String, familyNote: Bool = false) throws -> RecipeCaptureDraft {
        try ScanLimits.text(original)
        let sourceLines = original.components(separatedBy: .newlines)
        let lines = sourceLines.indices.filter { !sourceLines[$0].trimmingCharacters(in: .whitespaces).isEmpty }
        var value = RecipeCaptureDraft()
        var section = 0
        var ingredients: [String] = [], instructions: [String] = []
        var unclassified: [(index: Int, yield: Bool)] = []
        var yields: [(literal: String, amount: Rational)] = []
        var times: [(index: Int, minutes: Int)] = []
        func sourceLine(_ index: Int, _ use: FamilyRecipeLine.Use?) {
            if familyNote { value.familyLines.append(.init(id: index, wording: sourceLines[index], suggestedUse: use)) }
        }
        for (index, sourceIndex) in lines.enumerated() {
            let line = sourceLines[sourceIndex].trimmingCharacters(in: .whitespaces)
            let key = line.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            if ["ingredients", "ingredientes"].contains(key) { section = 1; continue }
            if instructionHeadings.contains(key) { section = 2; continue }
            if section == 0, let match = yieldHeading.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let range = Range(match.range(at: 1), in: line) {
                let literal = String(line[range])
                if let count = try? CaptureNumber.parse(literal), count > .zero {
                    yields.append((literal, count))
                    unclassified.append((sourceIndex, true))
                    continue
                }
                if index != 0 {
                    unclassified.append((sourceIndex, true))
                    continue
                }
            }
            if index == 0 { value.title = line; continue }
            if section == 1 { ingredients.append(line); sourceLine(sourceIndex, .ingredient) }
            else if section == 2 { instructions.append(line); sourceLine(sourceIndex, .step) }
            else if familyNote, let match = prepTime.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                    let range = Range(match.range(at: 1), in: line), let minutes = Int(line[range]), minutes > 0 {
                times.append((sourceIndex, minutes))
            } else if familyNote, let word = key.split(whereSeparator: { !$0.isLetter }).first,
                      cookingVerbs.contains(String(word)) {
                instructions.append(line); sourceLine(sourceIndex, .step)
            } else if familyNote, line.first?.isNumber == true, ImportedRecipe.ingredientDraft(line).quantity != nil {
                ingredients.append(line); sourceLine(sourceIndex, .ingredient)
            } else { unclassified.append((sourceIndex, false)) }
        }
        if times.count == 1 { value.prepMinutes = times[0].minutes }
        else { unclassified += times.map { ($0.index, false) } }
        value.ingredientText = ingredients.joined(separator: "\n")
        value.notes = instructions.joined(separator: "\n")
        value.useInstructionLines = !instructions.isEmpty
        if let first = yields.first, yields.count == unclassified.filter(\.yield).count,
           yields.allSatisfy({ $0.amount == first.amount }) {
            value.servings = first.literal
            unclassified.removeAll(where: \.yield)
        }
        unclassified.sort { $0.index < $1.index }
        for line in unclassified { sourceLine(line.index, nil) }
        value.familyLines.sort { $0.id < $1.id }
        value.unclassifiedText = unclassified.map { sourceLines[$0.index].trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
        value.confirmed = false
        return value
    }
    private static let instructionHeadings: Set<String> = [
        "steps", "instructions", "directions", "method", "preparation",
        "pasos", "paso a paso", "procedimiento", "instrucciones", "preparación", "preparacion",
        "modo de preparación", "modo de preparacion", "pasos de preparación", "pasos de preparacion",
        "elaboración", "elaboracion"
    ]
    private static let cookingVerbs: Set<String> = ["roast", "mix", "stir", "bake", "boil", "simmer", "serve",
        "asa", "asar", "mezcla", "mezclar", "remueve", "hornea", "hornear", "hierve", "hervir", "sirve", "servir"]
    private static let prepTime = try! NSRegularExpression(
        pattern: #"^(?:prep(?:aration)? time|tiempo de preparaci[oó]n)\s*:\s*(\d{1,4})\s*(?:min\.?|minutes?|minutos?)$"#, options: .caseInsensitive)
    private static let yieldHeading = try! NSRegularExpression(
        pattern: #"^(?:serves|servings|yield|rinde|porciones|raciones)(?:\s*:\s*|\s+)(.+?)(?:\s+(?:servings?|porci[oó]n|porciones|raci[oó]n|raciones))?$"#,
        options: .caseInsensitive
    )
}

enum ReviewedScan {
    case evidence(SourceMediaRecord)
    case recipe(MealTemplate, SourceMediaRecord)
}
