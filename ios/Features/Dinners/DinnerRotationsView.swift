import SwiftUI
import CoreDomain

struct DinnerRotationsView: View {
    @ObservedObject var model: DinnerFeatureModel
    let weekStart: Date
    @Environment(\.dinnerHousehold) private var household
    @State private var manualDinner: ManualDinnerPresentation?
    @AccessibilityFocusState private var manualDinnerFocused: Bool

    private struct ManualDinnerPresentation: Identifiable {
        let id = UUID()
        let origin: DinnerFeatureModel.ChosenMealsOrigin
    }

    var body: some View {
        JournalList {
            if model.paid {
                Section {
                    DinnerBanner(dinnerText("A menu you can use again"),
                        detail: dinnerText("Save the pattern once. Each week, choose which dinners and groceries to add."),
                        pose: .date)
                        .listRowInsets(EdgeInsets())
                    if model.state.acceptedDinners.isEmpty {
                        NavigationLink { DinnerTemplateEditor(model: model, purpose: .reusable) } label: {
                            WorkingRouteLabel(dinnerText("Save a dinner first"), detail: dinnerText("Then choose when to repeat it."), systemImage: "book")
                        }.accessibilityIdentifier("dinner.rotation.prerequisite")
                    } else {
                        NavigationLink { DinnerRotationEditor(model: model, existing: nil) } label: {
                            WorkingRouteLabel(dinnerText("Create rotation"), detail: dinnerText("Choose dinners, then set their nights."), systemImage: "calendar.badge.plus")
                        }.accessibilityIdentifier("dinner.rotation.create")
                    }
                }
                ForEach(model.state.rotations) { rotation in
                    Section {
                        NavigationLink { DinnerRotationReview(model: model, rotation: rotation, initialStart: weekStart) } label: {
                            WorkingRouteLabel(dinnerText("Choose rotation nights"), detail: dinnerFormat("Dinners in this rotation: %d", rotation.entries.count), systemImage: "calendar")
                        }
                        NavigationLink(dinnerText("Edit rotation")) { DinnerRotationEditor(model: model, existing: rotation) }
                    } header: {
                        DinnerSectionTitle(rotation.title, symbol: "repeat")
                    }
                }
                if model.basketPrepAccess(), model.localIdeaWorkspaceID != nil, let editor = model.editorIdentity {
                    Section {
                        NavigationLink { BatchCookingWeekView(model: model, editor: editor, start: weekStart) } label: {
                            WorkingRouteLabel(dinnerText("Two cooking sessions"), detail: dinnerText("Plan what to cook and which days to serve it."), systemImage: "frying.pan")
                        }
                    }
                }
            } else {
                Section {
                    DinnerBanner(dinnerText("Weeknight favorites"),
                        detail: dinnerText("Household planners can save this pattern and choose which nights to use each week."),
                        pose: .date)
                        .listRowInsets(EdgeInsets())
                    LabeledContent(dinnerText("Monday"), value: dinnerText("Tacos"))
                    LabeledContent(dinnerText("Wednesday"), value: dinnerText("Tomato soup"))
                } header: {
                    DinnerSectionTitle(dinnerText("Sample rotation"), symbol: "repeat")
                }
            }
            // Neither a manual draft nor the membership sheet should lose its
            // presenting row when a planning seat arrives or expires.
            Section {
                if #available(iOS 18, *) {
                    NavigationLink { DinnerTemplateEditor(model: model, purpose: .manual) } label: { manualDinnerLabel }
                        .accessibilityIdentifier("dinner.rotation.manual")
                } else {
                    Button {
                        guard model.editable, let origin = model.chosenMealsOrigin else { return }
                        manualDinner = ManualDinnerPresentation(origin: origin)
                    } label: { manualDinnerLabel }
                    .accessibilityIdentifier("dinner.rotation.manual")
                    .accessibilityFocused($manualDinnerFocused)
                    .disabled(!model.editable)
                }
                DinnerDecisionButton(model: model, title: dinnerText("Choose dinners from last week"),
                                     identifier: "dinner.rotation.repeatLastWeek", systemImage: "calendar.badge.clock") {
                    DinnerRepeatWeekView(model: model, initialDate: weekStart)
                }
            } header: {
                DinnerSectionTitle(dinnerText("Included with Free"), symbol: "checkmark.circle")
            }.disabled(!model.editable)
            if let household {
                Section {
                    HouseholdDiscoveryLink(household: household, accessibilityID: "dinner.rotation.membership", origin: .rotations)
                }
            }
            DinnerFeedback(model: model)
        }
        .navigationTitle(dinnerText("Rotations")).dinnerAccess(model, keepsOrigin: true)
        .sheet(item: $manualDinner, onDismiss: { manualDinnerFocused = true }) { presentation in
            DinnerScopedPlannerSheet(model: model, origin: presentation.origin, protectsManualEdits: true,
                                     close: { manualDinner = nil }) {
                DinnerTemplateEditor(model: model, purpose: .manual, reviewPresentation: .inPlace)
            }
            .environment(\.advanceToDinnerApply, nil)
            .environment(\.closeDinnerDecision, nil)
            .presentationDetents([.large])
        }
    }

    private var manualDinnerLabel: some View {
        WorkingRouteLabel(dinnerText("Plan one dinner"), detail: dinnerText("Choose a meal and night for free."),
                          systemImage: "calendar.badge.plus")
    }
}

private struct DinnerRotationRow: Identifiable, Equatable {
    var id = UUID()
    var acceptedDinnerID: UUID?
    var offset = -1
    var pinned = false
}

struct DinnerRotationEditor: View {
    @ObservedObject var model: DinnerFeatureModel
    @State private var existing: DinnerRotation?
    @State private var owner: DinnerFeatureModel.EditorIdentity?
    @State private var id: UUID
    @State private var title: String
    @State private var entries: [DinnerRotationRow]
    @State private var originalEntries: [DinnerRotationRow]
    @State private var saving = false
    @State private var confirmDiscard = false
    @Environment(\.dismiss) private var dismiss

    init(model: DinnerFeatureModel, existing: DinnerRotation?) {
        self.model = model
        _existing = State(initialValue: existing)
        let rows = existing?.entries.map {
            DinnerRotationRow(id: $0.id, acceptedDinnerID: $0.acceptedDinnerID, offset: $0.dayOffset ?? -1, pinned: $0.pinned)
        } ?? [DinnerRotationRow()]
        _owner = State(initialValue: model.editorIdentity)
        _id = State(initialValue: existing?.id ?? UUID())
        _title = State(initialValue: existing?.title ?? "")
        _entries = State(initialValue: rows)
        _originalEntries = State(initialValue: rows)
    }
    private var authorized: Bool {
        owner != nil && owner == model.editorIdentity && model.paid
    }
    private var originalIsCurrent: Bool {
        existing.map { model.state.rotations.contains($0) } ?? true
    }
    private var dirty: Bool { authorized && (title != (existing?.title ?? "") || entries != originalEntries) }
    private var canSave: Bool {
        authorized && originalIsCurrent && model.editable && !saving && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !entries.isEmpty && entries.allSatisfy { row in model.state.acceptedDinners.contains { $0.id == row.acceptedDinnerID } }
    }

    var body: some View {
        DinnerEditorFocus { focus in editor(focus) }
            .dinnerAccess(model)
    }

    private func editor(_ focus: FocusState<String?>.Binding) -> some View {
        WorkingForm {
            if authorized {
                Section {
                    Text(dinnerText("Saving this rotation leaves your calendar and shopping list unchanged. Choose nights from Rotations when you’re ready."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    DinnerNamedInput(title: dinnerText("Rotation name"), activate: { focus.wrappedValue = "name" }) {
                        TextField(dinnerText("Rotation name"), text: $title, prompt: Text(dinnerText("For example, Weeknight favorites")))
                            .focused(focus, equals: "name").submitLabel(.done)
                            .onSubmit { focus.wrappedValue = nil }
                            .accessibilityIdentifier("dinner.rotation.name")
                    }
                }
                ForEach(entries) { entry in
                    let fields = dinnerDraftBinding(entry, in: $entries)
                    Section {
                        DinnerOptionField(title: dinnerText("Dinner")) {
                            Picker(dinnerText("Dinner"), selection: fields.acceptedDinnerID) {
                                Text(dinnerText("Select dinner")).tag(UUID?.none)
                                ForEach(model.state.acceptedDinners) { Text(verbatim: $0.template.title).tag(Optional($0.id)) }
                            }
                        }
                        DinnerOptionField(title: dinnerText("Night relative to week start")) {
                            Picker(dinnerText("Night relative to week start"), selection: fields.offset) {
                                Text(dinnerText("Unscheduled")).tag(-1)
                                ForEach(0..<7) { Text(dinnerFormat("Day %d", $0 + 1)).tag($0) }
                            }
                        }
                        Toggle(dinnerText("Pin this dinner"), isOn: fields.pinned)
                        Button(dinnerText("Remove rotation entry"), role: .destructive) { entries.removeAll { $0.id == entry.id } }
                    } header: {
                        DinnerSectionTitle(dinnerFormat("Dinner %d", (entries.firstIndex { $0.id == entry.id } ?? 0) + 1),
                                           symbol: entry.pinned ? "pin.fill" : "fork.knife")
                    } footer: {
                        if entry.acceptedDinnerID == nil { Text(dinnerText("Choose a saved dinner for this entry.")) }
                    }
                }
                Section {
                    Button(dinnerText("Add rotation entry")) { entries.append(DinnerRotationRow()) }.disabled(entries.count >= 100)
                    Button(dinnerText("Save rotation")) { focus.wrappedValue = nil; save() }
                        .buttonStyle(PrimaryAction()).disabled(!canSave).accessibilityIdentifier("dinner.rotation.save")
                }
                if !originalIsCurrent {
                    Text(dinnerText("This rotation changed. Reopen it before saving your edits.")).foregroundStyle(Theme.error)
                }
                DinnerFeedback(model: model)
            } else { Text(dinnerText("Planning access changed or expired. Reconnect and review again.")) }
        }
        .disabled(saving)
        .navigationTitle(dinnerText(existing == nil ? "Create rotation" : "Edit rotation"))
        .navigationBarBackButtonHidden(dirty)
        .toolbar {
            if dirty {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(dinnerText("Cancel")) { confirmDiscard = true }.disabled(saving)
                }
            }
        }
        .alert(dinnerText("Discard these rotation changes?"), isPresented: $confirmDiscard) {
            Button(dinnerText("Discard changes"), role: .destructive) { dismiss() }
            Button(dinnerText("Keep editing"), role: .cancel) {}
        }
    }

    private func save() {
        guard canSave else { return }
        saving = true
        let converted = entries.compactMap { row in
            row.acceptedDinnerID.map { DinnerRotationEntry(id: row.id, acceptedDinnerID: $0, dayOffset: row.offset < 0 ? nil : row.offset, pinned: row.pinned) }
        }
        guard converted.count == entries.count else { saving = false; return }
        let (revision, overflow) = existing?.revision.addingReportingOverflow(1) ?? (0, false)
        guard !overflow else { saving = false; model.report(DomainError.overflow); return }
        let rotation = DinnerRotation(id: id, revision: revision, title: title.trimmingCharacters(in: .whitespacesAndNewlines), entries: converted)
        Task {
            defer { saving = false }
            guard authorized else { return }
            if await model.saveRotation(rotation), authorized { dismiss() }
        }
    }
}

struct DinnerRotationReview: View {
    @ObservedObject var model: DinnerFeatureModel
    @EnvironmentObject private var pickup: PickupModel
    @State private var rotation: DinnerRotation
    @State private var owner: DinnerFeatureModel.EditorIdentity?
    @State private var start: Date
    @State private var selected = Set<UUID>()
    @State private var showPreview = false
    @Environment(\.locale) private var locale

    init(model: DinnerFeatureModel, rotation: DinnerRotation, initialStart: Date) {
        self.model = model
        _rotation = State(initialValue: rotation)
        _owner = State(initialValue: model.editorIdentity)
        _start = State(initialValue: initialStart)
    }
    var body: some View {
        let authorized = owner != nil && model.editorIdentity == owner && model.paid
        WorkingForm {
            if authorized, let shop = model.shop, model.state.rotations.contains(rotation),
               let first = try? MealDay(date: start, timeZoneIdentifier: shop.basis.timeZoneIdentifier),
               let current = try? model.currentMeals(pickup: pickup) {
                Section {
                    DinnerBanner(dinnerText("Which nights do you want?"),
                        detail: dinnerText("Day 1 is the date you pick below. Only selected dinners go into the preview. Existing dinners stay on the calendar."),
                        pose: .date)
                        .listRowInsets(EdgeInsets())
                    JournalSourceLabel(kind: .shoppingList, title: dinnerDestinationLabel(shop, in: model.workspace))
                    DinnerOptionField(title: dinnerText("Week starting")) {
                        DatePicker(dinnerText("Week starting"), selection: $start, displayedComponents: .date)
                            .environment(\.timeZone, TimeZone(identifier: first.timeZoneIdentifier) ?? .current)
                    }
                } footer: { Text(DinnerWeekDate.zoneLabel(first, locale: locale)) }
                Section {
                    let available = rotation.entries.filter { entry in
                        model.state.acceptedDinners.contains { $0.id == entry.acceptedDinnerID }
                    }
                    if available.count > 1 {
                        DinnerSelectionControls(ids: available.map(\.id), selected: $selected)
                    }
                    ForEach(rotation.entries) { entry in
                        let recipe = model.state.acceptedDinners.first { $0.id == entry.acceptedDinnerID }?.template
                        Toggle(isOn: Binding(get: { selected.contains(entry.id) }, set: { include in
                            if include { selected.insert(entry.id) } else { selected.remove(entry.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 4) {
                                let day = try? entry.scheduledDay(starting: first)
                                Text(day.map { DinnerWeekDate.label($0, locale: locale) } ?? dinnerText("Unscheduled"))
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                                Text(verbatim: recipe?.title ?? dinnerText("Unavailable dinner")).font(Theme.editorialFont(.title3))
                                if let recipe { Text(dinnerFormat("Servings: %@", recipe.servings.description)).font(.subheadline) }
                                if let day {
                                    DinnerNightContext(day: day, current: current, away: model.state.weekNotes.contains {
                                        $0.shopID == shop.id && $0.kind == .away && $0.day.hasSameCivilDate(as: day)
                                    })
                                }
                                if entry.pinned { Label(dinnerText("Pinned"), systemImage: "pin.fill").font(.caption) }
                            }.fixedSize(horizontal: false, vertical: true)
                        }.toggleStyle(LabeledRowToggleStyle()).disabled(recipe == nil)
                    }
                } header: { DinnerSectionTitle(dinnerText("Choose rotation nights"), symbol: "calendar") }
                  footer: { DinnerSelectionSummary(count: selected.count) }
                Section {
                    Button(dinnerText("Preview selected nights")) {
                        showPreview = model.previewRotation(rotation, selected: rotation.entries.filter { selected.contains($0.id) }.map(\.id), start: first)
                    }.buttonStyle(PrimaryAction()).disabled(selected.isEmpty || !model.editable)
                }
                DinnerFeedback(model: model)
            } else { Text(dinnerText("Reopen this rotation from your current dinner plan.")) }
        }.navigationTitle(authorized ? rotation.title : dinnerText("Rotations")).dinnerAccess(model)
            .dinnerApplyPresentation(model, presented: $showPreview)
    }
}
