import CoreDomain
import SwiftUI

func ideaText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "PrivateMealIdea")
}

@MainActor struct SavedMealIdeasLink: View {
    @ObservedObject var model: TonightMealModel
    let access: PantryDigestAccess
    let current: () -> Bool
    @ObservedObject private var store = PantryDigestStore.shared.mealIdeas
    @Environment(\.locale) private var locale
    @State private var presented: PrivateMealIdea?
    @State private var expanded = false

    var body: some View {
        if current() {
            let drafts = try? store.read(access)
            if drafts == nil || drafts?.isEmpty == false {
                Section {
                    if let drafts {
                        DisclosureGroup(isExpanded: $expanded) {
                            ForEach(drafts.reversed()) { item in
                                Button {
                                    guard current(), access.authorized() else { return }
                                    presented = item
                                } label: {
                                    WorkingRouteLabel(item.style.title, detail: item.foods.map(\.name).joined(separator: " · "))
                                }.accessibilityIdentifier("wholePantry.savedIdea")
                            }
                        } label: {
                            Label(ideaText("Saved combinations"), systemImage: "square.and.pencil")
                        }.accessibilityIdentifier("wholePantry.saved")
                    } else {
                        Text(ideaText("Couldn’t read your saved combinations. Try again."))
                    }
                }
                .privacySensitive()
                .sheet(item: $presented) { item in
                    let language = locale.language.languageCode?.identifier == "es" ? "es" : "en"
                    PrivateMealIdeaReview(idea: item, snapshot: WholePantryMeals.snapshot(model, locale: language, recipes: []),
                                          access: access, authorized: current, reopening: true)
                }
                .onChange(of: model.input) { _, _ in presented = nil }
                .onChange(of: access.scope) { _, _ in presented = nil; expanded = false }
            }
        }
    }
}

@MainActor struct PrivateMealIdeaReview: View {
    let idea: PrivateMealIdea
    let snapshot: WholePantryMeals?
    let access: PantryDigestAccess
    let authorized: () -> Bool
    var reopening = false
    var reviewWindow: ClosedRange<Date>? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @ObservedObject private var store = PantryDigestStore.shared.mealIdeas
    @State private var generation: UUID?
    @State private var saved: PrivateMealIdea?
    @State private var edit: PrivateMealIdea?
    @State private var failed = false
    @State private var removing = false

    private var active: Bool {
        scene == .active && authorized() && access.authorized() &&
            (generation == nil || generation == store.generation)
    }

    private var editable: Bool { idea.current(in: snapshot?.identities ?? [:]) }
    private var unchanged: Bool { saved != nil && saved == edit }

    var body: some View {
        NavigationStack {
            WorkingForm {
                if !active {
                    Text(pantryText("Your pantry changed. Return to the latest dinner ideas."))
                } else {
                    if let edit {
                        Section {
                            Text(edit.style.title).font(Theme.editorialFont(.title2))
                            Text(ideaText("This combination has no cooking steps. Check ingredients, allergies and preparation."))
                            if editable {
                                Text(ideaText("Enter what you’d like to use or leave amounts blank. Saving won’t change your pantry, dinner plan or list."))
                                    .foregroundStyle(Theme.secondary)
                            } else {
                                Text(ideaText("Your foods or settings changed. Check this idea again before using it."))
                            }
                            if unchanged {
                                Label(ideaText("Saved privately in Saved combinations."), systemImage: "checkmark.circle.fill")
                            } else if editable {
                                if let reviewWindow {
                                    LabeledContent {
                                        Text(timerInterval: reviewWindow, countsDown: true).monospacedDigit()
                                    } label: {
                                        Text(ideaText("Time to save"))
                                    }
                                }
                                Text(ideaText("Save before leaving. Unsaved edits close for privacy."))
                                    .foregroundStyle(Theme.secondary)
                            }
                        }
                        if editable {
                            ForEach(edit.foods.indices, id: \.self) { index in
                                foodRow(edit.foods[index], index: index)
                            }
                        } else {
                            ForEach(edit.foods) { food in Text(verbatim: food.name) }
                        }
                        if saved != nil {
                            Button(ideaText("Remove saved idea"), role: .destructive) { removing = true }
                                .confirmationDialog(ideaText("Remove this idea?"), isPresented: $removing, titleVisibility: .visible) {
                                    Button(ideaText("Remove saved idea"), role: .destructive) { commit(nil) }
                                    Button(pantryText("Cancel"), role: .cancel) {}
                                }
                        }
                    }
                    if failed { Text(ideaText("Couldn’t save this change. Reopen your combinations and try again.")) }
                }
            }
            .navigationTitle(ideaText("Review idea"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(unchanged ? pantryText("Done") : pantryText("Cancel")) { dismiss() }
                }
                if active, editable, let edit, !unchanged {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(saved == nil ? ideaText("Save idea") : ideaText("Save changes")) { commit(edit) }
                            .disabled(!edit.valid).accessibilityIdentifier("wholePantry.save")
                    }
                }
            }
            .privacySensitive()
        }
        .onAppear {
            guard active, generation == nil else { return }
            do {
                let existing = try store.read(access).first { $0.sameCombination(as: idea) }
                guard !reopening || existing == idea else { dismiss(); return }
                saved = existing
                edit = existing ?? idea
                generation = store.generation
            } catch { failed = true }
        }
        .onChange(of: scene) { _, next in if next != .active { dismiss() } }
    }

    private func foodRow(_ food: PrivateMealIdea.Food, index: Int) -> some View {
        let balances = snapshot?.balances ?? [:]
        return Section {
            Text(verbatim: food.name).font(.headline)
            LabeledContent(ideaText("Available after holds"), value: pantryQuantity(balances[food.id]))
            TextField(ideaText("Amount to use"), text: Binding(
                get: { edit?.foods[index].amount ?? "" },
                set: { edit?.foods[index].amount = $0 }
            ))
            .keyboardType(.numbersAndPunctuation)
            .accessibilityLabel(ideaText("Amount to use") + " · " + food.name)
            .accessibilityIdentifier("wholePantry.amount.\(index)")
            Picker(pantryText("Unit"), selection: Binding(
                get: { edit?.foods[index].unit ?? .count },
                set: { edit?.foods[index].unit = $0 }
            )) {
                ForEach(UnitOfMeasure.allCases, id: \.self) { unit in
                    Text(pantryEntryUnit(unit)).tag(unit)
                }
            }
            .accessibilityLabel(pantryText("Unit") + " · " + food.name)
            if !food.valid {
                Text(pantryAmountHelp(food.amount, allowBlank: true))
            } else if let gap = food.shortfall(in: balances) {
                Text(verbatim: mealIngredientShortfall(gap, ingredient: food.name)).font(.headline)
            } else if let target = food.target, balances[food.id]?.unit != target.unit {
                Text(ideaText("Check the available amount in the same unit.")).foregroundStyle(Theme.secondary)
            }
        }
    }

    private func commit(_ next: PrivateMealIdea?) {
        guard active, next == nil || (editable && next == edit && !unchanged) else { return }
        do {
            try store.replace(saved, with: next, access: access)
            generation = store.generation
            saved = next
            failed = false
            if next == nil { dismiss() }
            else { UIAccessibility.post(notification: .announcement, argument: ideaText("Saved privately in Saved combinations.")) }
        } catch {
            failed = true
        }
    }
}
