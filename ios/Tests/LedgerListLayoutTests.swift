import XCTest
import PDFKit
import UIKit
import SwiftUI
import CoreDomain
@testable import RoomInTheCart

@MainActor final class LedgerListLayoutTests: XCTestCase {
    func testPastedGroceryHasDirectAmountEditorUntilAPickOrSecondContribution() throws {
        var shop = ShoppingLedger()
        try shop.commitImport(shop.stageImport(text: "Bananas\nLimes", source: .paste))
        let id = try XCTUnwrap(shop.lines.first?.id)
        let source = try XCTUnwrap(shop.contributions(forLineID: id).first)
        func direct(_ value: ShoppingLedger) -> LedgerContribution? {
            guard let line = value.lines.first(where: { $0.id == id }) else { return nil }
            return value.ordinaryQuantitySource(for: line, contributions: value.contributions(forLineID: id),
                                                typedItemBatches: value.directEntryBatchIDs)
        }
        XCTAssertEqual(direct(shop)?.id, source.id)
        let six = Quantity(amount: try Rational(6), unit: .count, originalLiteral: "6")
        try shop.updateContribution(contributionID: source.id, quantity: six, notes: "")
        try shop.pickPart(lineID: id, amount: .one, expectedRevision: shop.revisionID)
        XCTAssertNil(direct(shop))
        try shop.undoTripChange(lineID: id, expectedRevision: shop.revisionID)
        XCTAssertEqual(direct(shop)?.quantity, six)
        try shop.addProtectedNeed(name: "Bananas", quantity: Quantity(amount: .one, unit: .count, originalLiteral: "1"),
                                  purpose: "Lunch", within: source.id)
        XCTAssertNil(direct(shop))
        XCTAssertFalse(shop.lines.first(where: { $0.id == id })?.isChecked ?? true)
    }

    func testChangedImportNeedsReviewAndCannotRemoveLaterWorkOrAnotherList() throws {
        var shop = ShoppingLedger()
        try shop.commitImport(shop.stageImport(text: "6 Eggs\nToast", source: .paste))
        let workspaceID = UUID()
        let batch = try XCTUnwrap(shop.importBatches.last)
        let eggs = try XCTUnwrap(shop.lines.first { $0.name == "Eggs" })
        var layout = LedgerListLayout()
        func request() throws -> GroceryImportUndo {
            try XCTUnwrap(GroceryImportUndo(batch: batch, shop: shop, layout: layout,
                                            workspaceID: workspaceID, workspaceRevision: 12))
        }
        let fresh = try request()
        XCTAssertEqual(fresh.count, 2)
        XCTAssertTrue(fresh.grocerySummary.contains("Eggs"))
        XCTAssertTrue(fresh.grocerySummary.contains("Toast"))
        XCTAssertFalse(fresh.needsReview)
        let shopRevision = shop.revisionID
        try shop.setMainTripReason(eggs.id, replacing: nil, expectedRevision: shopRevision)
        XCTAssertTrue(try request().needsReview)
        try shop.setMainTripReason(nil, replacing: eggs.id, expectedRevision: shopRevision)
        try shop.setEmptyJug(.toPack, replacing: nil, for: eggs.id, expectedRevision: shopRevision)
        XCTAssertTrue(try request().needsReview)
        XCTAssertEqual(shop.revisionID, shopRevision)
        try shop.setEmptyJug(nil, replacing: .toPack, for: eggs.id, expectedRevision: shopRevision)
        XCTAssertFalse(try request().needsReview)
        try layout.setDepartment("Cold", for: eggs, in: shop, remember: false)
        XCTAssertTrue(fresh.isCurrent(in: shop, workspaceID: workspaceID, workspaceRevision: 12))
        XCTAssertFalse(fresh.isCurrent(in: shop, workspaceID: workspaceID, workspaceRevision: 13))
        XCTAssertThrowsError(try fresh.apply(to: &shop, workspaceID: workspaceID, workspaceRevision: 13))
        XCTAssertTrue(try request().needsReview)
        layout = LedgerListLayout()
        try shop.updateLine(lineID: eggs.id, name: "Brown eggs", notes: "Free range", aisle: eggs.aisle)
        XCTAssertThrowsError(try fresh.apply(to: &shop, workspaceID: workspaceID, workspaceRevision: 12))
        let edited = try request()
        XCTAssertTrue(edited.needsReview)
        XCTAssertTrue(edited.grocerySummary.contains("Brown eggs"))
        XCTAssertFalse(edited.grocerySummary.contains("Free range"))
        XCTAssertThrowsError(try edited.apply(to: &shop, workspaceID: UUID(), workspaceRevision: 12))
        XCTAssertThrowsError(try edited.apply(to: &shop, workspaceID: workspaceID, workspaceRevision: 13))
        try shop.setChecked(lineID: eggs.id, checked: true)
        XCTAssertThrowsError(try edited.apply(to: &shop, workspaceID: workspaceID, workspaceRevision: 12))
        let checked = try request()
        XCTAssertTrue(checked.needsReview)
        XCTAssertEqual(shop.remainingEntries(in: batch).count, 2)
        try checked.apply(to: &shop, workspaceID: workspaceID, workspaceRevision: 12)
        XCTAssertTrue(shop.remainingEntries(in: batch).isEmpty)
    }

    func testImportUndoNamesOnlyTheGroceriesStillAffectedByThisBatch() throws {
        var shop = ShoppingLedger()
        try shop.commitImport(shop.stageImport(text: "Cereal", source: .paste))
        try shop.commitImport(shop.stageImport(text: "Limes\nMilk\nOats\nBread", source: .paste))
        let batch = try XCTUnwrap(shop.importBatches.last)
        let request = try XCTUnwrap(GroceryImportUndo(batch: batch, shop: shop, layout: LedgerListLayout(),
            workspaceID: UUID(), workspaceRevision: 2))
        XCTAssertEqual(request.count, 4)
        XCTAssertFalse(request.grocerySummary.contains("Cereal"))
        XCTAssertTrue(request.grocerySummary.contains("Limes"))
        XCTAssertTrue(request.grocerySummary.contains("Milk"))
        XCTAssertTrue(request.grocerySummary.contains("Oats"))
        XCTAssertFalse(request.grocerySummary.contains("Bread"))
        XCTAssertTrue(request.grocerySummary.contains("1"))
    }

    func testGroceryRemovalKeepsTheLastDirectEntryRestorableAndDoesNotRemoveOtherSources() throws {
        var shop = ShoppingLedger()
        try shop.commitImport(shop.stageImport(text: "6 Eggs\nToast", source: .paste))
        let id = try XCTUnwrap(shop.lines.first(where: { $0.name == "Eggs" })?.id)
        let egg = try XCTUnwrap(shop.contributions(forLineID: id).first)
        try shop.updateContribution(contributionID: egg.id, quantity: egg.quantity, notes: "Free range")
        let source = try XCTUnwrap(shop.contributions(forLineID: id).first)
        let removal = GroceryEntryRemoval(source: source, in: shop)
        XCTAssertEqual(removal, .trash("Eggs"))
        try removal.apply(source: source, to: &shop)
        XCTAssertTrue(shop.lines.first { $0.id == id }?.isTrashed == true)
        XCTAssertThrowsError(try removal.apply(source: source, to: &shop))
        try shop.restore(lineID: id)
        XCTAssertFalse(try XCTUnwrap(shop.lines.first { $0.id == id }).isTrashed)
        var picked = shop
        try picked.pickPart(lineID: id, amount: .one, expectedRevision: picked.revisionID)
        XCTAssertEqual(GroceryEntryRemoval(source: source, in: picked), .trash("Eggs"))
        try removal.apply(source: source, to: &picked)
        try picked.restore(lineID: id)
        XCTAssertEqual(try picked.pickedQuantity(forLineID: id)?.amount, .one)
        try picked.setChecked(lineID: id, checked: true)
        XCTAssertEqual(GroceryEntryRemoval(source: source, in: picked), .trash("Eggs"))
        XCTAssertEqual(shop.contributions(forLineID: id), [source])
        XCTAssertEqual(try shop.quantity(forLineID: id)?.amount, try Rational(6))
        try shop.addProtectedNeed(name: "Eggs", quantity: Quantity(amount: .one, unit: .count, originalLiteral: "1"),
                                  purpose: "Lunch", within: source.id)
        XCTAssertThrowsError(try removal.apply(source: source, to: &shop))
        let protected = try XCTUnwrap(shop.contributions(forLineID: id).first { $0.id != source.id })
        let oneSource = GroceryEntryRemoval(source: protected, in: shop)
        XCTAssertEqual(oneSource, .removeSource)
        try oneSource.apply(source: protected, to: &shop)
        XCTAssertEqual(shop.contributions(forLineID: id), [source])
        XCTAssertFalse(try XCTUnwrap(shop.lines.first { $0.id == id }).isTrashed)
    }

    func testDinnerAisleAndFinishSummaryRespectHiddenRemovedCoveredAndPickedRows() throws {
        var shop = ShoppingLedger()
        let dinner = try shop.chooseMeal(MealTemplate(title: "Tomato pasta", ingredients: [
            .init(name: "Tomatoes", quantity: nil), .init(name: "Pasta", quantity: nil)
        ]))
        let choice = try XCTUnwrap(AisleDinner.choices(in: shop).first)
        let tomatoes = try XCTUnwrap(shop.lines.first(where: { $0.name == "Tomatoes" })).id
        let pasta = try XCTUnwrap(shop.lines.first(where: { $0.name == "Pasta" })).id
        XCTAssertEqual(choice.id, dinner)
        XCTAssertEqual(choice.lineIDs, [tomatoes, pasta])
        XCTAssertEqual(choice.stillOnList(in: shop, excluding: [pasta]).map(\.id), [tomatoes])
        try shop.setChecked(lineID: tomatoes, checked: true)
        XCTAssertTrue(choice.stillOnList(in: shop, excluding: [pasta]).isEmpty)
        try shop.trash(lineID: tomatoes)
        XCTAssertEqual(AisleDinner.choices(in: shop).first?.lineIDs, [pasta])
        try shop.setMealHidden(occurrenceID: dinner, hidden: true)
        XCTAssertTrue(AisleDinner.choices(in: shop).isEmpty)
        let source = try XCTUnwrap(shop.contributions(forLineID: pasta).first)
        XCTAssertEqual(ledgerSourceLabel(source, shop: shop), ledgerText("Dinner"))
        try shop.setMealHidden(occurrenceID: dinner, hidden: false)
        try shop.removeMeal(occurrenceID: dinner)
        XCTAssertTrue(AisleDinner.choices(in: shop).isEmpty)
    }

    func testJournalSourceMarksRespectRoomForTheSourceWords() throws {
        func render(_ title: String, kind: JournalSourceKind?, width: CGFloat,
                    size: DynamicTypeSize, scheme: ColorScheme) throws -> Data {
            let label = JournalSourceLabel(kind: kind, title: title)
                .font(.body).foregroundStyle(Theme.ink)
                .frame(width: width, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .background(Theme.surface)
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: label)
            renderer.scale = 1
            return try XCTUnwrap(renderer.uiImage?.pngData())
        }

        for scheme in [ColorScheme.light, .dark] {
            let compact = try [.shoppingList, .pantryCount, .receipt].map { (kind: JournalSourceKind) in
                try render("Recibo", kind: kind, width: 240, size: .large, scheme: scheme)
            }
            XCTAssertEqual(Set(compact).count, 3)
            let plain = try render("Recibo", kind: nil, width: 240, size: .large, scheme: scheme)
            XCTAssertFalse(compact.contains(plain))

            let longSource = "Recuento de despensa confirmado a mano"
            let marked = try render(longSource, kind: .pantryCount, width: 150, size: .accessibility5, scheme: scheme)
            let words = try render(longSource, kind: nil, width: 150, size: .accessibility5, scheme: scheme)
            XCTAssertEqual(marked, words)
        }
    }

    private func populated(_ branch: String) throws -> ShoppingLedger {
        var shop = ShoppingLedger(title: "Saturday list", basis: ShopBasis(branch: branch))
        for (name, aisle) in [("Apples", "Produce"), ("Milk", "Dairy"), ("Soap", "")] {
            let id = try shop.addManualLine(name: name, quantity: Quantity(amount: .one, unit: .count, originalLiteral: "1 item"), notes: "Private note")
            try shop.updateLine(lineID: id, name: name, notes: "Private note", aisle: aisle)
        }
        return shop
    }

    func testShoppingRowsAndSpokenAmountsUseSingularUnitsForExactFractions() throws {
        let quarter = try Rational(1, 4)
        let need = Quantity(amount: quarter, unit: .cup, originalLiteral: "1/4")
        var shop = ShoppingLedger()
        _ = try shop.chooseMeal(.init(title: "Rice bowls", ingredients: [.init(name: "Corn kernels", quantity: need)]))
        let line = try XCTUnwrap(shop.lines.first)
        let measure = try XCTUnwrap(TripMeasure(shop, line: line, packages: []))
        let label = "1/4 " + tr("US cup")
        XCTAssertEqual(shop.groceryRowAmount(line, measure: measure), label)
        XCTAssertEqual(shop.tripAmountLabel(line, measure: measure), label)
        XCTAssertEqual(shop.shoppingRowQuantity(for: line), label)
        XCTAssertEqual(shop.contributions(forLineID: line.id).first?.sourceQuantityLabel, label)
        XCTAssertEqual(try shop.quantity(forLineID: line.id)?.amount, quarter)
        XCTAssertEqual(measure.display(.zero), "0 " + tr("US cups"))
        XCTAssertEqual(measure.display(.one), "1 " + tr("US cup"))
        XCTAssertEqual(measure.display(try Rational(3, 2)), "3/2 " + tr("US cups"))
        XCTAssertEqual(ledgerQuantity(.init(amount: try Rational(3, 4), unit: .pound, originalLiteral: "0.75")),
                       "3/4 " + pTr("pound"))
    }

    func testShoppingRowRetainsDeliberateUnmeasuredRecipeDecision() throws {
        var shop = ShoppingLedger()
        _ = try shop.chooseMeal(.init(title: "Sopa", ingredients: [
            .init(name: "Maíz", quantity: nil, checkedWithoutAmount: true),
            .init(name: "Caldo", quantity: nil)
        ]))
        let corn = try XCTUnwrap(shop.lines.first { $0.name == "Maíz" })
        let broth = try XCTUnwrap(shop.lines.first { $0.name == "Caldo" })
        XCTAssertEqual(shop.shoppingRowQuantity(for: corn), tonightText("Checked by hand · unmeasured"))
        XCTAssertNil(try shop.quantity(forLineID: corn.id))
        XCTAssertEqual(shop.shoppingRowQuantity(for: broth), ledgerText("Quantity unresolved"))
    }

    func testOnlyOneUnqualifiedNameOmitsTheQuantityFromShoppingRows() throws {
        var shop = ShoppingLedger()
        let oats = try XCTUnwrap(QuickGrocery.stage("Oats", in: shop))
        try shop.commitImport(oats)
        let plain = try XCTUnwrap(shop.lines.first)
        XCTAssertNil(shop.shoppingRowQuantity(for: plain))
        XCTAssertNil(try shop.quantity(forLineID: plain.id))
        XCTAssertEqual(ledgerQuantity(try shop.quantity(forLineID: plain.id)), ledgerText("Quantity unresolved"))

        try shop.updateLine(lineID: plain.id, name: "Rolled oats", notes: "", aisle: "")
        let renamed = try XCTUnwrap(shop.lines.first)
        XCTAssertNil(shop.shoppingRowQuantity(for: renamed))
        XCTAssertNil(try shop.quantity(forLineID: renamed.id))
        XCTAssertEqual(shop.contributions(forLineID: renamed.id).map(\.originalText), ["Oats"])
        try shop.updateLine(lineID: plain.id, name: "2 bags of oats", notes: "", aisle: "")
        XCTAssertEqual(shop.shoppingRowQuantity(for: try XCTUnwrap(shop.lines.first)), ledgerText("Quantity unresolved"))

        let unknown = try shop.stageImport(text: "2–3 bags of rice")
        try shop.commitImport(unknown)
        XCTAssertEqual(shop.shoppingRowQuantity(for: try XCTUnwrap(shop.lines.last)), ledgerText("Quantity unresolved"))

        _ = try shop.addProtectedNeed(name: "Milk", quantity: nil, purpose: "School lunch")
        XCTAssertEqual(shop.shoppingRowQuantity(for: try XCTUnwrap(shop.lines.last)), ledgerText("Quantity unresolved"))

        let amount = Quantity(amount: .one, unit: .count, originalLiteral: "1")
        _ = try shop.addManualLine(name: "Apple", quantity: amount)
        XCTAssertEqual(shop.shoppingRowQuantity(for: try XCTUnwrap(shop.lines.last)), ledgerQuantity(amount))
    }

    func testOptionalGroceriesAndOuterPackageCountsRetainTheirUnderlyingEvidence() throws {
        var shop = ShoppingLedger()
        let preview = try shop.stageImport(text: "cilantro\n1 lata de garbanzos\n2 cans of beans\n2–3 bags of rice")
        try shop.commitImport(preview)
        let lines = shop.lines
        XCTAssertEqual(lines.count, 4)
        let display: [String?] = [nil, ledgerFormat("%lld can", 1), ledgerFormat("%lld cans", 2), ledgerQuantity(nil)]
        XCTAssertEqual(lines.map { shop.shoppingRowQuantity(for: $0) }, display)
        XCTAssertEqual(TripHandoffRow.outstanding(in: shop).map(\.amount), display)
        for line in lines { XCTAssertNil(try shop.quantity(forLineID: line.id)) }
        let source = try XCTUnwrap(shop.contributions(forLineID: lines[1].id).first)
        XCTAssertEqual(source.originalText, "1 lata de garbanzos")
        XCTAssertEqual(source.originalPack?.count, 1)
        XCTAssertNil(source.originalPack?.amountPerPack)
        XCTAssertEqual(source.notes, "Review the pack count and usable amount in each pack.")
    }

    func testEditedGroceryPackagesAppearInWorkingRowsDetailsAndHandoff() throws {
        var shop = ShoppingLedger()
        let milk = try XCTUnwrap(QuickGrocery.stage("Milk", in: shop))
        try shop.commitImport(milk)
        let line = try XCTUnwrap(shop.lines.first)
        let source = try XCTUnwrap(shop.contributions.first)
        try shop.updateContribution(contributionID: source.id, quantity: nil, notes: "Private note",
                                    reviewedPackages: .init(count: 2, kind: .carton))
        let saved = try JSONDecoder().decode(ShoppingLedger.self, from: JSONEncoder().encode(shop))
        let label = "2 " + quickGroceryText("cartons")
        let edited = try XCTUnwrap(saved.contributions.first)
        XCTAssertEqual(edited.sourceQuantityLabel, label)
        XCTAssertEqual(saved.shoppingRowQuantity(for: line), label)
        XCTAssertEqual(saved.groceryRowAmount(line, measure: nil), label)
        XCTAssertEqual(saved.tripAmountLabel(line, measure: nil), label)
        XCTAssertEqual(TripHandoffRow.outstanding(in: saved).first?.text(includePack: true), "Milk · " + label)
        XCTAssertEqual(saved.ordinaryQuantitySource(for: line, contributions: [edited], typedItemBatches: saved.typedItemBatchIDs), edited)

        try shop.updateContribution(contributionID: source.id, quantity: nil, notes: "cartons", reviewedPackages: nil)
        XCTAssertNil(shop.shoppingRowQuantity(for: line))
        XCTAssertEqual(GroceryPackageCount(count: 1, kind: .bag).shoppingLabel, "1 " + quickGroceryText("bag"))
    }

    func testPartialCartonPickKeepsWorkingReceiptAndCheckoutQuantitiesDistinct() throws {
        struct Document: Encodable {
            let formatVersion = 1
            let workspace: LedgerWorkspace
        }
        var shop = ShoppingLedger()
        try shop.commitImport(XCTUnwrap(QuickGrocery.stage("2 Milk", in: shop)))
        let one = GroceryPackageCount(count: 1, kind: .carton)
        let two = GroceryPackageCount(count: 2, kind: .carton)
        let sourceID = try XCTUnwrap(shop.contributions.first?.id)
        let id = try XCTUnwrap(shop.lines.first?.id)
        try shop.updateContribution(contributionID: sourceID, quantity: nil, notes: "Private", reviewedPackages: two)
        try shop.pickPackages(lineID: id, packages: one, expectedRevision: shop.revisionID)
        let document = Document(workspace: LedgerWorkspace(shops: [shop], selectedShopID: shop.id))
        let data = try RecordsNativeCodec.canonical(document)
        let saved = try XCTUnwrap(RecordsNativeCodec.ledger(data).shops.first)
        let line = try XCTUnwrap(saved.lines.first)
        let remaining = tripFormat("%@ still needed", one.shoppingLabel)
        let summary = tripFormat("%@ of %@ picked · %@ still needed", one.shoppingLabel, two.shoppingLabel, one.shoppingLabel)
        XCTAssertEqual(saved.groceryRowAmount(line, measure: nil), remaining)
        XCTAssertEqual(saved.shoppingRowQuantity(for: line), remaining)
        XCTAssertEqual(saved.tripAmountLabel(line, measure: nil), summary)
        let handoff = try XCTUnwrap(TripHandoffRow.outstanding(in: saved).first)
        XCTAssertEqual(handoff.text(includePack: true), "Milk · " + one.shoppingLabel)
        let text = try LedgerReadableRecord.text(data)
        for field in [summary, two.shoppingLabel, "2 Milk", "Private", ledgerText("Quantity unresolved")] {
            XCTAssertTrue(text.contains(field), text)
        }
        XCTAssertThrowsError(try LedgerCheckoutAdapter.review(shop: saved, workspaceRevision: 1, previous: nil)) {
            XCTAssertEqual($0 as? LedgerCheckoutError, .missingQuantity)
        }
    }

    func testMixedGroceryPackageSourcesKeepTheirOwnUnits() throws {
        var shop = ShoppingLedger()
        let lineID = try shop.addManualLine(name: "Milk", quantity: .init(amount: .one, unit: .count, originalLiteral: "1"))
        let line = try XCTUnwrap(shop.lines.first)
        let first = try XCTUnwrap(shop.contributions.first)
        let other = try shop.stageImport(text: "2 Milk")
        try shop.commitImport(other, decisions: [other.lines[0].id: .addToLine(lineID)])
        try shop.updateContribution(contributionID: first.id, quantity: nil, notes: "", reviewedPackages: .init(count: 2, kind: .carton))
        XCTAssertEqual(shop.shoppingRowQuantity(for: line), ledgerQuantity(nil))
        try shop.updateContribution(contributionID: other.lines[0].id, quantity: nil, notes: "", reviewedPackages: .init(count: 1, kind: .bottle))
        let label = "2 " + quickGroceryText("cartons") + " + 1 " + quickGroceryText("bottle")
        XCTAssertEqual(shop.shoppingRowQuantity(for: line), label)
        XCTAssertEqual(TripHandoffRow.outstanding(in: shop).first?.amount, label)
        XCTAssertNil(try shop.quantity(forLineID: lineID))
        try shop.updateContribution(contributionID: other.lines[0].id, quantity: nil, notes: "", reviewedPackages: .init(count: 1, kind: .carton))
        XCTAssertEqual(shop.shoppingRowQuantity(for: line), "3 " + quickGroceryText("cartons"))
        XCTAssertNil(try shop.quantity(forLineID: lineID))
    }

    func testBulkPluralHintComparesOnlyIncludedRowsWithTheSameMeasuredAmount() throws {
        let shop = ShoppingLedger()
        let preview = try shop.stageImport(text: "2 manzanas\n2 manzana\n1 manzana\n2 kg manzana\n2 manzanas verdes")
        let original = LedgerImportReview.initialChoices(preview)
        let initial = LedgerImportReview(shop: shop, preview: preview, choices: original)
        XCTAssertEqual(initial.similarEarlierLines, [preview.lines[1].id: 0])
        XCTAssertEqual(initial.choices, original)
        var skipping = original
        skipping[preview.lines[0].id] = .skip
        let revised = LedgerImportReview(shop: shop, preview: preview, choices: skipping)
        XCTAssertTrue(revised.similarEarlierLines.isEmpty)
        XCTAssertEqual(revised.choices, skipping)

        let reverse = try shop.stageImport(text: "3 lime\n3 limes")
        let reverseReview = LedgerImportReview(shop: shop, preview: reverse, choices: LedgerImportReview.initialChoices(reverse))
        XCTAssertEqual(reverseReview.similarEarlierLines, [reverse.lines[1].id: 0])
        XCTAssertTrue(reverseReview.isComplete)

        let repeated = try shop.stageImport(text: "2 apples\n2 apples")
        let separate = Dictionary(uniqueKeysWithValues: repeated.lines.map { ($0.id, ImportResolution.addNew) })
        let keepBoth = LedgerImportReview(shop: shop, preview: repeated, choices: separate)
        XCTAssertEqual(keepBoth.similarEarlierLines, [repeated.lines[1].id: 0])
        XCTAssertTrue(keepBoth.isComplete)
        var saved = shop
        try saved.commitImport(repeated, decisions: keepBoth.choices)
        XCTAssertEqual(saved.lines.count, 2)
        XCTAssertEqual(saved.contributions.map(\.originalText), ["2 apples", "2 apples"])
    }

    func testImmediateRestoreExpiresOnListChangesAndRejectsAnotherWorkspace() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        let other = LedgerModel(databaseURL: directory.appendingPathComponent("other.sqlite"))
        await model.open()
        await other.open()
        var shop = ShoppingLedger(title: "Morning")
        let id = try shop.addManualLine(name: "Eggs", quantity: Quantity(amount: try Rational(6), unit: .count, originalLiteral: "6"))
        try shop.trash(lineID: id)
        let original = shop
        for ledger in [model, other] {
            let saved = await ledger.change(key: "seed") {
                $0.shops = [original]
                $0.selectedShopID = original.id
            }
            XCTAssertTrue(saved)
        }
        let shortcut = try XCTUnwrap(RemovedGrocery(model: model, lineID: id))
        XCTAssertEqual(shortcut.item(in: model)?.name, "Eggs")
        XCTAssertNil(shortcut.item(in: other))
        let wrongWorkspace = await shortcut.restore(in: other) { true }
        XCTAssertFalse(wrongWorkspace)
        let revoked = await shortcut.restore(in: model) { false }
        XCTAssertFalse(revoked)
        let next = await model.startShop(title: "Evening")
        XCTAssertTrue(next)
        XCTAssertNil(shortcut.item(in: model))
        await model.selectShop(original.id)
        XCTAssertNil(shortcut.item(in: model))
        let stale = await shortcut.restore(in: model) { true }
        XCTAssertFalse(stale)
        let current = try XCTUnwrap(RemovedGrocery(model: model, lineID: id))
        let restored = await current.restore(in: model) { true }
        XCTAssertTrue(restored)
        XCTAssertNil(current.item(in: model))
        XCTAssertNil(RemovedGrocery(model: model, lineID: id))
        XCTAssertEqual(try model.shop?.quantity(forLineID: id)?.amount, try Rational(6))
        XCTAssertTrue(other.shop?.lines.first?.isTrashed == true)
    }

    func testChangingPickupsClearsOnlyThePreviousListsFilter() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        await model.open()
        let started = await model.startShop(title: "Saturday")
        XCTAssertTrue(started)
        let first = try XCTUnwrap(model.shop?.id)
        model.search = "beans"
        await model.selectShop(first)
        let edited = await model.editShop(key: "add-beans", shopID: first) {
            _ = try $0.addManualLine(name: "beans", quantity: nil)
        }
        XCTAssertTrue(edited)
        XCTAssertEqual(model.search, "beans")
        let next = await model.startShop(title: "Sunday")
        XCTAssertTrue(next)
        XCTAssertEqual(model.search, "")
        model.search = "tomatoes"
        await model.selectShop(first)
        XCTAssertEqual(model.search, "")
        XCTAssertEqual(model.shop?.search(model.search).map(\.name), ["beans"])
    }

    func testRememberedDepartmentSurvivesRealLedgerReopenAndScopedRecordsProjection() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.sqlite")
        let model = LedgerModel(databaseURL: url)
        await model.open()
        let original = try populated("Market North")
        let starting = await model.change(key: "department-start") { workspace in
            workspace.shops = [original]
            workspace.selectedShopID = original.id
        }
        XCTAssertTrue(starting)
        let remembered = await model.change(key: "remember-apples") { workspace in
            try workspace.listLayout.setDepartment("Fresh fruit", for: original.lines[0], in: original, remember: true)
            try workspace.listLayout.setDepartment("Private cooler", for: original.lines[1], in: original, remember: true)
        }
        XCTAssertTrue(remembered)
        var next = ShoppingLedger(basis: ShopBasis(branch: "Market North"))
        let apples = try next.addManualLine(name: "Apples", quantity: nil)
        let created = await model.change(key: "next-department-list") { workspace in
            workspace.shops.append(next)
            workspace.selectedShopID = next.id
        }
        XCTAssertTrue(created)
        let reopened = LedgerModel(databaseURL: url)
        await reopened.open()
        let shop = try XCTUnwrap(reopened.shop)
        XCTAssertEqual(shop, next)
        let scoped = try RecordsNativeCodec.ledgerScope(reopened.workspace, shop: shop)
        XCTAssertEqual(scoped.listLayout.groups(shop: shop, search: "fruit").flatMap(\.lines).map(\.id), [apples])
        let restored = try JSONDecoder().decode(LedgerWorkspace.self, from: JSONEncoder().encode(scoped))
        XCTAssertEqual(restored.listLayout.groups(shop: shop).map(\.aisle), ["Fresh fruit"])
        let encoded = String(decoding: try JSONEncoder().encode(restored), as: UTF8.self)
        XCTAssertFalse(encoded.contains("Private cooler"))
        XCTAssertEqual(reopened.workspace.shops.first, original)
    }

    func testNewStoreNameCorrectionsPreserveReorderedAisles() throws {
        let shop = try populated("Market A")
        var layout = LedgerListLayout()
        _ = try layout.matchStore(in: shop, to: nil)
        try layout.setStoreOrder(["Dairy", "Produce"], in: shop)
        var draft = LedgerDepartmentOrderDraft(layout: layout, shop: shop)
        draft.select(.new, scope: .storeDefault, in: layout, shop: shop)
        XCTAssertFalse(draft.isNameValid(in: layout), "The initial branch name already belongs to another store.")
        XCTAssertEqual(draft.aisles, ["Produce", "Dairy"])
        draft.name = "Another market"
        XCTAssertTrue(draft.isNameValid(in: layout))
        draft.aisles.swapAt(0, 1)
        draft.name = "Market A"
        XCTAssertFalse(draft.isNameValid(in: layout))
        XCTAssertEqual(draft.aisles, ["Dairy", "Produce"])
        draft.name = "Market A Annex"
        XCTAssertTrue(draft.isNameValid(in: layout))
        XCTAssertEqual(draft.aisles, ["Dairy", "Produce"])
        try draft.matchChosenStore(in: &layout, shop: shop)
        try layout.setStoreOrder(draft.aisles, in: shop)
        XCTAssertEqual(layout.aisleNames(in: shop), ["Dairy", "Produce"])
        XCTAssertEqual(layout.departmentDirectory?.stores.values.first { $0.name == "Market A Annex" }?.order, draft.aisles)
    }

    func testStoreOrderShopOverrideSearchAndOriginalIdentitySurviveRelaunch() throws {
        var a = try populated("Market A")
        let b = try populated("Market A"), other = try populated("Market B")
        var workspace = LedgerWorkspace(shops: [a,b,other], selectedShopID: a.id)
        workspace.listLayout.storeAisles["Market A"] = ["Dairy", "Produce"]
        for shop in workspace.shops {
            var layout = ShopListLayout(); layout.mode = .aisle; layout.branch = shop.basis.branch
            workspace.listLayout.shopLayouts[shop.id.uuidString.lowercased()] = layout
        }
        workspace.listLayout.shopLayouts[a.id.uuidString.lowercased()]?.aisleOverride = ["Produce","Dairy"]
        workspace.listLayout.storeAisles["Other private store"] = ["Private group"]
        workspace.listLayout.storeAisles["Market A"]?.append("Other shop aisle")
        let scoped = try RecordsNativeCodec.ledgerScope(workspace, shop:b)
        XCTAssertEqual(scoped.listLayout.storeAisles,["Market A":["Dairy","Produce"]])
        XCTAssertEqual(scoped.listLayout.shopLayouts.keys.sorted(),[b.id.uuidString.lowercased()])
        let before = a.lines.map(\.id)
        workspace = try JSONDecoder().decode(LedgerWorkspace.self, from: JSONEncoder().encode(workspace))
        XCTAssertEqual(workspace.listLayout.groups(shop:b).map(\.aisle),["Dairy","Produce",""])
        XCTAssertEqual(workspace.listLayout.groups(shop:a).map(\.aisle),["Produce","Dairy",""])
        XCTAssertEqual(workspace.listLayout.groups(shop:other).map(\.aisle),["Produce","Dairy",""])
        XCTAssertEqual(workspace.listLayout.groups(shop:b, search:"Milk").flatMap(\.lines).map(\.id),[b.lines[1].id])
        workspace.listLayout.shopLayouts[a.id.uuidString.lowercased()]?.mode = .manual
        workspace.listLayout.shopLayouts[a.id.uuidString.lowercased()]?.lineOrder = Array(before.reversed())
        XCTAssertEqual(workspace.listLayout.groups(shop:a).flatMap(\.lines).map(\.id),Array(before.reversed()))
        try a.handle(lineID:before[0],by:"Sam"); try a.trash(lineID:before[1])
        XCTAssertEqual(workspace.listLayout.groups(shop:a).flatMap(\.lines).map(\.id),[before[2]])
        XCTAssertEqual(a.lines.map(\.id),before)
        workspace.listLayout.shopLayouts[a.id.uuidString.lowercased()]?.mode = .entered
        XCTAssertEqual(workspace.listLayout.groups(shop:workspace.shops[0]).flatMap(\.lines).map(\.id),before)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(workspace)) as? [String:Any])
        legacy.removeValue(forKey:"listLayout")
        let decoded = try JSONDecoder().decode(LedgerWorkspace.self,from:JSONSerialization.data(withJSONObject:legacy))
        XCTAssertEqual(decoded.listLayout,LedgerListLayout())
    }

    func testManualOrderPreservesHiddenPositionsThroughReorderAndReopen() throws {
        var shop = try populated("Corner Market")
        let ids = shop.lines.map(\.id)
        let checked = ids[0], handled = ids[1], trashed = ids[2]
        let first = try shop.addManualLine(name: "Wraps", quantity: nil)
        let second = try shop.addManualLine(name: "Wraps", quantity: nil)
        var layout = ShopListLayout()
        layout.mode = .manual
        // The trashed item and the second Wraps row have never been manually ranked.
        layout.lineOrder = [first, handled, checked]
        try shop.setChecked(lineID: checked, checked: true)
        try shop.handle(lineID: handled, by: "Shopper")
        try shop.trash(lineID: trashed)
        try layout.setActiveOrder([second, first], in: shop)
        XCTAssertEqual(layout.lineOrder, [second, handled, checked, trashed, first])
        XCTAssertThrowsError(try layout.setActiveOrder([first, first], in: shop))
        XCTAssertThrowsError(try layout.setActiveOrder([second], in: shop))
        try shop.reopen(lineID: checked)
        try shop.reopen(lineID: handled)
        try shop.restore(lineID: trashed)
        var saved = LedgerListLayout()
        saved.shopLayouts[shop.id.uuidString.lowercased()] = layout
        let restored = try JSONDecoder().decode(LedgerListLayout.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(restored.groups(shop: shop).flatMap(\.lines).map(\.id), [second, handled, checked, trashed, first])
        XCTAssertEqual(shop.lines.map(\.id), ids + [first, second])
    }

    func testPrintShowsOnlyRemainingAmountAndExcludesItemsAwaitingPantryReview() throws {
        var shop = ShoppingLedger(title: "Market")
        let pears = try shop.addManualLine(name: "Pears", quantity: .init(amount: Rational(3), unit: .count, originalLiteral: "3"))
        let covered = try shop.addManualLine(name: "Already at home", quantity: nil)
        let pending = try shop.addManualLine(name: "Pending review", quantity: nil)
        try shop.pickPart(lineID: pears, amount: Rational(2), expectedRevision: shop.revisionID)
        let layout = LedgerListLayout()
        let listing = LargePrintList(shop: shop, layout: layout)
        let visible = layout.groups(shop: shop, excluding: [covered, pending])
        let formatter = try XCTUnwrap(listing.printFormatter(groups: visible) as? UIMarkupTextPrintFormatter)
        let markup = try XCTUnwrap(formatter.markupText)
        let one = "1 " + UnitOfMeasure.count.ledgerLabel(for: .one)
        XCTAssertTrue(markup.contains("Pears"))
        XCTAssertTrue(markup.contains(tripFormat("%@ still needed", one)))
        XCTAssertFalse(markup.contains("Already at home"))
        XCTAssertFalse(markup.contains("Pending review"))
    }

    func testListPickerUsesStoresOrSavedOrderForMatchingNames() {
        let a = ShoppingLedger(title: "Market", basis: .init(branch: "West"))
        let b = ShoppingLedger(title: "Market", basis: .init(branch: "East"))
        let c = ShoppingLedger(title: "Market", basis: .init(branch: "East"))
        XCTAssertEqual(privateListLabel(a, among: [a]), "Market")
        XCTAssertEqual(privateListLabel(b, among: [a, b]), "Market · East")
        let all = [a, b, c]
        let names = all.map { privateListLabel($0, among: all) }
        XCTAssertEqual(Set(names).count, all.count)
        XCTAssertEqual(names[2], "Market · East · " + shopFormat("List %lld", Int64(3)))
    }

    func testSystemPrintFormatterPaginatesAndOmitsPrivateNotesAndInactiveItems() throws {
        var shop = try populated("Corner Market")
        try shop.handle(lineID: shop.lines[1].id, by: "Private helper")
        for i in 1...35 { _ = try shop.addManualLine(name: "Package number \(i)", quantity: nil) }
        let literal = "<Flour> & \"Rice\""
        _ = try shop.addManualLine(name: literal, quantity: nil)
        var imported = try shop.stageImport(text: "2 15 oz (425 g) cans of beans, no salt added")
        // Keep the shopper's edited total distinct from the package facts on the original label.
        imported.lines[0].quantity = Quantity(amount: try Rational(45), unit: .ounce, originalLiteral: "45")
        try shop.commitImport(imported)
        let captured = CaptureImportLine(originalText: "Private transcription", name: "rolled oats", packCount: 3,
            amountPerPack: Quantity(amount: try Rational(12), unit: .ounce, originalLiteral: "12 oz"), purpose: "Private breakfast", exclusions: ["added salt", "added salt"])
        let uncertain = CaptureImportLine(originalText: "Maybe eight bags", name: "lentils", packCount: 8,
            amountPerPack: captured.amountPerPack, unresolvedFields: [.packCount])
        try shop.commitImport(shop.stageCaptureImport(id: UUID(), originalText: "Voice draft", source: .voice, lines: [captured, uncertain]))
        let hidden = try shop.addManualLine(name: "Private extra", quantity: nil, exclusions: ["retired restriction"])
        try shop.setChecked(lineID: hidden, checked: true)
        _ = try shop.addManualLine(name: "Crackers", quantity: nil, exclusions: ["<sesame> & nuts"])
        let listing = LargePrintList(shop: shop, layout: LedgerListLayout())
        let renderer = LetterPageRenderer(formatter: listing.printFormatter())
        let data = UIGraphicsPDFRenderer(bounds:renderer.paperRect).pdfData { context in
            let count = renderer.numberOfPages
            renderer.prepare(forDrawingPages:NSRange(location:0,length:count))
            for i in 0..<count { context.beginPage(); renderer.drawPage(at:i,in:renderer.paperRect) }
        }
        let pdf = try XCTUnwrap(PDFDocument(data:data))
        XCTAssertGreaterThan(pdf.pageCount,1)
        var numberedItems: [String] = []
        for index in 0..<pdf.pageCount {
            let page = try XCTUnwrap(pdf.page(at: index))
            let lines = page.selection(for: page.bounds(for: .mediaBox))?.selectionsByLine() ?? []
            let folio = ledgerFormat("Page %lld of %lld", Int64(index + 1), Int64(pdf.pageCount))
            XCTAssertTrue(page.string?.contains(folio) == true)
            let footers = lines.filter { $0.string?.contains("Room in the Cart") == true }
            XCTAssertEqual(footers.count, 1, "Page \(index + 1)")
            let footer = try XCTUnwrap(footers.first).bounds(for: page)
            XCTAssertLessThan(footer.maxY, 70)
            let body = lines.filter {
                $0.string?.contains("Room in the Cart") == false && $0.string?.contains(folio) == false
            }
            numberedItems += body.compactMap(\.string).filter { $0.hasPrefix("Package number ") }
            if let last = body.last?.string {
                XCTAssertFalse(last.hasPrefix("Package number "), "Each item and its quantity must print on the same page")
            }
            XCTAssertFalse(body.isEmpty, "A footer must not create a blank page")
            XCTAssertTrue(body.allSatisfy { $0.bounds(for: page).minY > footer.maxY })
        }
        let text = try XCTUnwrap(pdf.string)
        for wanted in ["Corner Market","Apples","Soap","Package number 35",literal] { XCTAssertTrue(text.contains(wanted),wanted) }
        let ounce = UnitOfMeasure.ounce.displayName
        XCTAssertTrue(text.contains("beans, no salt added"))
        XCTAssertTrue(text.contains("45 " + ounce))
        XCTAssertTrue(text.contains(ledgerFormat("Original package label (%lld × %@)", Int64(2), "15 " + ounce)))
        XCTAssertTrue(text.contains(captureText("Packs") + ": 3"))
        XCTAssertTrue(text.contains(captureText("Usable amount per pack") + ": 12 " + ounce))
        XCTAssertFalse(text.contains(captureText("Packs") + ": 8"))
        XCTAssertEqual(text.components(separatedBy: ledgerFormat("Exclusions: %@", "added salt")).count - 1, 1)
        XCTAssertTrue(text.contains(ledgerFormat("Exclusions: %@", "<sesame> & nuts")))
        XCTAssertFalse(text.contains("retired restriction"))
        XCTAssertEqual(numberedItems, (1...35).map { "Package number \($0)" })
        for hidden in ["Private note","Private helper","Milk","Private transcription","Private breakfast","Maybe eight bags"] { XCTAssertFalse(text.contains(hidden),hidden) }
    }
}

private final class LetterPageRenderer: PickupPrintPageRenderer {
    override var paperRect: CGRect { CGRect(x:0,y:0,width:612,height:792) }
    override var printableRect: CGRect { paperRect.insetBy(dx:36,dy:36) }
}
