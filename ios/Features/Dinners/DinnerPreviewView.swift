import SwiftUI
import CoreDomain

struct DinnerPreviewView: View {
    @ObservedObject var model: DinnerFeatureModel
    var showsToolbarCancel = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.closeDinnerDecision) private var close
    @State private var detailedReviewID: UUID?
    @State private var saved: SavedSchedule?
    @AccessibilityFocusState private var savedFocused: Bool

    private struct SavedSchedule {
        let identity: DinnerFeatureModel.EditorIdentity
        let reviewID: UUID
        let mealIDs: [UUID]
    }

    private var savedMeals: [MealOccurrence]? {
        guard let saved, model.accessAvailable, model.editorIdentity == saved.identity,
              let shop = model.shop, model.state.applyReceipts.contains(where: {
                  $0.id == saved.reviewID && $0.appliedBy == saved.identity.actorID && $0.proposal.shopID == shop.id
              }) else { return nil }
        let meals = saved.mealIDs.compactMap { id in shop.mealOccurrences.first { $0.id == id && $0.removedAt == nil } }
        return meals.count == saved.mealIDs.count ? meals : nil
    }

    @ViewBuilder private func scheduleFacts(_ meal: MealOccurrence) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: meal.title).font(.headline)
            if let day = meal.scheduledDay, let date = day.date {
                Text(date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: TimeZone(identifier: day.timeZoneIdentifier) ?? .current)))
            }
            Text(dinnerFormat("Servings: %@", meal.servings.description))
        }.accessibilityElement(children: .combine).accessibilityIdentifier("dinnerPreviewMeal-" + meal.id.uuidString)
    }

    private func finish() { if let close { close() } else { dismiss() } }
    private func cancel() {
        guard !model.busy else { return }
        model.cancelPreview()
        finish()
    }
    var body: some View {
        List {
            Group {
                if let meals = savedMeals {
                    Section {
                        let confirmation = dinnerText(meals.count == 3 ? "Three dinners added" : "Dinner changes saved.")
                        Label(confirmation, systemImage: "checkmark.circle.fill")
                            .font(.headline)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(confirmation)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityFocused($savedFocused)
                            .accessibilityIdentifier("dinner.schedule.saved")
                            .onAppear { savedFocused = true }
                        ForEach(meals) { meal in
                            scheduleFacts(meal)
                            if meals.count == 3 {
                                ForEach(meal.servingGroups.filter(\.isProtected)) { group in
                                    Text(dinnerProtectedServings(group))
                                }
                            }
                        }
                        Button(ledgerText("Done")) { finish() }.accessibilityIdentifier("dinner.schedule.done")
                    }
                } else if let preview = model.preview, model.canReviewPreview,
                          detailedReviewID != preview.proposal.id, model.canApply, let workspaceID = model.localIdeaWorkspaceID,
                          let meal = preview.unchangedGroceriesForScheduleEdit(in: model.workspace, workspaceID: workspaceID) {
                    Section {
                        scheduleFacts(meal)
                        let ingredientIDs = Set(meal.ingredientContributionIDs)
                        let names = preview.projectedContributions.filter { ingredientIDs.contains($0.id) && $0.removedAt == nil }.map(\.productName)
                        Text(names.count <= 2 && !names.isEmpty
                            ? dinnerFormat("The grocery amounts for %@ stay the same.", ListFormatter.localizedString(byJoining: names))
                            : dinnerFormat("Grocery amounts stay the same for %lld ingredients.", Int64(names.count)))
                            .accessibilityIdentifier("dinner.schedule.groceries")
                        Button(dinnerText("Save dinner plan")) {
                            guard let identity = model.editorIdentity else { return }
                            Task {
                                if await model.applyPreview() {
                                    saved = SavedSchedule(identity: identity, reviewID: preview.proposal.id, mealIDs: [meal.id])
                                }
                            }
                        }.buttonStyle(PrimaryAction()).disabled(!model.canApply)
                            .accessibilityIdentifier("dinnerApply")
                    }
                    Section {
                        Button(dinnerText("Show full review")) { detailedReviewID = preview.proposal.id }
                            .accessibilityIdentifier("dinner.schedule.showFull")
                        Button(dinnerText("Cancel preview"), role: .cancel, action: cancel)
                            .disabled(model.busy).accessibilityIdentifier("dinnerCancelPreview")
                    }
                } else if let preview = model.preview, model.canReviewPreview {
                    if let detail = model.currentSwapReview {
                        DinnerSwapEvidenceView(review: detail, showPrices: model.budgetVisible, showBasket: model.canReadSwapBasket)
                    }
                    Section {
                        Text(dinnerText("Review before applying")).font(.title2.bold())
                        Text(dinnerText("Only the changes listed here will be applied. Cancel keeps your saved pickup unchanged."))
                        if preview.proposal.isIsolatedPreview { Text(dinnerText("Exploration only. This preview cannot be applied.")) }
                        if preview.needsPurchaseAmendment { Text(dinnerText("This basket is locked. Save a proposal for a purchase amendment.")) }
                        if model.sharedPreview { Text(dinnerText("Shared changes need an authorized server commit. You can save this proposal on this device.")) }
                    }
                    Section(dinnerText("Dinners")) {
                        ForEach(preview.projectedMeals.filter { preview.changedOccurrenceIDs.contains($0.id) }) { meal in
                            let movesDate = preview.proposal.changes.contains {
                                if case .move(let id, _) = $0 { return id == meal.id }
                                return false
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                Text(meal.title).font(.headline)
                                Text(meal.removedAt == nil ? dinnerFormat("Servings: %@", meal.servings.description) : dinnerText("Remove chosen dinner"))
                                if movesDate, let original = model.shop?.mealOccurrences.first(where: { $0.id == meal.id }) {
                                    Text(dinnerFormat("Before: %@", original.scheduledDay.map(dinnerDay) ?? dinnerText("Unscheduled")))
                                    Text(dinnerFormat("After: %@", meal.scheduledDay.map(dinnerDay) ?? dinnerText("Unscheduled")))
                                    Text(dinnerText("The dinner and its serving groups move together. Grocery quantities and separate protected reservations stay as saved. Review any cook instructions already shared for this dinner."))
                                } else {
                                    Text(meal.scheduledDay.map(dinnerDay) ?? dinnerText("Unscheduled"))
                                }
                                ForEach(meal.servingGroups.filter(\.isProtected)) { group in
                                    Text(dinnerProtectedServings(group))
                                }
                            }.accessibilityElement(children: .combine).accessibilityIdentifier("dinnerPreviewMeal-\(meal.id)")
                        }
                    }
                    if let plan = preview.proposal.repeatWeek, !plan.staples.isEmpty {
                        Section(dinnerText("Staples for this pickup")) {
                            ForEach(plan.staples, id: \.review.source) { row in
                                VStack(alignment: .leading) {
                                    Text(verbatim: row.review.line.name).font(.headline)
                                    switch row.choice {
                                    case .skip: Text(dinnerText("Skipped"))
                                    case .alreadyHandled: Text(dinnerText("Already handled"))
                                    case .needed: LabeledContent(dinnerText("Needed"), value: dinnerQuantity(row.quantity))
                                    }
                                }.accessibilityElement(children: .combine)
                            }
                        }
                    }
                    let allocations = preview.proposal.changes.compactMap { change -> DinnerAdjustment? in
                        if case .adjust(let adjustment) = change, adjustment.portionBindings != nil { return adjustment }
                        return nil
                    }
                    if !allocations.isEmpty {
                        Section(dinnerText("Resulting ingredient portions")) {
                            ForEach(allocations, id: \.occurrenceID) { adjustment in
                                ForEach(adjustment.portionBindings ?? []) { binding in
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(preview.projectedContributions.first { $0.id == binding.contributionID }?.productName ?? "")
                                            .font(.headline)
                                        if let group = adjustment.groups.first(where: { $0.id == binding.groupID }) {
                                            Text(group.name)
                                            if group.isProtected { Text(dinnerText("Protected group")) }
                                        }
                                        if let old = model.state.portionBindings.first(where: { $0.id == binding.id }) {
                                            Text(dinnerFormat("Before: %@", dinnerQuantity(old.quantity)))
                                        }
                                        Text(dinnerFormat("After: %@", dinnerQuantity(binding.quantity)))
                                    }.accessibilityElement(children: .combine)
                                        .accessibilityIdentifier("dinnerManualReviewBinding.\(binding.id)")
                                }
                            }
                        }
                    }
                    let atHome = preview.confirmedAtHomeLineIDs
                    Section(dinnerText("Grocery needs")) {
                        if preview.changedContributionIDs.isEmpty, preview.proposal.changes.contains(where: { change in
                            if case .adjust = change { return true }
                            return false
                        }) {
                            Text(dinnerText("The grocery amounts on this list stay the same."))
                        }
                        ForEach(preview.projectedContributions.filter { preview.changedContributionIDs.contains($0.id) && !atHome.contains($0.lineID) }) { source in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(source.productName).font(.headline)
                                if let old = model.shop?.contributions.first(where: { $0.id == source.id }) {
                                    Text(dinnerFormat("Before: %@", dinnerQuantity(old.quantity)))
                                } else { Text(dinnerText("New need")) }
                                Text(source.removedAt == nil ? dinnerFormat("After: %@", dinnerQuantity(source.quantity)) : dinnerText("Remove this dinner need"))
                                if case .protectedNeed(let purpose) = source.source {
                                    Text(dinnerText("Protected need"))
                                    Text(dinnerFormat("Purpose: %@", purpose))
                                    if let reservation = preview.proposal.changes.compactMap({ change -> DinnerReservation? in
                                        if case .reserve(let value) = change, value.contributionID == source.id { return value }
                                        return nil
                                    }).first {
                                        Text(reservation.day.map(dinnerDay) ?? dinnerText("Unscheduled"))
                                    }
                                }
                            }.accessibilityElement(children: .combine).accessibilityIdentifier("dinnerPreviewNeed-\(source.id)")
                        }
                    }
                    let homeRows = preview.projectedContributions.filter { preview.changedContributionIDs.contains($0.id) && atHome.contains($0.lineID) }
                    if !homeRows.isEmpty {
                        Section(dinnerText("Already at home for this dinner")) {
                            ForEach(homeRows) { source in Text(verbatim: source.productName) }
                            Text(dinnerText("Kept in the recipe. You can put it back on the shopping list in Handled."))
                        }
                    }
                    if preview.reviewsGuestPurchases {
                        DinnerGuestPurchaseReview(model: model, preview: preview)
                    }
                    if model.budgetVisible, let basis = preview.budgetBasis,
                       preview.proposal.changes.contains(where: { if case .adoptBasis = $0 { return true }; return false }) {
                        Section(dinnerText("Reviewed store basis")) {
                            Text(basis.branch)
                            if let slot = basis.slot {
                                Text(dinnerFormat("Store slot: %@",dinnerStoreSlot(slot, zoneID: basis.timeZoneIdentifier)))
                                    .accessibilityIdentifier("quoteAdoptionSlot")
                            } else {
                                Text(basis.timeZoneIdentifier)
                            }
                            Text(dinnerText("Changing store facts invalidates the current quote. The reviewed comparison remains in history."))
                        }
                    }
                    DinnerSharedProposalEntry(model: model, preview: preview)
                    Section {
                        Button(dinnerText(preview.proposal.tool == .threeDinnerBasket ? "Add 3 dinners" : "Apply once")) {
                            let identity = model.editorIdentity
                            let chosen = preview.proposal.changes.compactMap { change -> UUID? in
                                if case .choose(let meal) = change { return meal.occurrenceID }
                                return nil
                            }
                            Task {
                                guard await model.applyPreview() else { return }
                                if preview.proposal.tool == .threeDinnerBasket, let identity, chosen.count == 3 {
                                    saved = SavedSchedule(identity: identity, reviewID: preview.proposal.id, mealIDs: chosen)
                                } else { finish() }
                            }
                        }
                            .disabled(!model.canApply).accessibilityIdentifier("dinnerApply")
                        Button(dinnerText("Save proposal on this device")) { Task { _ = await model.savePreviewAsProposal() } }
                            .disabled(!model.editable || preview.proposal.isIsolatedPreview)
                        Button(dinnerText("Cancel preview"), role: .cancel, action: cancel)
                            .disabled(model.busy).accessibilityIdentifier("dinnerCancelPreview")
                    }
                } else { Section { Text(dinnerText("No dinner changes are waiting for review.")) } }
                DinnerFeedback(model: model)
            }.listRowBackground(Theme.surface)
        }.workingSurface()
            .navigationTitle(dinnerText(savedMeals.map { $0.count == 1 ? "Dinner" : "Dinners" } ?? "Dinner preview"))
            .toolbar {
                if showsToolbarCancel {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(dinnerText("Cancel"), action: cancel)
                            .disabled(model.busy).accessibilityIdentifier("dinner.preview.cancel")
                    }
                }
            }
            .preference(key: DinnerScheduleReceiptVisible.self, value: savedMeals != nil)
            .dinnerAccess(model)
    }
}
