import CoreDomain
import SwiftUI

struct RecipeStepEdits: Equatable, Sendable {
    var reviewed: [RecipeStep] = []
    var ingredientLines: [String] = []

    func current(instructions: [String], ingredients: [String]) -> [RecipeStep] {
        let rebound = RecipeStep.rebinding(reviewed, from: ingredientLines, to: ingredients)
        if instructions == rebound.map(\.instruction) { return rebound }
        // Unchanged, unique instructions can move. Repeated or edited lines need review.
        let previous = Dictionary(grouping: rebound, by: \.instruction)
        let counts = Dictionary(grouping: instructions, by: { $0 })
        return instructions.map { text in
            if let matches = previous[text], matches.count == 1, counts[text]?.count == 1 { return matches[0] }
            return RecipeStep(text)
        }
    }
    mutating func apply(_ step: RecipeStep, at index: Int, instructions: [String], ingredients: [String]) {
        var updated = current(instructions: instructions, ingredients: ingredients)
        guard updated.indices.contains(index), updated[index].instruction == step.instruction else { return }
        updated[index] = step
        reviewed = updated
        ingredientLines = ingredients
    }
}

struct RecipeStepReviewView: View {
    let steps: [RecipeStep]
    let ingredients: [String]
    var save: ((Int, RecipeStep) -> Void)? = nil

    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        List(steps.indices, id: \.self) { index in
            NavigationLink {
                RecipeStepDetail(step: steps[index], ingredients: ingredients, save: save.map { action in
                    { value in action(index, value) }
                })
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(format: recordsText("Step %lld"), Int64(index + 1))).marketJournalTitle(.title3)
                    Text(verbatim: steps[index].instruction)
                        .fixedSize(horizontal: false, vertical: true)
                    if let minutes = steps[index].suggestedTimerMinutes {
                        Label(String(format: recordsText("Suggested timer: %lld min"), Int64(minutes)), systemImage: "timer")
                            .font(.subheadline.weight(.medium)).foregroundStyle(Theme.action)
                    }
                }
            }.accessibilityIdentifier("records.cookingStep." + String(index))
                .listRowBackground(Theme.surface)
                .listRowSeparatorTint(contrast == .increased ? Theme.controlEdge : Theme.divider)
        }
        .workingSurface()
        .navigationTitle(recordsText("Cooking steps"))
    }
}

private struct RecipeStepDetail: View {
    @Environment(\.dismiss) private var dismiss
    let step: RecipeStep
    let ingredients: [String]
    let save: ((RecipeStep) -> Void)?
    @State private var selected: Set<Int>
    @State private var minutes: String
    @FocusState private var editingMinutes: Bool

    init(step: RecipeStep, ingredients: [String], save: ((RecipeStep) -> Void)?) {
        self.step = step
        self.ingredients = ingredients
        self.save = save
        _selected = State(initialValue: Set(step.ingredientIndices))
        _minutes = State(initialValue: step.suggestedTimerMinutes.map(String.init) ?? "")
    }

    var body: some View {
        WorkingForm {
            Text(verbatim: step.instruction).marketJournalTitle(.title3).textSelection(.enabled)
            if let save {
                Section(header: HistoryHeading(recordsText("Choose ingredients for this step"), symbol: "carrot")) {
                    ForEach(ingredients.indices, id: \.self) { index in
                        Toggle(isOn: Binding(get: { selected.contains(index) }, set: { enabled in
                            if enabled { selected.insert(index) } else { selected.remove(index) }
                        })) { Text(verbatim: ingredients[index]) }
                            .accessibilityIdentifier("records.stepIngredient." + String(index))
                    }
                }
                let timerTitle = recordsText("Suggested timer in minutes (optional)")
                WorkingField(timerTitle, onTitleTap: { editingMinutes = true }) {
                    TextField(timerTitle, text: $minutes, prompt: Text(verbatim: ""))
                        .textFieldStyle(WorkingInputStyle())
                        .keyboardType(.numberPad).focused($editingMinutes)
                }
                if !minutes.isEmpty && !validMinutes {
                    Text(recordsText("Enter a whole number from 1 to 1440 minutes.")).foregroundStyle(Theme.warning)
                }
                Button(recordsText("Save step details")) {
                    var value = step
                    value.ingredientIndices = selected.sorted()
                    value.suggestedTimerMinutes = Int(minutes)
                    save(value)
                    dismiss()
                }.buttonStyle(PrimaryAction()).disabled(!validMinutes).accessibilityIdentifier("records.saveStepDetails")
            } else {
                let heading = step.ingredientIndices.isEmpty ? recordsText("All recipe ingredients") : recordsText("Ingredients for this step")
                Section(header: HistoryHeading(heading, symbol: "carrot")) {
                    if step.ingredientIndices.isEmpty {
                        Text(recordsText("This step has no reviewed ingredient links. Use the original wording below.")).font(.footnote)
                    }
                    ForEach(step.ingredientIndices.isEmpty ? Array(ingredients.indices) : step.ingredientIndices, id: \.self) { index in
                        if ingredients.indices.contains(index) { Text(verbatim: ingredients[index]) }
                    }
                }
                if let minutes = step.suggestedTimerMinutes {
                    Label(String(format: recordsText("Suggested timer: %lld min"), Int64(minutes)), systemImage: "timer")
                        .font(.headline).foregroundStyle(Theme.action)
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneAction(visible: editingMinutes, title: ledgerText("Done"), identifier: "records.stepTimerDone") { editingMinutes = false }
        .navigationTitle(recordsText("Cooking step"))
    }

    private var validMinutes: Bool {
        minutes.isEmpty || Int(minutes).map { (1...1440).contains($0) } == true
    }
}
