import SwiftUI
import PhotosUI
import CoreDomain
import RecordArchive

struct MealPrepPostButton: View {
    @ObservedObject var ledger: LedgerModel
    @ObservedObject var records: RecordsToolsModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene
    @State private var admitted: Origin?

    private struct Origin: Equatable, Identifiable {
        let id: UUID
        let workspace: UUID
        let adult: CapturePrivateIdentity
    }

    private var current: Origin? {
        guard scene == .active, UIApplication.shared.isProtectedDataAvailable, child?.presented != true,
              household.projection?.grantId == nil, !household.guardianChildOnly, ledger.ready,
              !ledger.hasPendingLedgerDeletion, let workspace = ledger.sourceWorkspaceID,
              let adult = CapturePrivateIdentity.current(access: access, household: household) else { return nil }
        return Origin(id: access.generation, workspace: workspace, adult: adult)
    }

    var body: some View {
        Button { admitted = current } label: {
            WorkingRouteLabel(captureText("Import several dishes from a post"), systemImage: "rectangle.stack.badge.plus")
        }
        .accessibilityIdentifier("mealPrepPost.open")
        .disabled(current == nil || records.review != nil || records.busy)
        .sheet(item: $admitted) { origin in
            MealPrepPostEditor(ledger: ledger, records: records, authorize: { current == origin && admitted == origin })
        }
    }
}

private struct MealPrepPostEditor: View {
    @ObservedObject var ledger: LedgerModel
    @ObservedObject var records: RecordsToolsModel
    let authorize: @MainActor () -> Bool
    @EnvironmentObject private var membership: MembershipCoordinator
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @State private var caption = ""
    @State private var link = ""
    @State private var photos = [PhotosPickerItem]()
    @State private var uncertain = [String]()
    @State private var dishes = [MealPrepDish]()
    @State private var expanded = Set<UUID>()
    @State private var shopping: MealPrepBatch?
    @State private var added = false
    @State private var staging = false
    @State private var failure: String?
    @State private var discarding = false
    @State private var resetting = false

    private var paid: Bool { membership.model(for: household.membershipSession)?.hasPaidAccess == true }
    private var limit: Int { MealPrepPost.limit(paid: paid) }
    private var approved: Int { dishes.filter(\.approved).count }
    private var dirty: Bool { !caption.isEmpty || !link.isEmpty || !photos.isEmpty }
    private var busy: Bool { staging || !photos.isEmpty }

    var body: some View {
        NavigationStack {
            WorkingForm {
                if scene == .active && authorize() {
                    if dishes.isEmpty { intake } else { review }
                    if let failure {
                        Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(Theme.error)
                            .accessibilityIdentifier("mealPrepPost.error")
                    }
                } else {
                    Label(captureText("Unlock your private workspace to review this source."), systemImage: "lock")
                }
            }
            .id(dishes.isEmpty)
            .privacySensitive()
            .textFieldStyle(WorkingInputStyle())
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(captureText(dishes.isEmpty ? "Meal prep from a post" : "Review each dish"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ledgerText("Done")) {
                        if dirty && authorize() { discarding = true } else { dismiss() }
                    }.disabled(staging)
                }
            }
            .interactiveDismissDisabled(dirty || staging)
            .confirmationDialog(captureText("Discard these recipe drafts?"), isPresented: $discarding, titleVisibility: .visible) {
                Button(dinnerText("Discard changes"), role: .destructive) { dismiss() }
            } message: {
                if added { Text(recipeShopText("Groceries you added will stay on your list.")) }
            }
            .confirmationDialog(captureText("Return to the post and discard edits to the dishes?"),
                                isPresented: $resetting, titleVisibility: .visible) {
                Button(dinnerText("Discard changes"), role: .destructive) {
                    dishes = []
                    expanded = []
                    failure = nil
                }
            }
        }
        .task(id: photos) { if !photos.isEmpty { await read(photos) } }
        .sheet(item: $shopping) { batch in
            NavigationStack {
                WorkingForm {
                    if scene == .active && authorize() && !batch.omitted.isEmpty {
                        Section { omissions(batch) }
                    }
                    RecipeShoppingReview(recipe: batch.shopping, ledger: ledger, wholeBatch: true,
                        authorize: { authorize() && batch.recipes.count <= limit && shopping?.id == batch.id },
                        didAdd: { _ in added = true })
                    if ledger.saving || ledger.hasPendingSave || ledger.error != nil {
                        LedgerSaveStatus(model: ledger, showsLastSave: false)
                    }
                }
                .navigationTitle(captureText("One grocery list"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(ledgerText("Done")) { shopping = nil }.disabled(ledger.saving)
                    }
                }
            }
        }
    }

    @ViewBuilder private func omissions(_ batch: MealPrepBatch) -> some View {
        Label(captureText("Left out of groceries and prices"), systemImage: "exclamationmark.circle")
            .foregroundStyle(Theme.warning)
        Text(verbatim: batch.omitted.joined(separator: "\n")).privacySensitive()
    }

    @ViewBuilder private var intake: some View {
        Section {
            DinnerBanner(captureText("One post, one grocery list"),
                         detail: captureText("Paste a caption or choose screenshots in order. Check each dish before combining groceries."))
                .listRowInsets(EdgeInsets())
            TextField(captureText("Paste the caption here"), text: $caption, axis: .vertical)
                .lineLimit(5...14).autocorrectionDisabled()
                .accessibilityIdentifier("mealPrepPost.caption")
            Text(captureText("Put each title on its own line. Add --- on a separate line between dishes if needed."))
                .font(.footnote).foregroundStyle(Theme.secondary)
            PhotosPicker(selection: $photos, maxSelectionCount: 12, selectionBehavior: .ordered, matching: .images) {
                Label(captureText("Choose screenshots"), systemImage: "photo.on.rectangle.angled")
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("mealPrepPost.photos")
            RecipeClipButton(caption: $caption, authorize: authorize)
            if !photos.isEmpty { ProgressView(captureText("Reading on this iPhone…")) }
            if !uncertain.isEmpty {
                DisclosureGroup(captureText("Check these words in the caption")) {
                    Text(verbatim: uncertain.joined(separator: "\n")).textSelection(.enabled)
                }.foregroundStyle(Theme.warning)
            }
            sourceField($link)
            Label(captureText("Text recognition stays on this iPhone. Links are kept for reference. Screenshots aren’t saved."),
                  systemImage: "lock").font(.footnote).foregroundStyle(Theme.secondary)
        }.disabled(busy)
        Section {
            Button(captureText("Separate the dishes")) { split() }
                .buttonStyle(PrimaryAction(journal: true))
                .accessibilityIdentifier("mealPrepPost.split")
                .disabled(busy || caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if caption.isEmpty {
                Button(captureText("Try a three-dish example")) {
                    caption = captureText("Recipe 1: Rice bowls\nServes 2\nIngredients\n1 cup cooked rice\n2 eggs\nSteps\nTop the rice with cooked eggs.\n\nRecipe 2: Bean tacos\nServes 2\nIngredients\n1 cup cooked beans\n4 tortillas\nSteps\nFill the warm tortillas with beans.\n\nRecipe 3: Rice and beans\nIngredients\n1 cup cooked rice\n1 cup cooked beans\nSalt to taste\nSteps\nMix the rice and beans.")
                    split()
                }.disabled(busy).accessibilityIdentifier("mealPrepPost.example")
            }
            Text(captureText("Choose up to 3 dishes per post for free or 12 with Household."))
                .font(.footnote).foregroundStyle(Theme.secondary)
        }
    }

    private func sourceField(_ text: Binding<String>) -> some View {
        TextField(captureText("Post link (optional)"), text: text)
            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
    }

    private func read(_ items: [PhotosPickerItem]) async {
        guard authorize() else { photos = []; return }
        defer { if !Task.isCancelled { photos = [] } }
        failure = nil
        do {
            var combined = caption
            var warnings = uncertain
            for item in items {
                try Task.checkCancellation()
                guard authorize(), let transfer = try await item.loadTransferable(type: SelectedPhotoTransfer.self),
                      authorize() else { throw ScanFailure.unavailable }
                let evidence = try await OnDeviceTextCapture().recognize(transfer.data)
                try Task.checkCancellation()
                guard authorize() else { throw ScanFailure.stale }
                combined += (combined.isEmpty ? "" : "\n---\n") + evidence.text
                try ScanLimits.text(combined)
                warnings += evidence.uncertainLines
            }
            caption = combined
            uncertain = warnings
        } catch {
            if !Task.isCancelled {
                failure = captureText("Couldn’t read the selection. Try fewer screenshots or paste the text. Your caption is unchanged.")
            }
        }
    }

    private func split() {
        guard authorize(), !busy else { return }
        do {
            let drafts = try MealPrepPost.split(caption, sourceURL: link)
            guard let first = drafts.first else { throw ScanFailure.invalidText }
            dishes = drafts
            expanded = [first.id]
            failure = nil
        } catch {
            failure = captureText("Check the post. Include a dish title and ingredients. Use up to 12 dishes, 200 lines and 20 KB of text.")
        }
    }

    @ViewBuilder private var review: some View {
        Section {
            DinnerBanner(String(format: captureText("Approved %lld of %lld"), Int64(approved), Int64(dishes.count)),
                         detail: captureText("Approve only the dishes you want. The list uses each recipe once, with no changes for servings."),
                         pose: .basket, acknowledgement: approved)
                .listRowInsets(EdgeInsets())
            if added {
                Label(captureText("Groceries added. You can still save the recipes."), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.action)
            } else {
                Button(captureText("Edit the post or change the breaks")) { resetting = true }
            }
        }
        ForEach($dishes) { $dish in
            Section {
                DisclosureGroup(isExpanded: expansion(dish.id)) {
                    editor($dish)
                } label: {
                    Label(dish.title.isEmpty ? captureText("Add a dish title") : dish.title,
                          systemImage: dish.approved ? "checkmark.circle.fill" : "circle")
                        .marketJournalTitle(.title3)
                        .frame(minHeight: 44)
                }
            }
            .disabled(added || staging)
        }
        if approved > 0 {
            Section {
                if approved > limit {
                    Text(captureText("Choose up to 3 dishes per post for free or 12 with Household.")).foregroundStyle(Theme.warning)
                } else {
                    actions
                }
            }.disabled(staging)
        }
    }

    private func expansion(_ id: UUID) -> Binding<Bool> {
        Binding(get: { expanded.contains(id) }, set: { open in
            if open { expanded.insert(id) } else { expanded.remove(id) }
        })
    }

    @ViewBuilder private func editor(_ dish: Binding<MealPrepDish>) -> some View {
        let value = dish.wrappedValue
        let unclear = value.unclear
        DisclosureGroup(captureText("Original text")) {
            Text(verbatim: value.source).textSelection(.enabled)
        }
        TextField(captureText("Dish title"), text: dish.title, axis: .vertical)
        TextField(captureText("Servings as written (optional)"), text: dish.yieldText)
        if value.yieldText.isEmpty {
            Label(captureText("Servings unknown"), systemImage: "questionmark.circle").foregroundStyle(Theme.warning)
        }
        Text(captureText("Ingredients, one per line")).font(.headline)
        TextField(captureText("Ingredients, one per line"), text: dish.ingredients, axis: .vertical).lineLimit(2...12)
        if !unclear.isEmpty {
            Label(captureText("Check these amounts or leave them off the list"), systemImage: "exclamationmark.circle")
            Text(verbatim: unclear.joined(separator: "\n")).foregroundStyle(Theme.warning)
        }
        Text(captureText("Steps")).font(.headline)
        TextField(captureText("Steps"), text: dish.steps, axis: .vertical).lineLimit(1...10)
        if !value.notes.isEmpty {
            Label(captureText("Move any ingredients from these notes to the ingredient list."), systemImage: "pencil")
                .font(.footnote).foregroundStyle(Theme.warning)
        }
        TextField(captureText("Notes kept off the list"), text: dish.notes, axis: .vertical)
        sourceField(dish.link)
        if (try? value.recipe()) == nil {
            Text(captureText("Check the title, ingredient lines and optional web link.")).foregroundStyle(Theme.warning)
        } else {
            Button(captureText(value.approved ? "Remove approval" : "Approve this dish")) {
                let approve = !value.approved
                dish.approved.wrappedValue = approve
                failure = nil
                if approve {
                    expanded.remove(value.id)
                    if let next = dishes.first(where: { !$0.approved }) { expanded.insert(next.id) }
                }
            }
            .frame(minHeight: 44)
            .buttonStyle(.borderless)
            .accessibilityIdentifier("mealPrepPost.approve")
        }
    }

    @ViewBuilder private var actions: some View {
        if let batch = try? MealPrepBatch(dishes, paid: paid, title: captureText("Meal prep groceries")) {
            if !added {
                if !batch.merged.isEmpty {
                    Label(captureText("Ingredients counted together"), systemImage: "square.stack.3d.up")
                        .font(.headline)
                    Text(verbatim: batch.merged.joined(separator: " · "))
                }
                if !batch.omitted.isEmpty {
                    omissions(batch)
                }
                if !batch.shopping.ingredients.isEmpty {
                    Button(captureText("Review groceries and pack prices")) { shopping = batch }
                        .buttonStyle(PrimaryAction(journal: true))
                        .accessibilityIdentifier("mealPrepPost.shop")
                }
            }
            Button(captureText("Review for my private recipe library")) { Task { await stage(batch) } }
                .frame(minHeight: 44)
                .accessibilityIdentifier("mealPrepPost.library")
            Text(captureText("This closes the post. Review the approved recipes once more before saving them on this iPhone."))
                .font(.footnote).foregroundStyle(Theme.secondary)
        } else {
            Text(captureText("Check for duplicate dishes or amounts that are too large.")).foregroundStyle(Theme.warning)
        }
    }

    private func stage(_ batch: MealPrepBatch) async {
        guard authorize(), !staging, batch.recipes.count <= limit else { return }
        staging = true
        defer { staging = false }
        do {
            try await records.stageMealPrepPost(batch)
            dismiss()
        } catch {
            failure = captureText("Couldn’t open the private library review. Check the recipe text and try again.")
        }
    }
}
