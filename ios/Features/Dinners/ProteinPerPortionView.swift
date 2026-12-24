import SwiftUI

func proteinText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "ProteinPerPortion")
}

private func proteinFormat(_ key: String, _ args: CVarArg...) -> String {
    String(format: proteinText(key), locale: .current, arguments: args)
}

private extension ProteinPerPortion.Measure {
    var title: String {
        switch self {
        case .grams: return proteinText("Grams (g)")
        case .milliliters: return proteinText("Milliliters (mL)")
        case .pieces: return proteinText("Pieces")
        case .cups: return proteinText("Cups")
        }
    }

    var symbol: String {
        switch self {
        case .grams: return "g"
        case .milliliters: return "mL"
        case .pieces: return proteinText("pieces")
        case .cups: return proteinText("cups")
        }
    }
}

struct ProteinPerPortionView: View {
    @ObservedObject var model: DinnerFeatureModel
    @ObservedObject var ledger: LedgerModel
    let origin: PackingOrigin
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.scenePhase) private var scene
    @Environment(\.locale) private var locale
    @State private var draft = ProteinPerPortion()
    @State private var clearing = false
    @FocusState private var typing: Bool

    private var allowed: Bool {
        scene == .active && model.store === ledger && !ledger.hasPendingLedgerDeletion &&
            origin.matches(model, access, household)
    }

    var body: some View {
        Group {
            if allowed {
                WorkingForm {
                    DinnerBanner(proteinText("From label to lunchbox"),
                        detail: proteinText("Enter each ingredient in the same form and unit as its label. Then count the equal portions you made."),
                        pose: .math)
                        .listRowInsets(EdgeInsets())
                    ForEach($draft.ingredients) { $ingredient in
                        let index = draft.ingredients.firstIndex { $0.id == ingredient.id } ?? 0
                        ingredientSection($ingredient, index: index)
                    }
                    Section {
                        Button {
                            typing = false
                            draft.ingredients.append(.init())
                        } label: {
                            Label(proteinText("Add ingredient"), systemImage: "plus.circle")
                        }.accessibilityIdentifier("protein.add")
                    } footer: {
                        Text(proteinText("Include every ingredient. Enter 0 only if the label says 0 g. Leave unknown values blank."))
                    }
                    yieldSection
                    Section {
                        Button(proteinText("Clear calculator"), role: .destructive) { clearing = true }
                            .accessibilityIdentifier("protein.clear")
                    } footer: {
                        Text(proteinText("These numbers stay on this screen. Leaving it or switching apps clears them."))
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .keyboardDoneAction(visible: typing, title: dinnerText("Done"), identifier: "protein.done") { typing = false }
                .confirmationDialog(proteinText("Clear all ingredients and portions?"), isPresented: $clearing, titleVisibility: .visible) {
                    Button(proteinText("Clear calculator"), role: .destructive) { clear() }
                }
            } else {
                Text(dinnerText("Unlock the same private workspace to review this meal."))
            }
        }
        .navigationTitle(proteinText("Protein per portion"))
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .onChange(of: allowed) { _, active in if !active { clear() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in clear() }
        .onDisappear { clear() }
    }

    private func clear() {
        typing = false
        clearing = false
        draft.clear()
    }

    @ViewBuilder private func ingredientSection(_ row: Binding<ProteinPerPortion.Ingredient>, index: Int) -> some View {
        let item = row.wrappedValue
        Section {
            TextField(proteinText("Ingredient name (optional)"), text: row.name)
                .focused($typing).autocorrectionDisabled()
                .accessibilityIdentifier("protein.name.\(index)")
            DinnerOptionField(title: proteinText("Label unit")) {
                Picker(proteinText("Label unit"), selection: row.measure) {
                    Text(proteinText("Choose unit")).tag(ProteinPerPortion.Measure?.none)
                    ForEach(ProteinPerPortion.Measure.allCases, id: \.self) { unit in
                        Text(unit.title).tag(Optional(unit))
                    }
                }.accessibilityIdentifier("protein.unit.\(index)")
            }
            if let unit = item.measure {
                amount(proteinFormat("One label serving (%@)", unit.symbol), row.labelAmount, id: "protein.serving.\(index)")
                amount(proteinText("Protein per label serving (g)"), row.proteinGrams, id: "protein.grams.\(index)")
                amount(proteinFormat("Used in the whole batch (%@)", unit.symbol), row.amountUsed, id: "protein.used.\(index)")
                if item.hasInvalidValue {
                    warning(proteinText("Use positive amounts with up to two decimal places and no thousands separators. Protein can be zero."))
                } else if item.exceedsLabelMass {
                    warning(proteinText("Check the label. Protein can’t weigh more than the serving."))
                } else if let grams = item.gramsUsed {
                    LabeledContent(proteinText("Protein from this ingredient"), value: display(grams))
                        .foregroundStyle(Theme.action)
                }
            }
            if draft.ingredients.count > 1 {
                Button(proteinText("Remove ingredient"), role: .destructive) {
                    typing = false
                    draft.ingredients.removeAll { $0.id == item.id }
                }.accessibilityIdentifier("protein.remove.\(index)")
            }
        } header: {
            DinnerSectionTitle(proteinFormat("Ingredient %d", index + 1), symbol: "tag")
        } footer: {
            if index == 0 {
                Text(proteinText("For example, a label says 8 g of protein per 100 g. If you used 150 g, that adds 12 g of protein."))
            }
        }
    }

    private func amount(_ title: String, _ text: Binding<String>, id: String, whole: Bool = false) -> some View {
        WorkingField(title) {
            TextField(proteinText("Unknown"), text: text)
                .keyboardType(whole ? .numberPad : .decimalPad)
                .focused($typing)
                .accessibilityIdentifier(id)
        }
    }

    @ViewBuilder private var yieldSection: some View {
        Section {
            LabeledContent(proteinText("Protein in the batch"), value: draft.batchGrams.map(display) ?? proteinText("Unknown"))
            amount(proteinText("Equal portions actually made"), $draft.actualPortions, id: "protein.yield", whole: true)
            if !draft.actualPortions.isEmpty && draft.portions == nil {
                warning(proteinText("Enter a whole number of portions greater than zero."))
            }
            if let result = draft.gramsPerPortion, let count = draft.portions {
                VStack(alignment: .leading, spacing: 6) {
                    Text(proteinText("Estimated protein per portion")).font(.headline)
                    Text(verbatim: display(result)).marketJournalTitle(.largeTitle)
                    Text(proteinFormat("Based on %d equal portions.", count)).font(.subheadline)
                }
                .dinnerPaper(DinnerTint.sage).listRowInsets(EdgeInsets())
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("protein.result")
            } else {
                Button(proteinText("Confirm portions and calculate")) {
                    typing = false
                    draft.confirmYield()
                }
                .buttonStyle(PrimaryAction())
                .disabled(draft.batchGrams == nil || draft.portions == nil)
                .accessibilityIdentifier("protein.confirm")
                if draft.batchGrams == nil {
                    Text(proteinText("Complete each label and amount used to see an estimate."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
        } header: {
            DinnerSectionTitle(proteinText("After cooking"), symbol: "takeoutbag.and.cup.and.straw")
        }
    }

    private func display(_ grams: Decimal) -> String {
        let tenth = Decimal(1) / 10
        let format = Decimal.FormatStyle(locale: locale).precision(.fractionLength(0...1))
        if grams > 0 && grams < tenth {
            return proteinFormat("Less than %@ g", tenth.formatted(format))
        }
        return proteinFormat("%@ g", grams.formatted(format))
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(Theme.warning)
    }
}
