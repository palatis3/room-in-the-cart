import CoreDomain
import Foundation

enum DinnerPatternCatalog {
    // These published dish and line IDs predate pantry discovery. Their form, amount,
    // method, and equipment are versioned together. Never infer a stock ID from a name.
    private static func id(_ pattern: UInt8, _ ingredient: UInt8 = 0) -> UUID {
        UUID(uuid: (0x60,0xfa,0xd3,0x24,0xed,0xb2,0x47,0x2a,0xb3,0x87,0x82,0x90,0x51,0xd6,pattern,ingredient))
    }

    private enum Form: String, CaseIterable {
        case cookedRice = "Cooked rice", cookedBeans = "Cooked beans", corn = "Corn kernels"
        case pasta = "Dry short pasta", sauce = "Tomato sauce", peas = "Peas"
        case tortillas = "Tortillas", cabbage = "Shredded cabbage"

        case beef = "Raw ground beef", eggs = "Eggs", cheese = "Shredded cheese"
        case salsa = "Prepared salsa", bread = "Sliced bread", tomato = "Tomatoes"
        case tuna = "Drained canned tuna", potatoes = "Potatoes"
        case spinach = "Spinach", readyPeas = "Ready-to-eat peas"

        var token: String {
            switch self {
            case .cookedRice: "cooked_rice"
            case .cookedBeans: "cooked_beans"
            case .corn: "corn"
            case .pasta: "dry_pasta"
            case .sauce: "tomato_sauce"
            case .peas: "peas"
            case .tortillas: "tortillas"
            case .cabbage: "cabbage"
            case .beef: "ground_beef"
            case .eggs: "eggs"
            case .cheese: "cheese"
            case .salsa: "salsa"
            case .bread: "bread"
            case .tomato: "tomato"
            case .tuna: "tuna"
            case .potatoes: "potatoes"
            case .spinach: "spinach"
            case .readyPeas: "ready_peas"
            }
        }

        // A public food family may be clear even when the usable form or amount is unknown.
        // These whole labels must never authorize an ingredient binding or a bulk confirmation.
        var recognizableNames: [String] {
            switch self {
            case .corn: ["Corn", "Sweet corn", "Canned corn", "Canned sweet corn", "Frozen corn", "Frozen corn kernels",
                         "Canned corn kernels", "Maíz", "Elote", "Elotes", "Elote en lata", "Maíz en lata", "Granos de elote en lata",
                         "Elote enlatado", "Maíz enlatado", "Maíz congelado", "Elote congelado", "Granos de elote congelados"]
            case .peas: ["Green peas", "Frozen peas", "Frozen green peas", "Canned peas", "Canned green peas", "Fresh peas",
                         "Arvejas", "Chícharos congelados", "Chícharos en lata", "Chícharos enlatados", "Guisantes congelados",
                         "Guisantes en lata", "Arvejas congeladas", "Arvejas en lata"]
            case .beef: ["Ground beef", "Lean ground beef", "Ground chuck", "Minced beef", "Beef mince", "Ground beef 80/20",
                         "Ground beef 85/15", "Ground beef 90/10", "Carne molida de res", "Carne de res molida", "Res molida"]
            case .pasta: ["Dry pasta", "Pasta seca"]
            case .tortillas: ["Corn tortillas", "Flour tortillas", "Tortillas de maíz", "Tortillas de harina"]
            case .cabbage: ["Cabbage", "Col", "Repollo"]
            case .cheese: ["Cheese", "Cheddar", "Queso", "Queso cheddar"]
            case .salsa: ["Salsa", "Salsa roja", "Salsa verde"]
            case .bread: ["Bread", "Pan", "Pan de caja"]
            case .tuna: ["Canned tuna", "Atún en lata", "Atún enlatado"]
            default: []
            }
        }

        var localHints: [String] {
            switch self {
            case .beef: ["Carne molida"]
            case .cookedRice: ["Rice", "Arroz"]
            case .cookedBeans: ["Beans", "Frijoles", "Canned beans", "Frijoles en lata", "Frijoles enlatados"]
            case .pasta: ["Pasta", "Penne", "Macaroni", "Macarrones"]
            case .tuna: ["Tuna", "Atún"]
            default: []
            }
        }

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
            case .beef: [rawValue, "Carne molida de res cruda", "Carne de res molida cruda"]
            case .eggs: [rawValue, "Egg", "Huevos", "Huevo"]
            case .cheese: [rawValue, "Queso rallado"]
            case .salsa: [rawValue, "Salsa preparada"]
            case .bread: [rawValue, "Pan rebanado"]
            case .tomato: [rawValue, "Tomato", "Jitomate", "Jitomates", "Tomate", "Tomates"]
            case .tuna: [rawValue, "Atún enlatado escurrido"]
            case .spinach: [rawValue, "Espinaca", "Espinacas"]
            case .readyPeas: [rawValue, "Chícharos listos para comer", "Guisantes listos para comer"]
            case .potatoes: [rawValue, "Potato", "Papas", "Papa", "Patatas", "Patata"]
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
        let eight = try! Rational(8)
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
                minutes: 15, usesStovetop: false),
            Pattern(number: 4, title: "Ground beef with peas and corn",
                lines: [Line(.beef, eight, .ounce), Line(.peas, half, .cup), Line(.corn, half, .cup)],
                notes: "Cook fresh or frozen vegetables according to the package instructions. Drain canned vegetables before measuring.",
                method: ["Cook fresh or frozen vegetables according to the package instructions. Drain canned vegetables before measuring.",
                         "Break up the ground beef in a skillet over medium heat. Cook until a food thermometer reads 160°F (71.1°C) throughout. Drain excess fat.",
                         "Fold the peas and corn into the cooked beef. Heat through and divide between two plates."],
                minutes: 20, usesStovetop: true),
            Pattern(number: 5, title: "Ground beef and corn tacos",
                lines: [Line(.beef, eight, .ounce), Line(.corn, half, .cup), Line(.tortillas, four, .count)],
                notes: "Cook fresh or frozen vegetables according to the package instructions. Drain canned vegetables before measuring.",
                method: ["Cook fresh or frozen vegetables according to the package instructions. Drain canned vegetables before measuring.",
                         "Break up the ground beef in a skillet over medium heat. Cook until a food thermometer reads 160°F (71.1°C) throughout. Drain excess fat.",
                         "Stir the corn into the cooked beef and heat through.",
                         "Warm the tortillas in a dry skillet. Divide the filling among the tortillas and fold them in half."],
                minutes: 25, usesStovetop: true),
            Pattern(number: 6, title: "Rice bowls with ground beef and peas",
                lines: [Line(.beef, eight, .ounce), Line(.cookedRice, two, .cup), Line(.peas, half, .cup)],
                notes: "Cook fresh or frozen vegetables according to the package instructions. Drain canned vegetables before measuring.",
                method: ["Cook fresh or frozen vegetables according to the package instructions. Drain canned vegetables before measuring.",
                         "Break up the ground beef in a skillet over medium heat. Cook until a food thermometer reads 160°F (71.1°C) throughout. Drain excess fat.",
                         "Use freshly cooked rice. Divide the hot rice between two bowls.",
                         "Stir the peas into the cooked beef. Heat through and spoon over the rice."],
                minutes: 20, usesStovetop: true),
            Pattern(number: 7, title: "Bean and corn tacos",
                lines: [Line(.cookedBeans, .one, .cup), Line(.corn, half, .cup), Line(.tortillas, four, .count)],
                notes: "Cook fresh or frozen vegetables according to the package instructions. Drain canned vegetables before measuring.",
                method: ["Cook fresh or frozen vegetables according to the package instructions. Drain canned vegetables before measuring.",
                         "Lightly mash the cooked beans in a skillet. Mix in the corn and heat through.",
                         "Warm the tortillas in a dry skillet. Divide the filling among the tortillas and fold them in half."],
                minutes: 15, usesStovetop: true),
            Pattern(number: 8, title: "Rice with scrambled eggs and peas",
                lines: [Line(.eggs, four, .count), Line(.cookedRice, two, .cup), Line(.peas, half, .cup)],
                notes: "Cook fresh or frozen vegetables according to the package instructions. Drain canned vegetables before measuring.",
                method: ["Cook fresh or frozen vegetables according to the package instructions. Drain canned vegetables before measuring.",
                         "Combine freshly cooked rice and peas in a nonstick skillet over medium heat.",
                         "Beat the eggs. Stir them into the skillet and cook until firm, with no liquid egg remaining."],
                minutes: 15, usesStovetop: true),
            Pattern(number: 9, title: "Pasta with ground beef and tomato sauce",
                lines: [Line(.pasta, six, .ounce), Line(.beef, eight, .ounce), Line(.sauce, .one, .cup)],
                notes: "Cook the pasta in water according to the package instructions, then drain.",
                method: ["Cook the pasta in water according to the package instructions, then drain.",
                         "Break up the ground beef in a skillet over medium heat. Cook until a food thermometer reads 160°F (71.1°C) throughout. Drain excess fat.",
                         "Stir the tomato sauce into the cooked beef and simmer for 5 minutes. Toss with the pasta."],
                minutes: 30, usesStovetop: true),
            Pattern(number: 10, title: "Scrambled egg quesadillas",
                lines: [Line(.eggs, four, .count), Line(.tortillas, four, .count), Line(.cheese, half, .cup)],
                notes: "Warm a nonstick skillet over medium heat.",
                method: ["Warm a nonstick skillet over medium heat.",
                         "Beat the eggs. Stir them into the skillet and cook until firm, with no liquid egg remaining.",
                         "Divide the eggs and cheese among four tortillas. Fold each in half and warm in the skillet until the cheese melts."],
                minutes: 15, usesStovetop: true),
            Pattern(number: 11, title: "Rice and beans with salsa",
                lines: [Line(.cookedRice, two, .cup), Line(.cookedBeans, .one, .cup), Line(.salsa, half, .cup)],
                notes: "Use freshly cooked rice. Divide the hot rice between two bowls.",
                method: ["Use freshly cooked rice. Divide the hot rice between two bowls.",
                         "Warm the cooked beans in a pan. Spoon them over the rice and top with salsa."],
                minutes: 10, usesStovetop: true),
            Pattern(number: 12, title: "Toasted tomato and cheese sandwiches",
                lines: [Line(.bread, four, .count), Line(.cheese, half, .cup), Line(.tomato, .one, .count)],
                notes: "Wash and slice the tomato. Divide the slices and cheese between two slices of bread. Top with the remaining bread.",
                method: ["Wash and slice the tomato. Divide the slices and cheese between two slices of bread. Top with the remaining bread.",
                         "Toast the sandwiches in a dry skillet over medium heat, turning once, until the cheese melts."],
                minutes: 15, usesStovetop: true),
            Pattern(number: 13, title: "Pasta with tuna and peas",
                lines: [Line(.tuna, four, .ounce), Line(.pasta, six, .ounce), Line(.peas, half, .cup)],
                notes: "Cook the pasta in water according to the package instructions, then drain.",
                method: ["Cook the pasta in water according to the package instructions, then drain.",
                         "Cook fresh or frozen vegetables according to the package instructions. Drain canned vegetables before measuring.",
                         "Flake the drained tuna into the pasta. Stir in the peas and heat through."],
                minutes: 20, usesStovetop: true),
            Pattern(number: 14, title: "Potato and cheese scramble",
                lines: [Line(.eggs, four, .count), Line(.potatoes, eight, .ounce), Line(.cheese, half, .cup)],
                notes: "Wash and dice the potatoes. Boil in water until tender, drain and transfer to a nonstick skillet over medium heat.",
                method: ["Wash and dice the potatoes. Boil in water until tender, drain and transfer to a nonstick skillet over medium heat.",
                         "Beat the eggs. Stir them into the skillet and cook until firm, with no liquid egg remaining.",
                         "Sprinkle with cheese and cover until melted."],
                minutes: 25, usesStovetop: true),
            Pattern(number: 15, title: "Tomato stew with beans and corn",
                lines: [Line(.cookedBeans, .one, .cup), Line(.sauce, .one, .cup), Line(.corn, half, .cup)],
                notes: "Cook fresh or frozen vegetables according to the package instructions. Drain canned vegetables before measuring.",
                method: ["Cook fresh or frozen vegetables according to the package instructions. Drain canned vegetables before measuring.",
                         "Combine the cooked beans, tomato sauce and corn in a saucepan. Simmer for 10 minutes, stirring often."],
                minutes: 15, usesStovetop: true),
            Pattern(number: 16, title: "Spinach and egg wraps",
                lines: [Line(.eggs, four, .count), Line(.tortillas, four, .count), Line(.spinach, .one, .cup)],
                notes: "Wilt the washed spinach in a nonstick skillet.",
                method: ["Wilt the washed spinach in a nonstick skillet.",
                         "Beat the eggs. Stir them into the skillet and cook until firm, with no liquid egg remaining.",
                         "Divide the filling among the warm tortillas and roll them up."],
                minutes: 15, usesStovetop: true),
            Pattern(number: 17, title: "Tuna and spinach wraps",
                lines: [Line(.tuna, four, .ounce), Line(.spinach, .one, .cup), Line(.tortillas, four, .count)],
                notes: "Wash and dry the spinach. Spread it over four ready-to-eat tortillas.",
                method: ["Wash and dry the spinach. Spread it over four ready-to-eat tortillas.",
                         "Flake the drained tuna over the spinach and roll up the tortillas."],
                minutes: 10, usesStovetop: false),
            Pattern(number: 18, title: "Tomato and bean salsa bowls",
                lines: [Line(.tomato, two, .count), Line(.cookedBeans, two, .cup), Line(.salsa, half, .cup)],
                notes: "Use cooked beans that are ready to eat. Drain and divide between two bowls.",
                method: ["Use cooked beans that are ready to eat. Drain and divide between two bowls.",
                         "Wash and dice the tomatoes. Spoon them over the beans and finish with salsa."],
                minutes: 10, usesStovetop: false),
            Pattern(number: 19, title: "Tuna, tomato and cabbage salad",
                lines: [Line(.tuna, four, .ounce), Line(.tomato, two, .count), Line(.cabbage, two, .cup)],
                notes: "Wash the vegetables. Dice the tomatoes and toss with the shredded cabbage.",
                method: ["Wash the vegetables. Dice the tomatoes and toss with the shredded cabbage.",
                         "Flake the drained tuna, fold into the salad and divide between two bowls."],
                minutes: 10, usesStovetop: false),
            Pattern(number: 20, title: "Bean salad with peas and cheese",
                lines: [Line(.cookedBeans, .one, .cup), Line(.readyPeas, .one, .cup), Line(.cheese, half, .cup)],
                notes: "Use cooked beans that are ready to eat. Drain and divide between two bowls.",
                method: ["Use cooked beans that are ready to eat. Drain and divide between two bowls.",
                         "Mix in drained ready-to-eat peas. Top with shredded cheese."],
                minutes: 10, usesStovetop: false),
            Pattern(number: 21, title: "Spinach and potato tacos",
                lines: [Line(.spinach, .one, .cup), Line(.potatoes, eight, .ounce), Line(.tortillas, four, .count)],
                notes: "Wash and dice the potatoes. Boil in water until tender, drain and transfer to a nonstick skillet over medium heat.",
                method: ["Wash and dice the potatoes. Boil in water until tender, drain and transfer to a nonstick skillet over medium heat.",
                         "Add washed spinach and stir until wilted. Divide among four warm tortillas."],
                minutes: 25, usesStovetop: true),
            Pattern(number: 22, title: "Eggs with tomatoes and salsa",
                lines: [Line(.eggs, four, .count), Line(.tomato, two, .count), Line(.salsa, half, .cup)],
                notes: "Wash and dice the tomatoes. Simmer them with the salsa in a nonstick skillet until thick.",
                method: ["Wash and dice the tomatoes. Simmer them with the salsa in a nonstick skillet until thick.",
                         "Beat the eggs. Stir them into the skillet and cook until firm, with no liquid egg remaining."],
                minutes: 15, usesStovetop: true),
            Pattern(number: 23, title: "Cheesy corn and potato skillet",
                lines: [Line(.cheese, half, .cup), Line(.corn, .one, .cup), Line(.potatoes, eight, .ounce)],
                notes: "Cook fresh or frozen vegetables according to the package instructions. Drain canned vegetables before measuring.",
                method: ["Cook fresh or frozen vegetables according to the package instructions. Drain canned vegetables before measuring.",
                         "Wash and dice the potatoes. Boil in water until tender, drain and transfer to a nonstick skillet over medium heat.",
                         "Mix the corn with the potatoes. Heat through, top with cheese and cover until it melts."],
                minutes: 25, usesStovetop: true),
            Pattern(number: 24, title: "Rice with tuna and spinach",
                lines: [Line(.cookedRice, two, .cup), Line(.tuna, four, .ounce), Line(.spinach, .one, .cup)],
                notes: "Wilt the washed spinach in a nonstick skillet.",
                method: ["Wilt the washed spinach in a nonstick skillet.",
                         "Stir freshly cooked rice and flaked, drained tuna into the spinach. Heat through and serve in two bowls."],
                minutes: 15, usesStovetop: true),
            Pattern(number: 25, title: "Cheese quesadillas",
                lines: [Line(.cheese, .one, .cup), Line(.tortillas, four, .count)],
                notes: "Divide the cheese among four tortillas and fold each one in half.",
                method: ["Divide the cheese among four tortillas and fold each one in half.",
                         "Toast both sides in a skillet until the cheese melts."],
                minutes: 10, usesStovetop: true),
            Pattern(number: 26, title: "Tomato and egg scramble",
                lines: [Line(.tomato, two, .count), Line(.eggs, four, .count)],
                notes: "Wash and chop the tomatoes. Cook in a nonstick skillet until soft.",
                method: ["Wash and chop the tomatoes. Cook in a nonstick skillet until soft.",
                         "Beat the eggs. Stir them into the skillet and cook until firm, with no liquid egg remaining."],
                minutes: 15, usesStovetop: true),
            Pattern(number: 27, title: "Bean and salsa bowls",
                lines: [Line(.cookedBeans, two, .cup), Line(.salsa, half, .cup)],
                notes: "Use cooked beans that are ready to eat. Drain and divide between two bowls.",
                method: ["Use cooked beans that are ready to eat. Drain and divide between two bowls.",
                         "Swirl half the salsa into each bowl of beans."],
                minutes: 5, usesStovetop: false),
            Pattern(number: 28, title: "Tuna sandwiches",
                lines: [Line(.tuna, four, .ounce), Line(.bread, four, .count)],
                notes: "Flake the drained canned tuna and spread it over two slices of bread.",
                method: ["Flake the drained canned tuna and spread it over two slices of bread.",
                         "Top with the remaining slices and cut each sandwich in half."],
                minutes: 5, usesStovetop: false),
            // A heated option for ordinary peas. The cold salad still
            // explicitly requires confirmed ready-to-eat peas.
            Pattern(number: 29, title: "Cheesy bean and pea skillet",
                lines: [Line(.cookedBeans, .one, .cup), Line(.peas, .one, .cup), Line(.cheese, half, .cup)],
                notes: "Cook the peas according to the package directions, then drain.",
                method: ["Cook the peas according to the package directions, then drain.",
                         "Stir the peas and cooked beans together in a skillet. Heat through, then top with shredded cheese and let it melt."],
                minutes: 15, usesStovetop: true),
            Pattern(number: 30, title: "Scrambled eggs on toast",
                lines: [Line(.eggs, four, .count), Line(.bread, four, .count)],
                notes: "Toast both sides of the bread in a dry skillet. Put two slices on each plate.",
                method: ["Toast both sides of the bread in a dry skillet. Put two slices on each plate.",
                         "Beat the eggs and stir in a nonstick skillet until firm. Use a food thermometer to check for 160°F (71.1°C).",
                         "Spoon the eggs onto the toast and serve."],
                minutes: 12, usesStovetop: true),
            Pattern(number: 31, title: "Beef and potato hash",
                lines: [Line(.beef, eight, .ounce), Line(.potatoes, eight, .ounce)],
                notes: "Scrub the potatoes, cut into small cubes and boil in water until tender. Drain.",
                method: ["Scrub the potatoes, cut into small cubes and boil in water until tender. Drain.",
                         "In a separate skillet, break up and cook the ground beef. Check for 160°F (71.1°C) with a food thermometer.",
                         "Fold in the potatoes. Cook until the edges are golden and divide between two plates."],
                minutes: 30, usesStovetop: true),
            Pattern(number: 32, title: "Potatoes in salsa",
                lines: [Line(.salsa, half, .cup), Line(.potatoes, eight, .ounce)],
                notes: "Scrub the potatoes, cut into small cubes and boil in water until tender. Drain.",
                method: ["Scrub the potatoes, cut into small cubes and boil in water until tender. Drain.",
                         "Return the potatoes to the pan with the salsa. Simmer until hot, then lightly mash with a fork."],
                minutes: 25, usesStovetop: true),
            Pattern(number: 33, title: "Spinach pasta",
                lines: [Line(.spinach, two, .cup), Line(.pasta, six, .ounce)],
                notes: "Cook the pasta in water according to the package instructions.",
                method: ["Cook the pasta in water according to the package instructions.",
                         "Wash the spinach. Stir it into the boiling pasta water for the last minute of cooking.",
                         "Drain, leaving a spoonful of cooking water to toss with the pasta and spinach."],
                minutes: 18, usesStovetop: true),
            Pattern(number: 34, title: "Tomato rice bowls",
                lines: [Line(.sauce, .one, .cup), Line(.cookedRice, two, .cup)],
                notes: "Stir cooked rice and tomato sauce together in a saucepan. Add a splash of water if the rice sticks.",
                method: ["Stir cooked rice and tomato sauce together in a saucepan. Add a splash of water if the rice sticks.",
                         "Stir over medium heat until the rice reaches 165°F (74°C) throughout. Check with a food thermometer."],
                minutes: 12, usesStovetop: true),
            Pattern(number: 35, title: "Cabbage and egg skillet",
                lines: [Line(.cabbage, two, .cup), Line(.eggs, four, .count)],
                notes: "Soften the washed cabbage with a splash of water in a covered skillet. Transfer to two plates.",
                method: ["Soften the washed cabbage with a splash of water in a covered skillet. Transfer to two plates.",
                         "Beat the eggs and stir in a nonstick skillet until firm. Use a food thermometer to check for 160°F (71.1°C).",
                         "Serve the scrambled eggs over the cabbage."],
                minutes: 16, usesStovetop: true),
            Pattern(number: 36, title: "Beef and cabbage in salsa",
                lines: [Line(.cabbage, two, .cup), Line(.beef, eight, .ounce), Line(.salsa, half, .cup)],
                notes: "Steam the washed cabbage in a covered skillet with a splash of water until tender.",
                method: ["Steam the washed cabbage in a covered skillet with a splash of water until tender.",
                         "In a separate skillet, break up and cook the ground beef. Check for 160°F (71.1°C) with a food thermometer.",
                         "Add the cabbage and salsa to the cooked beef. Stir together and heat through."],
                minutes: 25, usesStovetop: true),
            Pattern(number: 37, title: "Tomato and cheese toast",
                lines: [Line(.bread, four, .count), Line(.sauce, .one, .cup), Line(.cheese, half, .cup)],
                notes: "Simmer the tomato sauce in a small pan until thick enough to spread.",
                method: ["Simmer the tomato sauce in a small pan until thick enough to spread.",
                         "Toast one side of the bread in a skillet. Flip, spread with sauce and sprinkle with cheese.",
                         "Cover and heat gently until the cheese melts."],
                minutes: 12, usesStovetop: true),
            Pattern(number: 38, title: "Toasted spinach and cheese sandwiches",
                lines: [Line(.spinach, two, .cup), Line(.cheese, half, .cup), Line(.bread, four, .count)],
                notes: "Wash the spinach. Wilt it in a hot skillet and drain well.",
                method: ["Wash the spinach. Wilt it in a hot skillet and drain well.",
                         "Layer spinach and cheese between slices of bread to make two sandwiches. Toast on both sides until the cheese melts."],
                minutes: 15, usesStovetop: true),
            Pattern(number: 39, title: "Tuna pasta with cabbage",
                lines: [Line(.pasta, six, .ounce), Line(.tuna, four, .ounce), Line(.cabbage, two, .cup)],
                notes: "Cook the pasta in water according to the package instructions.",
                method: ["Cook the pasta in water according to the package instructions.",
                         "Add the washed cabbage to the pasta for the last two minutes of cooking. Drain well.",
                         "Flake the drained canned tuna into the warm pasta and cabbage and toss to serve."],
                minutes: 20, usesStovetop: true)
        ]
    }()

    // Ranking protocol v2. Pattern numbers are permanent identifiers, independent of sort order.
    private static func code(_ number: UInt8) -> String { number < 10 ? "d0" + String(number) : "d" + String(number) }
    static let publicDishes: [String: [String]] = Dictionary(uniqueKeysWithValues: revisionOne.filter {
        // Only released dishes have public links and v2/v3 ranking codes.
        // Newer originals work offline and share as plain recipe text.
        (1...29).contains($0.number)
    }.map { pattern in
        (code(pattern.number), pattern.lines.map { $0.form.token })
    })
    private static let publicNames: [String: Set<String>] = {
        var result: [String: Set<String>] = [:]
        for form in Form.allCases {
            for name in form.aliases + form.recognizableNames {
                result[normalizedName(name), default: []].insert(form.token)
            }
        }
        return result
    }()
    private static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
    static func publicToken(for name: String) -> String? {
        guard let keys = publicNames[normalizedName(name)], keys.count == 1 else { return nil }
        return keys.first
    }
    static func publicCode(for recipe: MealTemplate) -> String? {
        // Rank only unmodified originals with an approved public identifier.
        guard let value = shareCode(for: recipe), publicDishes[value] != nil else { return nil }
        return value
    }
    static func shareCode(for recipe: MealTemplate) -> String? {
        guard patterns.contains(recipe), let record = revisionOne.first(where: { id($0.number) == recipe.id }) else { return nil }
        return code(record.number)
    }
    static func reviewNames(for ingredient: MealIngredient, in recipe: MealTemplate, includeGeneric: Bool) -> [String] {
        guard let record = revisionOne.first(where: { id($0.number) == recipe.id }),
              let index = recipe.ingredients.firstIndex(of: ingredient), record.lines.indices.contains(index) else { return [] }
        let form = record.lines[index].form
        return form.recognizableNames + (includeGeneric ? form.localHints : [])
    }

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
