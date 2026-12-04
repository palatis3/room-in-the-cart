import CoreDomain
import Foundation

enum DinnerPatternCatalog {
    // These published dish and line IDs predate pantry discovery. Their form, amount,
    // method, and equipment are versioned together. Never infer a stock ID from a name.
    private static func id(_ pattern: UInt8, _ ingredient: UInt8 = 0) -> UUID {
        UUID(uuid: (0x60,0xfa,0xd3,0x24,0xed,0xb2,0x47,0x2a,0xb3,0x87,0x82,0x90,0x51,0xd6,pattern,ingredient))
    }

    private enum Form: String {
        case cookedRice = "Cooked rice", cookedBeans = "Cooked beans", corn = "Corn kernels"
        case pasta = "Dry short pasta", sauce = "Tomato sauce", peas = "Peas"
        case tortillas = "Tortillas", cabbage = "Shredded cabbage"

        var aliases: [String] {
            switch self {
            case .cookedRice: [rawValue, "Arroz cocido"]
            case .cookedBeans: [rawValue, "Frijoles cocidos"]
            case .corn: [rawValue, "Granos de maíz", "Granos de elote", "Elote desgranado"]
            case .pasta: [rawValue, "Pasta corta seca"]
            case .sauce: [rawValue, "Salsa de tomate"]
            case .peas: [rawValue, "Chícharos", "Guisantes"]
            case .tortillas: [rawValue, "Tortilla"]
            case .cabbage: [rawValue, "Repollo rallado", "Col rallada"]
            }
        }
    }

    private struct Line {
        let form: Form
        let amount: Rational
        let unit: UnitOfMeasure
        init(_ form: Form, _ amount: Rational, _ unit: UnitOfMeasure) {
            self.form = form
            self.amount = amount
            self.unit = unit
        }
    }

    private struct Pattern {
        let number: UInt8
        let title: String
        let lines: [Line]
        let notes: String
        let method: [String]
        let minutes: Int
        let usesStovetop: Bool
    }

    private static let revisionOne: [Pattern] = {
        let two = try! Rational(2), four = try! Rational(4), six = try! Rational(6), half = try! Rational(1,2)
        return [
            Pattern(number: 1, title: "Rice bowls with beans and corn",
                lines: [Line(.cookedRice, two, .cup), Line(.cookedBeans, .one, .cup), Line(.corn, half, .cup)],
                notes: "Warm the rice, beans and corn, then divide between two bowls. The estimate assumes cooked rice and beans. Add any toppings to the list yourself.",
                method: ["Warm the cooked rice, cooked beans and corn in a pan.", "Divide between two bowls."],
                minutes: 15, usesStovetop: true),
            Pattern(number: 2, title: "Tomato pasta with peas",
                lines: [Line(.pasta, six, .ounce), Line(.sauce, .one, .cup), Line(.peas, half, .cup)],
                notes: "Cook the pasta according to its package. Warm the sauce and peas, then combine. The estimate assumes water and a stovetop are available.",
                method: ["Cook the pasta in water according to the package instructions.", "Warm the sauce and peas, then combine with the drained pasta."],
                minutes: 25, usesStovetop: true),
            Pattern(number: 3, title: "Bean and cabbage wraps",
                lines: [Line(.tortillas, four, .count), Line(.cookedBeans, .one, .cup), Line(.cabbage, .one, .cup)],
                notes: "Divide the beans and cabbage between four tortillas. The estimate assumes cooked beans and shredded cabbage. List any sauce separately.",
                method: ["Divide the cooked beans and shredded cabbage between the tortillas.", "Roll up the wraps and serve two per person."],
                minutes: 15, usesStovetop: false)
        ]
    }()

    static let patterns = templates(localize: dinnerText)
    // Reviewed pantry bindings survive a language change. Keep their digest in a
    // distinct namespace so a personal copy cannot inherit a catalog binding.
    static let originalLanguagePatterns = templates { $0 }

    static func templates(localize: (String) -> String) -> [MealTemplate] {
        revisionOneTemplates(localize: localize)
    }

    // Retain released facts and localizations when publishing a later revision.
    // Withdraw a specific edition by removing it from the readable editions.
    static let readableEditions = editionsForReading(current: patterns, retained: revisionOneTemplates(localize: dinnerText))

    static func editionsForReading(current: [MealTemplate], retained: [MealTemplate]) -> [MealTemplate] {
        current + retained.filter { previous in
            current.contains { $0.id == previous.id && $0.revision > previous.revision }
        }
    }

    private static func revisionOneTemplates(localize: (String) -> String) -> [MealTemplate] {
        revisionOne.map { pattern in
            let ingredients = pattern.lines.enumerated().map { index, line in
                var ingredient = MealIngredient(id: id(pattern.number, UInt8(index + 1)), name: localize(line.form.rawValue),
                    quantity: Quantity(amount: line.amount, unit: line.unit, originalLiteral: line.amount.description))
                ingredient.formNames = line.form.aliases
                return ingredient
            }
            var recipe = MealTemplate(id: id(pattern.number), title: localize(pattern.title), servings: try! Rational(2),
                ingredients: ingredients, notes: localize(pattern.notes), revision: 1, leadTimeMinutes: pattern.minutes,
                recipeSteps: pattern.method.map { RecipeStep(localize($0)) })
            var facts = MealEligibilityEvidence()
            facts.requiredAppliances = pattern.usesStovetop ? [localize("Stovetop")] : []
            recipe.eligibilityEvidence = facts
            return recipe
        }
    }

}
