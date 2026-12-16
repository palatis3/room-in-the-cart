import SwiftUI
import CoreDomain

struct RecipePackEntry: Identifiable {
    let id: UUID
    let pricingKey: UUID
    let ingredient: String
    let amount: Quantity
    let currency: Currency
    let pack: TonightPurchaseEstimate.ReviewedPack?
}

struct RecipePackEditor: View {
    let entry: RecipePackEntry
    let apply: (TonightPurchaseEstimate.ReviewedPack?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var quantity = ""
    @State private var price = ""
    @State private var unit: UnitOfMeasure = .count

    private var offer: TonightPurchaseEstimate.ReviewedPack? {
        guard let amount = try? DinnerEntry.quantity(quantity, unit: unit), amount.amount > .zero,
              let cost = try? DinnerEntry.money(price, currency: entry.currency) else { return nil }
        let size = unit == .count ? entry.amount.projectedBalance(amount.amount, named: entry.ingredient) : amount
        let name = entry.ingredient + " · " + dinnerQuantity(size, named: entry.ingredient)
        let pack = PackOffer(id: entry.pricingKey.uuidString, label: name, usableQuantity: size, price: cost)
        return try? .init(offer: pack, source: recipeShopText("Entered for this recipe"), date: Date())
    }

    var body: some View {
        NavigationStack {
            WorkingForm {
                DinnerBanner(entry.ingredient, detail: recipeShopText("Still needed · %@", dinnerQuantity(entry.amount, named: entry.ingredient)),
                             pose: .math).listRowInsets(EdgeInsets())
                Section {
                    WorkingField(recipeShopText("Usable amount per pack")) {
                        TextField("", text: $quantity).keyboardType(.numbersAndPunctuation)
                            .accessibilityIdentifier("recipeShopping.packSize")
                    }
                    Picker(ledgerText("Unit"), selection: $unit) {
                        ForEach(UnitOfMeasure.allCases.filter { $0.dimension == entry.amount.unit.dimension }, id: \.self) {
                            Text(dinnerUnit($0)).tag($0)
                        }
                    }
                    WorkingField(recipeShopText("Price per pack · %@", entry.currency.rawValue)) {
                        TextField("", text: $price).keyboardType(.decimalPad)
                            .accessibilityIdentifier("recipeShopping.packPrice")
                    }
                    Text(recipeShopText("This estimate stays in the review. Leave the price unknown if you’re unsure."))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                }
                if entry.pack != nil {
                    Button(recipeShopText("Remove this price"), role: .destructive) { apply(nil); dismiss() }
                }
            }
            .textFieldStyle(WorkingInputStyle())
            .navigationTitle(recipeShopText("Pack price"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tonightText("Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(recipeShopText("Apply")) {
                        if let offer { apply(offer); dismiss() }
                    }.disabled(offer == nil).accessibilityIdentifier("recipeShopping.usePrice")
                }
            }
            .onAppear {
                unit = entry.pack?.offer.usableQuantity?.unit ?? entry.amount.unit
                quantity = entry.pack?.offer.usableQuantity?.amount.description ?? ""
                if let cents = entry.pack?.offer.price?.minorUnits {
                    price = String(format: "%lld.%02lld", cents / 100, cents % 100)
                }
            }
        }
        .privacySensitive()
    }
}
