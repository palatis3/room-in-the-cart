import SwiftUI
import CoreDomain

struct DinnerPreviewView: View {
    @ObservedObject var model: DinnerFeatureModel
    var showsToolbarCancel = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.closeDinnerDecision) private var close
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @EnvironmentObject private var pickup: PickupModel
    @State private var detailedReviewID: UUID?
    @State private var saved: SavedSchedule?
    @AccessibilityFocusState private var savedFocused: Bool

    private struct SavedSchedule {
        let identity: DinnerFeatureModel.EditorIdentity
        let reviewID: UUID
        let mealIDs: [UUID]
        let lineIDs: Set<UUID>
        let before: [UUID: String]
    }

    private var savedMeals: [MealOccurrence]? {
        guard let saved, model.accessAvailable, model.editorIdentity == saved.identity,
              saved.mealIDs.count == 1 || (model.basketPrepAccess() && model.paid && model.budgetVisible),
              let shop = model.shop, model.state.applyReceipts.contains(where: {
                  $0.id == saved.reviewID && $0.appliedBy == saved.identity.actorID &&
                  $0.proposal.shopID == shop.id && $0.revisionID == shop.revisionID
              }) else { return nil }
        let meals = saved.mealIDs.compactMap { id in shop.mealOccurrences.first { $0.id == id && $0.removedAt == nil } }
        return meals.count == saved.mealIDs.count ? meals : nil
    }

    private func dateLabel(_ day: MealDay) -> String {
        DinnerWeekDate.label(day, locale: locale)
    }

    private func scheduleFacts(_ meal: MealOccurrence) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: meal.title).marketJournalTitle(.title2)
            if let day = meal.scheduledDay, let date = day.date, let zone = TimeZone(identifier: day.timeZoneIdentifier) {
                Text(date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: zone)))
            } else {
                Text(meal.scheduledDay?.iso8601 ?? dinnerText("Unscheduled"))
            }
            Text(dinnerFormat("Servings: %@", meal.servings.description)).monospacedDigit()
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine).accessibilityIdentifier("dinnerPreviewMeal-" + meal.id.uuidString)
    }

    private func destination(_ shop: ShoppingLedger) -> some View {
        Text(verbatim: dinnerListCaption(dinnerDestinationLabel(shop, in: model.workspace)))
            .marketJournalTitle(.title3)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("dinner.preview.destination")
    }

    private func finish() { if let close { close() } else { dismiss() } }
    private func cancel() {
        guard !model.busy else { return }
        model.cancelPreview()
        finish()
    }

    private func current(_ preview: DinnerPreview, in shop: ShoppingLedger) -> Bool {
        model.canReviewPreview && model.preview?.proposal.id == preview.proposal.id &&
        shop.id == preview.proposal.shopID && shop.revisionID == preview.proposal.baseRevisionID &&
        model.state.revisionID == preview.proposal.planningRevisionID
    }

    // Only the schedule edit and dinner baskets stay here for a receipt.
    // Manual entry owns its own confirmation and checks the committed occurrence.
    private func apply(_ preview: DinnerPreview, receiptFor mealIDs: [UUID]? = nil) {
        Task {
            guard let shop = model.shop, let identity = model.editorIdentity,
                  current(preview, in: shop), model.canApply else { return }
            guard await model.applyPreview() else { return }
            guard let mealIDs else { finish(); return }
            let changed = Set(preview.changedContributionIDs)
            let affected = Set(preview.projectedContributions.filter { changed.contains($0.id) }.map(\.lineID))
            let before = shop.lines.filter { affected.contains($0.id) }.reduce(into: [UUID: String]()) { result, line in
                result[line.id] = dinnerQuantity(try? shop.quantity(forLineID: line.id), named: line.name)
            }
            saved = SavedSchedule(identity: identity, reviewID: preview.proposal.id, mealIDs: mealIDs,
                                  lineIDs: affected, before: before)
        }
    }

    var body: some View {
        JournalList(sectionSpacing: 14) {
            Group {
                if let saved {
                    if let meals = savedMeals, let shop = model.shop {
                        receipt(saved, meals: meals, shop: shop)
                    } else {
                        Section { Text(dinnerText("This dinner changed. Review the current dinner plan.")) }
                    }
                } else if let preview = model.preview, let shop = model.shop, current(preview, in: shop) {
                    if detailedReviewID != preview.proposal.id, model.canApply, let workspaceID = model.localIdeaWorkspaceID,
                       let meal = preview.unchangedGroceriesForScheduleEdit(in: model.workspace, workspaceID: workspaceID) {
                        scheduleReview(meal, preview: preview, shop: shop)
                    } else {
                        fullReview(preview, shop: shop)
                    }
                } else if model.busy {
                    Section { ProgressView(ledgerText("Saving…")) }
                } else if model.preview != nil {
                    Section {
                        Text(dinnerText(model.canReviewPreview
                            ? "The pickup or dinner plan changed. Make a new preview before applying."
                            : "This review is no longer available. Cancel it to see your current planning options."))
                        cancelButton
                    }
                } else {
                    Section { Text(dinnerText("No dinner changes are waiting for review.")) }
                }
                if saved == nil { DinnerFeedback(model: model) }
            }.listRowBackground(Theme.surface)
        }
            // A receipt starts at its confirmation, even when the review was scrolled to Save.
            .id(saved?.reviewID)
            .navigationTitle(dinnerText(savedMeals.map { $0.count == 1 ? "Dinner" : "Dinners" } ?? "Dinner preview"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsToolbarCancel {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(dinnerText("Edit"), action: cancel)
                            .disabled(model.busy).accessibilityIdentifier("dinner.preview.cancel")
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if saved == nil, let preview = model.preview, let shop = model.shop,
                   current(preview, in: shop), pinsManualAction(preview) {
                    let meals = preview.projectedMeals.filter { preview.changedOccurrenceIDs.contains($0.id) }
                    applyButton(preview, meals: meals)
                        .padding(.horizontal, 20).padding(.vertical, 8)
                        .background(Theme.canvas)
                }
            }
            .preference(key: DinnerScheduleReceiptVisible.self, value: saved != nil)
            .dinnerAccess(model)
    }

    @ViewBuilder private func receipt(_ result: SavedSchedule, meals: [MealOccurrence], shop: ShoppingLedger) -> some View {
        Section {
            let confirmation = meals.count == 4 ? weekPlanText("Four dinners added") : dinnerText(meals.count == 3 ? "Three dinners added" : "Dinner changes saved.")
            HStack {
                Label(confirmation, systemImage: "checkmark.circle.fill")
                    .font(.headline).foregroundStyle(Theme.onSelection)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(confirmation)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($savedFocused)
                    .accessibilityIdentifier("dinner.schedule.saved")
                    .onAppear { savedFocused = true }
                if !typeSize.isAccessibilitySize {
                    Spacer(minLength: 8)
                    DinnerPear(.checked, size: 58)
                }
            }
            .dinnerPaper(DinnerTint.sage).listRowInsets(EdgeInsets())
            ForEach(meals) { meal in
                scheduleFacts(meal)
                ForEach(meal.servingGroups.filter(\.isProtected)) { group in
                    Text(dinnerProtectedServings(group))
                }
            }
        }
        Section {
            destination(shop)
            if result.lineIDs.isEmpty {
                Text(dinnerText("The grocery amounts on this list stay the same."))
            } else {
                ForEach(shop.lines.filter { result.lineIDs.contains($0.id) }) { line in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: line.name).font(.headline)
                        if let old = result.before[line.id] {
                            Text(dinnerFormat("Before: %@", old))
                        } else {
                            Text(dinnerText("New list item"))
                        }
                        let sources = shop.contributions(forLineID: line.id)
                        let amount = !sources.isEmpty && sources.allSatisfy(\.isHandCheckedUnmeasuredIngredient)
                            ? dinnerText("No amount specified")
                            : dinnerQuantity(try? shop.quantity(forLineID: line.id), named: line.name)
                        Text(dinnerFormat("After: %@", amount)).fontWeight(.semibold).monospacedDigit()
                    }.accessibilityElement(children: .combine).accessibilityIdentifier("dinner.schedule.line." + line.id.uuidString)
                }
            }
        }
        Section {
            Button(ledgerText("Done")) { finish() }.buttonStyle(PrimaryAction())
                .accessibilityIdentifier("dinner.schedule.done")
        }
    }

    @ViewBuilder private func scheduleReview(_ meal: MealOccurrence, preview: DinnerPreview, shop: ShoppingLedger) -> some View {
        Section {
            HStack {
                scheduleFacts(meal)
                if !typeSize.isAccessibilitySize { DinnerPear(.date, size: 64) }
            }
            .dinnerPaper().listRowInsets(EdgeInsets())
            destination(shop)
            let ingredientIDs = Set(meal.ingredientContributionIDs)
            let names = preview.projectedContributions.filter { ingredientIDs.contains($0.id) && $0.removedAt == nil }.map(\.productName)
            Text(stableAmounts(names)).accessibilityIdentifier("dinner.schedule.groceries")
            Button(dinnerText("Save dinner plan")) { apply(preview, receiptFor: [meal.id]) }
                .buttonStyle(PrimaryAction()).disabled(!model.canApply)
                .accessibilityIdentifier("dinnerApply")
        }
        Section {
            Button(dinnerText("Show full review")) { detailedReviewID = preview.proposal.id }
                .accessibilityIdentifier("dinner.schedule.showFull")
            cancelButton
        }
    }

    private func stableAmounts(_ names: [String]) -> String {
        if names.isEmpty { return dinnerText("The grocery amounts on this list stay the same.") }
        return names.count <= 2
            ? dinnerFormat("The grocery amounts for %@ stay the same.", ListFormatter.localizedString(byJoining: names))
            : dinnerFormat("Grocery amounts stay the same for %lld ingredients.", Int64(names.count))
    }

    @ViewBuilder private func fullReview(_ preview: DinnerPreview, shop: ShoppingLedger) -> some View {
        let meals = preview.projectedMeals.filter { preview.changedOccurrenceIDs.contains($0.id) }
        if !model.sharedPreview && !preview.needsPurchaseAmendment {
            reviewPurpose(preview.proposal)
        }
        if !meals.isEmpty {
            Section {
                ForEach(meals) { meal in
                    HStack(spacing: 12) {
                        mealReview(meal, preview: preview, shop: shop)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if !typeSize.isAccessibilitySize, meals.count == 1, meal.removedAt == nil,
                           preview.proposal.tool == .manual, !preview.proposal.isIsolatedPreview {
                            DinnerPear(.basket, size: 68)
                        }
                    }
                    .dinnerPaper(meal.removedAt == nil ? DinnerTint.lavender : Theme.warningSurface)
                    .listRowInsets(EdgeInsets())
                }
            }
        }
        if preview.needsPurchaseAmendment || model.sharedPreview {
            Section {
                if preview.proposal.isIsolatedPreview { Text(dinnerText("Exploration only. This preview cannot be applied.")) }
                if preview.needsPurchaseAmendment { Text(dinnerText("This basket is locked. Save a proposal for a purchase amendment.")) }
                if model.sharedPreview { Text(dinnerText("Shared changes need an authorized server commit. You can save this proposal on this device.")) }
            }
        }
        if let review = preview.proposal.weekReview, model.paid, model.budgetVisible {
            Section { WeekComparisonSummary(review: review) }
        }
        groceries(preview, shop: shop)
        if let detail = model.currentSwapReview {
            DinnerSwapEvidenceView(review: detail, showPrices: model.budgetVisible, showBasket: model.canReadSwapBasket)
        }
        otherEffects(preview)
        DinnerSharedProposalEntry(model: model, preview: preview)
        actions(preview, meals: meals)
    }

    @ViewBuilder private func reviewPurpose(_ proposal: DinnerProposal) -> some View {
        if proposal.isIsolatedPreview {
            WorkingRecordHeading(dinnerText("Exploration only. This preview cannot be applied."),
                detail: dinnerText(proposal.tool == .guests
                    ? "Cancel this preview and choose Edit quantities manually on the dinner to enter your own amounts."
                    : "Cancel this preview to return to Dinners. You can still plan a dinner by hand."),
                systemImage: "eye")
        } else if proposal.repeatWeek != nil {
            DinnerBanner(dinnerText("Review the new week"),
                detail: dinnerText("These choices change the destination list. Last week’s dinners stay as they were."),
                pose: .date).listRowInsets(EdgeInsets())
        } else if proposal.tool == .rotation || proposal.tool.isMealBasket {
            DinnerBanner(dinnerText("Check the nights and groceries"),
                detail: dinnerText("Confirming adds these dinners and ingredient amounts to your plan. You can still cancel without changing the list."),
                pose: .date).listRowInsets(EdgeInsets())
        } else if proposal.tool == .guests {
            DinnerBanner(dinnerText("Check the new portions"),
                detail: dinnerText("Check the ingredient amounts for each group. Protected portions stay the same."),
                pose: .math).listRowInsets(EdgeInsets())
        } else if proposal.swapOriginalID != nil || proposal.tool == .pairing {
            DinnerBanner(dinnerText("Review the replacement"),
                detail: dinnerText("Check which ingredients leave the list and which you’ll need. This swap does not use up pantry stock."),
                pose: .search).listRowInsets(EdgeInsets())
        }
    }

    private func mealReview(_ meal: MealOccurrence, preview: DinnerPreview, shop: ShoppingLedger) -> some View {
        let movesDate = preview.proposal.changes.contains {
            if case .move(let id, _) = $0 { return id == meal.id }
            return false
        }
        return VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: meal.title).marketJournalTitle(.title2)
            Text(meal.removedAt == nil ? dinnerFormat("Servings: %@", meal.servings.description) : dinnerText("Remove chosen dinner"))
                .font(.subheadline.weight(.semibold)).monospacedDigit()
                .foregroundStyle(meal.removedAt == nil ? Theme.ink : Theme.error)
            if movesDate, let original = shop.mealOccurrences.first(where: { $0.id == meal.id }) {
                Text(dinnerFormat("Before: %@", original.scheduledDay.map(dateLabel) ?? dinnerText("Unscheduled")))
                Text(dinnerFormat("After: %@", meal.scheduledDay.map(dateLabel) ?? dinnerText("Unscheduled")))
                Text(dinnerText("The dinner and its serving groups move together. Grocery quantities and separate protected reservations stay as saved. Review any cook instructions already shared for this dinner."))
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "calendar").accessibilityHidden(true)
                    Text(meal.scheduledDay.map(dateLabel) ?? dinnerText("Unscheduled"))
                }
                .font(.subheadline.weight(.medium)).foregroundStyle(Theme.action)
            }
            if let day = meal.scheduledDay, meal.removedAt == nil {
                if day.timeZoneIdentifier != shop.basis.timeZoneIdentifier || day.timeZoneIdentifier != TimeZone.current.identifier {
                    Text(DinnerWeekDate.zoneLabel(day, locale: locale)).foregroundStyle(Theme.secondary)
                }
                if preview.proposal.changes.contains(where: {
                    if case .choose(let choice) = $0 { return choice.occurrenceID == meal.id }
                    return false
                }) {
                    if let current = try? model.currentMeals(pickup: pickup) {
                        let names = current.on(day).filter { !$0.isHidden && !preview.changedOccurrenceIDs.contains($0.id) }.map(\.title)
                        if !names.isEmpty {
                            Text(dinnerFormat("Also staying on this day: %@", ListFormatter.localizedString(byJoining: names)))
                                .font(.subheadline.weight(.medium))
                        }
                    } else {
                        Text(dinnerText("Other dinners on this day could not be verified."))
                    }
                }
            }
            ForEach(meal.servingGroups.filter(\.isProtected)) { group in
                Text(dinnerProtectedServings(group))
            }
        }.accessibilityElement(children: .combine).accessibilityIdentifier("dinnerPreviewMeal-\(meal.id)")
    }

    private func amount(_ source: LedgerContribution) -> String {
        source.isHandCheckedUnmeasuredIngredient ? dinnerText("No amount specified")
            : dinnerQuantity(source.quantity, named: source.productName)
    }

    @ViewBuilder private func groceries(_ preview: DinnerPreview, shop: ShoppingLedger) -> some View {
        let atHome = preview.confirmedAtHomeLineIDs
        let changed = Set(preview.changedContributionIDs)
        let rows = preview.projectedContributions.filter { changed.contains($0.id) }
        let needs = rows.filter { !atHome.contains($0.lineID) }
        let homeRows = rows.filter { atHome.contains($0.lineID) }
        Section {
            destination(shop)
            if needs.isEmpty {
                let adding = preview.proposal.changes.contains { if case .choose = $0 { return true }; return false }
                Text(dinnerText(adding ? "No groceries to add." : "The grocery amounts on this list stay the same."))
                    .accessibilityIdentifier("dinner.preview.noGroceries")
            }
            ForEach(needs) { source in
                needRow(source, preview: preview, shop: shop)
            }
        } footer: {
            if !needs.isEmpty, model.budgetVisible, preview.proposal.tool == .manual,
               preview.proposal.changes.count == 1, case .choose = preview.proposal.changes[0] {
                Text(dinnerText("This review does not estimate the checkout total."))
            }
        }
        if !homeRows.isEmpty {
            Section {
                ForEach(homeRows) { source in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: "checkmark.circle").foregroundStyle(Theme.onSelection).accessibilityHidden(true)
                        Text(verbatim: source.productName).font(.body.weight(.medium))
                    }
                }
            } header: {
                DinnerSectionTitle(dinnerText("Already at home for this dinner"), symbol: "house")
            } footer: {
                Text(dinnerText("Kept in the recipe. You can put it back on the shopping list in Handled."))
            }
        }
    }

    private func needRow(_ source: LedgerContribution, preview: DinnerPreview, shop: ShoppingLedger) -> some View {
        let old = shop.contributions.first { $0.id == source.id }
        let line = shop.lines.first { $0.id == source.lineID }
        let members = preview.projectedContributions.filter { $0.lineID == source.lineID && $0.removedAt == nil }
        // An identical product name isn't proof of a merge. Only the reviewed
        // line ID decides which amounts can be combined.
        let separate: [ShoppingLine]
        if old == nil, line == nil, members.count == 1, source.removedAt == nil,
           preview.proposal.tool == .manual, preview.proposal.changes.count == 1,
           case .choose = preview.proposal.changes[0] {
            separate = shop.purchaseReviewLines.filter {
                $0.name.caseInsensitiveCompare(source.productName) == .orderedSame
            }
        } else { separate = [] }
        return HStack(alignment: .top, spacing: 12) {
            if !typeSize.isAccessibilitySize {
                let removed = source.removedAt != nil
                Image(systemName: removed ? "minus" : old == nil ? "plus" : "arrow.left.arrow.right")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(removed ? Theme.error : old == nil ? Theme.onSelection : Theme.action)
                    .frame(width: 32, height: 32)
                    .background(removed ? Theme.errorSurface : old == nil ? DinnerTint.sage : DinnerTint.lavender,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: source.productName).font(.headline)
                if let old {
                    Text(dinnerFormat("Before: %@", amount(old))).foregroundStyle(Theme.secondary)
                } else if !separate.isEmpty {
                    Text(dinnerText("Separate list item")).foregroundStyle(Theme.secondary)
                } else {
                    Text(dinnerText(line == nil ? "New need" : "On an existing list item"))
                        .foregroundStyle(Theme.secondary)
                }
                if source.removedAt != nil {
                    Text(dinnerText("Remove this dinner need")).foregroundStyle(Theme.error)
                } else if let other = separate.first {
                    Text(dinnerFormat("Amount for this need: %@", amount(source))).monospacedDigit()
                    if separate.count == 1, let existing = try? shop.quantity(forLineID: other.id) {
                        Text(dinnerFormat("Already on a separate row: %@", dinnerQuantity(existing, named: other.name)))
                    } else {
                        Text(dinnerText("A separate row has the same name."))
                    }
                } else if old == nil, line != nil || members.count > 1,
                          preview.proposal.tool == .manual || preview.proposal.tool.isMealBasket {
                    Text(dinnerFormat("Amount for this need: %@", amount(source))).monospacedDigit()
                } else {
                    Text(dinnerFormat("After: %@", amount(source))).fontWeight(.semibold).monospacedDigit()
                }
                if case .protectedNeed(let purpose) = source.source {
                    Text(dinnerText("Protected need"))
                    Text(dinnerFormat("Purpose: %@", purpose))
                    if let reservation = preview.proposal.changes.compactMap({ change -> DinnerReservation? in
                        if case .reserve(let value) = change, value.contributionID == source.id { return value }
                        return nil
                    }).first {
                        Text(reservation.day.map(dateLabel) ?? dinnerText("Unscheduled"))
                    }
                }
                // A contribution is only this dinner's share. The ledger also accounts
                // for other dinners, manual items and food protected within a line.
                if !members.isEmpty, line != nil || members.count > 1 {
                    if let line {
                        Text(dinnerFormat("List before: %@", dinnerQuantity(try? shop.quantity(forLineID: line.id), named: line.name)))
                    }
                    let total = members.allSatisfy(\.isHandCheckedUnmeasuredIngredient)
                        ? dinnerText("No amount specified")
                        : dinnerQuantity(try? preview.projectedQuantity(forLineID: source.lineID), named: line?.name ?? source.productName)
                    Text(dinnerFormat("List after: %@", total)).fontWeight(.semibold)
                }
            }
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine).accessibilityIdentifier("dinnerPreviewNeed-\(source.id)")
    }

    private func actionTitle(_ preview: DinnerPreview, meals: [MealOccurrence]) -> String {
        if preview.proposal.tool == .threeDinnerBasket { return dinnerText("Add 3 dinners") }
        if preview.proposal.tool == .weekComparison { return weekPlanText("Add 4 dinners") }
        guard preview.proposal.changes.count == 1, case .choose = preview.proposal.changes[0],
              preview.proposal.repeatWeek == nil, preview.proposal.batchWeek == nil,
              let meal = meals.first, meals.count == 1 else { return dinnerText("Apply changes once") }
        guard let day = meal.scheduledDay, let date = day.date, let zone = TimeZone(identifier: day.timeZoneIdentifier)
        else { return dinnerText("Add unscheduled dinner") }
        let label = date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: zone))
        return dinnerFormat("Plan dinner for %@", label)
    }

    private var cancelButton: some View {
        Button(dinnerText("Cancel preview"), role: .cancel, action: cancel)
            .disabled(model.busy).accessibilityIdentifier("dinnerCancelPreview")
    }

    private func pinsManualAction(_ preview: DinnerPreview) -> Bool {
        guard showsToolbarCancel, !typeSize.isAccessibilitySize, verticalSize != .compact,
              preview.proposal.tool == .manual, !preview.needsPurchaseAmendment, !model.sharedPreview,
              !preview.proposal.isIsolatedPreview, preview.proposal.changes.count == 1,
              case .choose = preview.proposal.changes[0] else { return false }
        return true
    }

    private func applyButton(_ preview: DinnerPreview, meals: [MealOccurrence]) -> some View {
        Button(actionTitle(preview, meals: meals)) {
            let chosen = preview.proposal.changes.compactMap { change -> UUID? in
                if case .choose(let meal) = change { return meal.occurrenceID }
                return nil
            }
            apply(preview, receiptFor: preview.proposal.tool.isMealBasket ? chosen : nil)
        }.buttonStyle(PrimaryAction())
            .disabled(!model.canApply).accessibilityIdentifier("dinnerApply")
    }

    @ViewBuilder private func actions(_ preview: DinnerPreview, meals: [MealOccurrence]) -> some View {
        Section {
            if !pinsManualAction(preview) { applyButton(preview, meals: meals) }
            cancelButton
        }
        Section {
            Button(dinnerText("Save as draft")) {
                Task {
                    guard let shop = model.shop, current(preview, in: shop), model.editable else { return }
                    _ = await model.savePreviewAsProposal()
                }
            }.disabled(!model.editable || preview.proposal.isIsolatedPreview)
                .accessibilityHint(dinnerText("Find this draft in Saved dinner proposals on this device. Your plan and groceries stay the same."))
                .accessibilityIdentifier("dinner.preview.saveProposal")
        } footer: {
            if !preview.proposal.isIsolatedPreview && model.editable {
                Text(dinnerText("Find this draft in Saved dinner proposals on this device. Your plan and groceries stay the same."))
                    .accessibilityIdentifier("dinner.preview.keepCopy")
            } else {
                Text(dinnerText("A proposal leaves dinners and groceries unchanged. Nothing is sent."))
            }
        }
    }

    @ViewBuilder private func otherEffects(_ preview: DinnerPreview) -> some View {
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
    }
}
