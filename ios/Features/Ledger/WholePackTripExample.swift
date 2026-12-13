import SwiftUI
import CoreDomain

struct WholePackTripExample: View {
    let currency: Currency
    private static let otherID = UUID(), oilID = UUID()
    private enum Stock: Hashable { case buy, available, unknown }
    @State private var stock = Stock.buy

    private func stockTitle(_ option: Stock) -> String {
        switch option {
        case .buy: dinnerText("None available")
        case .available: dinnerText("At least 15 mL confirmed and free")
        case .unknown: dinnerText("Quantity unknown")
        }
    }

    var body: some View {
        let oil = Money(minorUnits: currency == .usd ? 800 : 14000, currency: currency)
        let others = Money(minorUnits: currency == .usd ? 3100 : 62000, currency: currency)
        let includedOil: Money? = switch stock {
        case .buy: oil
        case .available: Money(minorUnits: 0, currency: currency)
        case .unknown: nil
        }
        let amounts = try? GroceryCostReview(lines: [(Self.otherID, others), (Self.oilID, includedOil)],
                                             currency: currency, inventoryComplete: true)
        WorkingForm {
            Section {
                ShopHeading(dinnerText("Fictional sample prices"),
                            detail: dinnerText("This recipe needs 15 mL of oil. Buying the bottle leaves 485 mL after cooking."),
                            pose: .math)
                    .listRowInsets(EdgeInsets())
                LabeledContent(dinnerText("One 500 mL bottle of oil"), value: dinnerMoney(oil))
                    .monospacedDigit()
                let title = dinnerText("Usable oil at home")
                journalStackedMenu(title, value: stockTitle(stock), id: "wholePack.example.stock") {
                    Picker(title, selection: $stock) {
                        Text(stockTitle(.buy)).tag(Stock.buy)
                        Text(stockTitle(.available)).tag(Stock.available)
                        Text(stockTitle(.unknown)).tag(Stock.unknown)
                    }
                    .pickerStyle(.inline)
                }
            }
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    LabeledContent(dinnerText("Other priced groceries"), value: dinnerMoney(others))
                    LabeledContent(shopText("Oil for this trip"), value: dinnerMoney(includedOil))
                        .foregroundStyle(stock == .unknown ? Theme.warning : Theme.ink)
                    Divider()
                    LabeledContent(dinnerText("Known grocery subtotal"), value: dinnerMoney(amounts?.known))
                        .font(.headline)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("wholePack.example.subtotal")
                    Text(dinnerText("Taxes and fees are separate.")).font(.footnote).foregroundStyle(Theme.secondary)
                }
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .shopPaper().listRowInsets(EdgeInsets())
                if stock == .unknown {
                    Text(dinnerText("Oil is unpriced in this subtotal until you confirm stock or choose to buy the bottle."))
                        .foregroundStyle(Theme.warning)
                } else if stock == .available {
                    Text(dinnerText("Confirmed stock covers this recipe. No bottle is added."))
                        .foregroundStyle(Theme.action)
                }
            }
        }
        .navigationTitle(dinnerText("First shop with a whole bottle"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
