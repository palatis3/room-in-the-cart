import CoreDomain
import SwiftUI

func bakeryText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "BakeryBatch")
}

func bakeryFormat(_ key: String, _ values: CVarArg...) -> String {
    String(format: bakeryText(key), locale: .current, arguments: values)
}

struct BakeryBatchLink: View {
    @ObservedObject var ledger: LedgerModel
    @ObservedObject var household: HouseholdModel
    @EnvironmentObject private var access: WorkspaceAccess
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene
    @State private var session: Scope?

    private struct Scope: Equatable, Identifiable {
        let id: UUID
        let owner: CapturePrivateIdentity
        let accessGeneration, householdGeneration: UUID
        let revision: Int64
    }

    private var current: Scope? {
        guard scene == .active, UIApplication.shared.isProtectedDataAvailable, child?.presented != true,
              household.projection?.grantId == nil, ledger.ready, !ledger.saving, !ledger.hasPendingSave,
              !ledger.hasPendingLedgerDeletion, let id = ledger.sourceWorkspaceID,
              let owner = CapturePrivateIdentity.current(access: access, household: household) else { return nil }
        return Scope(id: id, owner: owner, accessGeneration: access.generation,
                     householdGeneration: household.generation, revision: ledger.revision)
    }

    var body: some View {
        Button { session = current } label: {
            WorkingRouteLabel(bakeryText("Price a batch"), detail: bakeryText("Check the cost per piece and prepare a quote."),
                              systemImage: "birthday.cake")
        }
        .disabled(current == nil)
        .accessibilityIdentifier("bakery.open")
        .sheet(item: $session) { opened in
            if current == opened {
                NavigationStack {
                    JournalList {
                        DinnerBanner(bakeryText("One batch at a time"),
                                     detail: bakeryText("Start with your recipe or enter what you used. Closing this tool or leaving the app clears the worksheet."),
                                     pose: .math)
                        Section {
                            NavigationLink {
                                worksheet(nil, opened)
                            } label: {
                                WorkingRouteLabel(bakeryText("Enter ingredients by hand"), systemImage: "square.and.pencil")
                            }.accessibilityIdentifier("bakery.manual")
                        }
                        if !ledger.workspace.mealTemplates.isEmpty {
                            Section(bakeryText("Use a saved recipe")) {
                                ForEach(ledger.workspace.mealTemplates) { recipe in
                                    NavigationLink {
                                        worksheet(recipe, opened)
                                    } label: {
                                        WorkingRouteLabel(recipe.title, detail: bakeryFormat("Ingredients · %lld", Int64(recipe.ingredients.count)),
                                                          systemImage: "book")
                                    }
                                }
                            }
                        }
                    }
                    .navigationTitle(bakeryText("Price a batch")).navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button(ledgerText("Done")) { session = nil } }
                }.privacySensitive()
            }
        }
        .onChange(of: current) { _, next in if session != next { session = nil } }
    }

    private func worksheet(_ recipe: MealTemplate?, _ opened: Scope) -> some View {
        BakeryWorksheet(recipe: recipe, currency: ledger.shop?.basis.currency ?? .groceryDefault(),
                         authorized: { session == opened && current == opened })
    }
}

private struct BakeryWorksheet: View {
    let title: String
    let authorized: @MainActor () -> Bool
    @State private var draft: BakeryBatch
    @State private var changingCurrency: Currency?
    @State private var preview: BakeryBatch.Quote?
    @State private var sharing = false
    @FocusState private var editing: Bool

    init(recipe: MealTemplate?, currency: Currency, authorized: @escaping @MainActor () -> Bool) {
        self.authorized = authorized
        title = recipe?.title ?? bakeryText("New batch")
        _draft = State(initialValue: BakeryBatch(recipe: recipe, currency: currency))
    }

    var body: some View {
        WorkingForm {
            if authorized() {
                if let preview, draft.approvedQuote(preview) != nil {
                    buyerPreview(preview)
                } else {
                    yieldSection
                    ingredientSection
                    packagingSection
                    if let result = try? draft.costs() {
                        prices(result)
                    } else {
                        Text(problem).font(.subheadline).foregroundStyle(Theme.warning)
                            .accessibilityIdentifier("bakery.missing")
                    }
                }
            }
        }
        .privacySensitive()
        .navigationTitle(bakeryText("Batch worksheet")).navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneAction(visible: editing, title: ledgerText("Done"), identifier: "bakery.keyboardDone") { editing = false }
        .confirmationDialog(bakeryText("Clear prices to switch currencies?"), isPresented: Binding(
            get: { changingCurrency != nil }, set: { if !$0 { changingCurrency = nil } }
        ), titleVisibility: .visible) {
            if let currency = changingCurrency {
                Button(bakeryFormat("Clear prices and use %@", currency.rawValue), role: .destructive) {
                    draft.changeCurrency(currency)
                }
            }
            Button(ledgerText("Cancel"), role: .cancel) {}
        }
        .sheet(isPresented: $sharing) {
            if authorized(), let preview, let quote = draft.approvedQuote(preview) {
                PickupActivitySheet(text: quote.text) { _, _ in sharing = false }
            }
        }
    }

    private var yieldSection: some View {
        Section {
            DinnerBanner(title, detail: bakeryText("Count only the pieces you can sell. Leave out samples and damaged pieces."), pose: .cook)
            Picker(bakeryText("Currency"), selection: Binding(get: { draft.currency }, set: { currency in
                guard currency != draft.currency else { return }
                if draft.hasPrices { changingCurrency = currency } else { draft.changeCurrency(currency) }
            })) {
                ForEach(Currency.allCases, id: \.self) { Text(verbatim: $0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            field(bakeryText("Sellable pieces"), text: $draft.pieces, keyboard: .numberPad)
                .accessibilityIdentifier("bakery.pieces")
            Toggle(bakeryText("I counted the sellable pieces"), isOn: $draft.confirmed)
                .disabled(draft.pieceCount == nil).accessibilityIdentifier("bakery.confirm")
        }
    }

    private var ingredientSection: some View {
        Section {
            ForEach($draft.ingredients) { $item in
                let position = (draft.ingredients.firstIndex { $0.id == item.id } ?? 0) + 1
                let context = bakeryFormat("Ingredient %lld", Int64(position))
                VStack(alignment: .leading, spacing: 10) {
                    if item.fromRecipe {
                        Text(verbatim: item.name).font(.headline)
                        if let quantity = item.packQuantity {
                            Text(verbatim: ledgerQuantity(quantity)).font(.subheadline).foregroundStyle(Theme.secondary)
                            Toggle(bakeryText("Calculate from pack price"), isOn: $item.byPack)
                                .accessibilityLabel(context + " · " + bakeryText("Calculate from pack price"))
                            if item.byPack {
                                field(bakeryFormat("Usable amount per pack in %@", quantity.unit.displayName),
                                      text: $item.packSize, context: context)
                                if !item.packSize.isEmpty && item.usablePackSize == nil {
                                    Text(bakeryText("Enter a positive pack size. For one thousand, type 1000 without a comma or period."))
                                        .font(.subheadline).foregroundStyle(Theme.warning)
                                }
                            }
                        } else {
                            if let label = item.namedCountLabel {
                                Text(verbatim: label).font(.subheadline).foregroundStyle(Theme.secondary)
                            }
                            Text(bakeryText("This measure needs a direct cost. Enter what you paid for the amount used."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                    } else {
                        field(bakeryText("Ingredient name"), text: $item.name, keyboard: .default, context: context)
                    }
                    field(item.byPack ? bakeryText("Pack price") : bakeryText("Cost of amount used"),
                          text: $item.price, context: context)
                        .accessibilityIdentifier("bakery.ingredientPrice")
                    if item.byPack, let used = draft.usedCost(item) {
                        DinnerAmountRow(bakeryText("Cost of amount used"), value: moneyText(used))
                            .font(.subheadline)
                    }
                    if !item.fromRecipe && draft.ingredients.count > 1 {
                        Button(bakeryText("Remove ingredient"), role: .destructive) {
                            draft.ingredients.removeAll { $0.id == item.id }
                        }.buttonStyle(.borderless)
                            .accessibilityLabel(context + " · " + bakeryText("Remove ingredient"))
                    }
                }.padding(.vertical, 6)
            }
            Button { draft.ingredients.append(.init()) } label: {
                Label(bakeryText("Add ingredient"), systemImage: "plus.circle")
            }
        } header: {
            DinnerSectionTitle(bakeryFormat("Ingredients · %@", draft.currency.rawValue), symbol: "scalemass")
        } footer: {
            Text(bakeryText("Include ingredients you had at home. Use the cost of what went into this batch. Pack pricing uses the saved recipe quantity."))
        }
    }

    private var packagingSection: some View {
        Section {
            Toggle(bakeryText("One package per sellable piece"), isOn: $draft.individualPacks)
            field(draft.individualPacks ? bakeryText("Packaging per piece") : bakeryText("Packaging for the batch"), text: $draft.packaging)
                .accessibilityIdentifier("bakery.packaging")
        } header: {
            DinnerSectionTitle(bakeryFormat("Packaging · %@", draft.currency.rawValue), symbol: "shippingbox")
        } footer: {
            Text(bakeryText("Enter 0 if there is no packaging cost. Enter money without thousands separators, with up to two decimal places."))
        }
    }

    @ViewBuilder private func prices(_ result: BakeryBatch.Costs) -> some View {
        Section {
            DinnerAmountRow(bakeryText("Ingredients"), value: moneyText(result.ingredients))
            DinnerAmountRow(bakeryText("Packaging"), value: moneyText(result.packaging))
            DinnerAmountRow(bakeryText("Batch cost"), value: moneyText(result.batch))
            DinnerAmountRow(bakeryText("Sellable pieces"), value: result.pieces.formatted())
            DinnerAmountRow(bakeryText("Average cost per piece"), value: moneyText(result.average), symbol: "divide.circle")
                .listRowBackground(DinnerTint.sage).accessibilityIdentifier("bakery.average")
        } header: {
            DinnerSectionTitle(bakeryText("Your costs"), symbol: "sum")
        } footer: {
            Text(bakeryText("Only ingredients and packaging are included. We keep fractions of a cent until display. Rounded averages may not add up to the batch cost."))
        }
        Section {
            field(bakeryFormat("Asking price per piece · %@", draft.currency.rawValue), text: $draft.askingPrice)
                .accessibilityIdentifier("bakery.price")
            if let sale = draft.sale() {
                DinnerAmountRow(bakeryText("Asking price for the batch"), value: moneyText(sale.total))
                if let revenue = try? Rational(sale.total.minorUnits), revenue < result.exactMinor {
                    Text(bakeryText("This price falls short of your ingredient and packaging costs."))
                        .foregroundStyle(Theme.warning)
                }
                field(bakeryText("Product name for the buyer"), text: $draft.product, keyboard: .default)
                if !draft.product.isEmpty && draft.quote() == nil {
                    Text(bakeryText("Use a single line of up to 80 characters.")).foregroundStyle(Theme.warning)
                }
                Button(bakeryText("Preview quote")) {
                    guard authorized() else { return }
                    editing = false
                    preview = draft.quote()
                }.buttonStyle(PrimaryAction(journal: true)).disabled(draft.quote() == nil)
                    .accessibilityIdentifier("bakery.preview")
            } else if !draft.askingPrice.isEmpty {
                Text(bakeryText("Check the price and total. Use a positive price in whole cents.")).foregroundStyle(Theme.warning)
            }
        } header: {
            DinnerSectionTitle(bakeryText("Your asking price"), symbol: "tag")
        } footer: {
            Text(bakeryText("You set the price. No payment is collected."))
        }
    }

    private var problem: String {
        guard draft.pieceCount != nil, draft.confirmed else { return bakeryText("Confirm a whole number of sellable pieces above zero.") }
        if draft.ingredients.contains(where: { (try? $0.cost()) == nil }) {
            return bakeryText("Check each ingredient name, cost and any pack size. A blank price stays unknown.")
        }
        do { _ = try draft.costs() }
        catch BakeryBatch.Failure.packaging { return bakeryText("Check the packaging cost.") }
        catch { return bakeryText("These amounts are too large to calculate. Check prices and quantities.") }
        return ""
    }

    private func field(_ caption: String, text: Binding<String>, keyboard: UIKeyboardType = .decimalPad,
                       context: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: caption).font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
            workingTextField(caption, text: text).keyboardType(keyboard).focused($editing)
                .monospacedDigit().frame(minHeight: 44)
                .accessibilityLabel([context, caption].compactMap { $0 }.joined(separator: " · "))
        }.padding(.vertical, 3)
    }

    private func buyerPreview(_ quote: BakeryBatch.Quote) -> some View {
        Section {
            DinnerBanner(bakeryText("What the buyer will see"),
                         detail: bakeryText("Your ingredient costs, saved recipe and notes stay private."), pose: .checked)
            Text(verbatim: quote.text).lineSpacing(6).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("bakery.quote")
            Button(bakeryText("Approve and share quote")) {
                guard authorized(), draft.approvedQuote(quote) != nil else { return }
                sharing = true
            }.buttonStyle(PrimaryAction(journal: true)).accessibilityIdentifier("bakery.share")
            Button(bakeryText("Edit batch")) { preview = nil }
        }
    }
}

extension BakeryBatch.Quote {
    var text: String {
        func amount(_ money: Money) -> String {
            (Decimal(money.minorUnits) / 100).formatted(.currency(code: money.currency.rawValue).presentation(.isoCode))
        }
        return [product, bakeryFormat("Pieces · %lld", pieces), bakeryFormat("Price per piece · %@", amount(price)),
                bakeryFormat("Total · %@", amount(total))].joined(separator: "\n")
    }
}
