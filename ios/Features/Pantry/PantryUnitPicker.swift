import CoreDomain
import SwiftUI

/// A unit describes the number the shopper entered. Choosing one never changes that number.
struct PantryUnitPicker: View {
    let selection: UnitOfMeasure
    let id: String
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(pantryText("Unit")).font(.subheadline).foregroundStyle(Theme.secondary)
                    Text(pantryEntryUnit(selection)).font(.headline).foregroundStyle(Theme.action)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Theme.secondary)
                    .accessibilityHidden(true)
            }.contentShape(Rectangle())
        }
        .accessibilityLabel(pantryText("Unit"))
        .accessibilityValue(pantryEntryUnit(selection))
        .accessibilityIdentifier(id)
    }
}

func pantryEntryUnit(_ unit: UnitOfMeasure) -> String {
    switch unit {
    case .count: pantryText("Count · Individual items")
    case .pound: pantryText("Pounds (lb)")
    case .ounce: pantryText("Ounces by weight (oz)")
    case .gram: pantryText("Grams (g)")
    case .kilogram: pantryText("Kilograms (kg)")
    case .cup: pantryText("Cups (US)")
    case .fluidOunce: pantryText("US fluid ounces (fl oz)")
    case .milliliter: pantryText("Milliliters (mL)")
    case .liter: pantryText("Liters (L)")
    }
}

func pantryUnitExample(_ unit: UnitOfMeasure) -> String {
    switch unit {
    case .count: pantryText("3 apples or 2 eggs")
    case .pound: pantryText("1 lb of ground beef")
    case .ounce: pantryText("8 oz of cheese")
    case .gram: pantryText("250 g of flour")
    case .kilogram: pantryText("1 kg of potatoes")
    case .cup: pantryText("1 US cup of peas")
    case .fluidOunce: pantryText("8 fl oz of milk")
    case .milliliter: pantryText("250 mL of broth")
    case .liter: pantryText("1 L of water")
    }
}

struct PantryUnitChoices: View {
    @Binding var selection: UnitOfMeasure
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        JournalList {
            choices(pantryText("Count"), units: [.count])
            choices(pantryText("Weight"), units: [.pound, .ounce, .gram, .kilogram])
            choices(pantryText("Volume"), units: [.cup, .fluidOunce, .milliliter, .liter])
            Text(pantryText("Ounces measure weight. Fluid ounces measure volume."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
                .listRowBackground(Color.clear)
        }
        .navigationTitle(pantryText("Choose a unit"))
        .navigationBarTitleDisplayMode(.large)
    }

    private func choices(_ title: String, units: [UnitOfMeasure]) -> some View {
        Section {
            ForEach(units, id: \.self) { unit in
                let selected = selection == unit
                let name = unit == .count ? pantryText("Individual items") : pantryEntryUnit(unit)
                Button {
                    selection = unit
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(name).font(.headline)
                            Text(pantryUnitExample(unit)).font(.subheadline)
                                .foregroundStyle(selected ? Theme.onSelection : Theme.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: selected ? "checkmark" : "chevron.forward")
                            .foregroundStyle(selected ? Theme.onSelection : Theme.action)
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(selected ? Theme.onSelection : Theme.ink)
                    .multilineTextAlignment(.leading)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(selected ? Theme.selection : Theme.surface)
                .accessibilityLabel(name)
                .accessibilityValue(pantryUnitExample(unit))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("pantry.unit." + unit.rawValue)
            }
        } header: {
            Text(title).font(.title3.bold()).foregroundStyle(Theme.ink).textCase(nil)
        }
    }
}
