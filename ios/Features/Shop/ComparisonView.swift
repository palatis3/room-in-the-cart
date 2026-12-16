import SwiftUI
import OSLog
import CoreDomain
import LocalStore

/// Wait for the iOS 17 push to finish before mounting the comparison's native controls.
struct NewComparisonDestination: View {
    private let draft: ComparisonDraft
    @State private var appeared = false

    init(item: String = "", currency: Currency = .groceryDefault()) {
        var draft = ComparisonDraft(currency: currency)
        draft.item = item
        self.draft = draft
    }

    var body: some View {
        if #available(iOS 18, *) {
            ComparisonView(draft: draft)
        } else if appeared {
            ComparisonView(draft: draft)
        } else {
            ProgressView(changeText("Compare pack prices"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.canvas)
                .background { ComparisonAppearanceObserver { appeared = true } }
                .navigationTitle(changeText("Compare pack prices"))
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct ComparisonAppearanceObserver: UIViewControllerRepresentable {
    let appeared: @MainActor () -> Void
    private static let logger = Logger(subsystem: "dev.roominthecart", category: "comparison-navigation")

    final class Controller: UIViewController {
        var appeared: (@MainActor () -> Void)?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            ComparisonAppearanceObserver.logger.debug("Comparison transition appeared")
            let completion = appeared
            appeared = nil
            Task { @MainActor in completion?() }
        }
    }

    func makeUIViewController(context: Context) -> Controller {
        Self.logger.debug("Preparing comparison transition")
        let controller = Controller()
        controller.view.isUserInteractionEnabled = false
        controller.view.accessibilityElementsHidden = true
        controller.appeared = appeared
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {}
}

struct ComparisonView: View {
    @Environment(\.pantryDigestAccess) private var priceAccess
    @Environment(\.scenePhase) private var scene
    @EnvironmentObject private var workspace: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var child: GuardianChildCoordinator
    private let allowsPersonalPrices: Bool
    private let applyEdits: ((ComparisonDraft) -> Void)?
    private var priceIdentity: CapturePrivateIdentity? {
        guard allowsPersonalPrices, scene == .active, UIApplication.shared.isProtectedDataAvailable,
              !child.presented, household.projection?.grantId == nil else { return nil }
        return CapturePrivateIdentity.current(access: workspace, household: household)
    }
    @EnvironmentObject private var app: AppModel
    @StateObject private var model: ComparisonModel
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var stockExpanded: Bool
    @State private var limitExpanded: Bool
    @State private var firstNameExpanded: Bool
    @State private var secondNameExpanded: Bool
    private enum MissingInput: Hashable, Identifiable {
        case price(ComparisonPack)
        case amount(ComparisonPack)
        case conversion(ComparisonPack)
        var id: Self { self }
    }
    @State private var missingInput: MissingInput?
    @State private var toolbarError: String?
    @State private var editingPreviousResult = false
    @State private var reviewing: Bool
    @State private var saveCount = 0
    private enum ResultFocus: Hashable { case summary, saved, toolbarSaved, error }
    @AccessibilityFocusState private var resultFocused: ResultFocus?
    @FocusState private var inputFocused: String?

    init(draft: ComparisonDraft = ComparisonDraft(), saved: SavedComparison? = nil, allowsPersonalPrices: Bool = true,
         applyEdits: ((ComparisonDraft) -> Void)? = nil) {
        self.allowsPersonalPrices = allowsPersonalPrices
        self.applyEdits = applyEdits
        let model = ComparisonModel(draft: draft, savedRevision: saved?.revision ?? 0)
        model.savedAt = saved?.savedAt
        _model = StateObject(wrappedValue: model)
        _reviewing = State(initialValue: saved != nil)
        _stockExpanded = State(initialValue: !draft.stock.isEmpty || !draft.protected.isEmpty)
        _limitExpanded = State(initialValue: !draft.cap.isEmpty)
        _firstNameExpanded = State(initialValue: !draft.aLabel.isEmpty)
        _secondNameExpanded = State(initialValue: !draft.bLabel.isEmpty)
    }

    var body: some View {
        Group {
            if reviewing, let comparison = model.comparison {
                results(comparison.result, inputs: comparison.inputs)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) { toolbarSaveControl }
                    }
                    .sheet(item: $missingInput) { input in missingInputEditor(input) }
                    .navigationDestination(isPresented: $editingPreviousResult) {
                        // Back discards this editor's private working copy, including invalid input.
                        ComparisonView(draft: model.draft, allowsPersonalPrices: allowsPersonalPrices) { revised in
                            model.draft = revised
                            editingPreviousResult = false
                            updateResult()
                        }
                    }
            } else {
                editor
                    .toolbar {
                        if let field = inputFocused {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button {
                                    inputFocused = nil
                                } label: {
                                    Text(tr("Done"))
                                        .frame(minWidth: 44, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .accessibilityIdentifier("comparison.done." + field)
                            }
                        } else if applyEdits != nil {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button(tr("Recalculate"), action: updateResult)
                                    .accessibilityIdentifier("comparison.recalculate")
                            }
                        }
                    }
            }
        }
        .alert(reviewing ? tr("Save") : applyEdits == nil ? compareActionTitle : tr("Recalculate"), isPresented: Binding(
            get: { toolbarError != nil },
            set: { if !$0 { toolbarError = nil } }
        ), presenting: toolbarError) { _ in
            Button(tr("Done"), role: .cancel) {}
        } message: { error in
            Text(error)
        }
        .workingSurface()
        .navigationTitle(changeText("Compare pack prices"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.canvas, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .onAppear { if reviewing { model.compare() } }
    }

    @ViewBuilder private var toolbarSaveControl: some View {
        if model.savedAt != nil {
            Text(tr("Saved"))
                .accessibilityLabel(tr("Saved on this iPhone"))
                .accessibilityIdentifier("comparison.toolbarSaved")
                .accessibilityFocused($resultFocused, equals: .toolbarSaved)
        } else {
            Button {
                saveComparison(focusAfterSave: .toolbarSaved)
            } label: {
                Text(tr("Save"))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(tr(model.saving ? "Saving…" : "Save comparison"))
            .accessibilityIdentifier("comparison.toolbarSave")
            .disabled(model.saving)
        }
    }

    private func saveComparison(focusAfterSave: ResultFocus) {
        Task {
            guard !model.saving, model.savedAt == nil else { return }
            await model.save(in: app.store)
            await app.refresh()
            guard reviewing else { return }
            if model.savedAt != nil {
                if scene == .active { saveCount += 1 }
                resultFocused = focusAfterSave
            } else if let error = model.error {
                if focusAfterSave == .toolbarSaved { toolbarError = error }
                else { resultFocused = .error }
            }
        }
    }

    @ViewBuilder private func missingInputEditor(_ input: MissingInput) -> some View {
        switch input {
        case .price(let pack):
            MissingPackPriceEditor(target: pack, currency: model.draft.currency) { literal in
                switch pack {
                case .a: model.draft.aPrice = literal
                case .b: model.draft.bPrice = literal
                }
                updateResult()
            }
        case .amount(let pack):
            MissingPackAmountEditor(pack: pack, unit: pack == .a ? model.draft.aUnit : model.draft.bUnit) { literal, unit in
                model.draft.setUsableAmount(literal, unit: unit, for: pack)
                updateResult()
            }
        case .conversion(let pack):
            let first = pack == .a
            let label = first ? model.draft.aLabel : model.draft.bLabel
            PackConversionEditor(packLabel: label.isEmpty ? tr(first ? "Pack A" : "Pack B") : label,
                                 sourceUnit: first ? model.draft.aUnit : model.draft.bUnit,
                                 targetUnit: model.draft.unit, conversion: Binding(
                get: { first ? model.draft.aConversion : model.draft.bConversion },
                set: { conversion in
                    if first { model.draft.aConversion = conversion } else { model.draft.bConversion = conversion }
                    updateResult()
                }
            ))
        }
    }

    private func updateResult() {
        inputFocused = nil
        missingInput = nil
        model.compare()
        if let applyEdits, model.result != nil {
            applyEdits(model.draft)
            return
        }
        reviewing = model.result != nil
        // A submission can come from any field, several screens from the inline error.
        toolbarError = model.error
        resultFocused = reviewing ? .summary : .error
    }

    private var editRow: some View {
        Button { editingPreviousResult = true } label: {
            HStack(spacing: 12) {
                Label(tr("Edit"), systemImage: "pencil")
                Spacer(minLength: 8)
                Image(systemName: "chevron.forward").accessibilityHidden(true)
            }
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 12)
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(Theme.action)
            .accessibilityIdentifier("editComparison")
            .padding(.horizontal, 16).padding(.vertical, 6)
    }

    private func revealEditorField(_ field: String?, with scroll: ScrollViewProxy) {
        guard scene == .active, !reviewing, let field else { return }
        scroll.scrollTo(field == "itemCap" ? "comparisonLimitEntry" : "packField." + field, anchor: .center)
    }

    private var editor: some View {
        ScrollViewReader { scroll in
            editorFields
                .onChange(of: limitExpanded) { _, expanded in
                    if expanded { scroll.scrollTo("comparisonLimitEntry") }
                }
                // Moving between two amount boxes can reuse the same keyboard.
                // Align the newly focused row, then account for any keyboard resize.
                .onChange(of: inputFocused) { _, field in revealEditorField(field, with: scroll) }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    revealEditorField(inputFocused, with: scroll)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let field = inputFocused {
                        editingBar(field: field, scroll: scroll)
                    } else if applyEdits == nil || offersPackAOnly {
                        editorActions
                    }
                }
        }
    }

    private var offersPackAOnly: Bool {
        let draft = model.draft
        return !draft.usesSinglePack && !draft.hasSecondPackEntries &&
            (!draft.aLabel.isEmpty || !draft.aQuantity.isEmpty || !draft.aPrice.isEmpty)
    }

    private var editorActions: some View {
        let actions = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        // Removing a row above Pack B on the first keystroke can scroll its
        // focused field offscreen. Keep the choice outside the scrolling form.
        return actions {
            if offersPackAOnly {
                Button {
                    guard offersPackAOnly else { return }
                    model.draft.singlePack = true
                    updateResult()
                } label: {
                    Text(shopText("Review A only"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.action)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12).padding(.vertical, 4)
                        .frame(minWidth: 44, maxWidth: typeSize >= .xxLarge ? .infinity : nil, minHeight: 48)
                        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.controlEdge) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(shopText("Review Pack A only"))
                .accessibilityIdentifier("comparison.singlePack")
            }
            if applyEdits == nil { compareButton(id: "compare") }
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .background(Theme.canvas)
        .overlay(alignment: .top) { Divider().accessibilityHidden(true) }
    }

    private var editorFields: some View {
        WorkingForm {
            Section {
                ShopHeading(tr("What you need"),
                            detail: shopText("Saving this comparison leaves your list unchanged."),
                            pose: .math)
                    .listRowInsets(EdgeInsets())
                WorkingField(tr("Item name"), onTitleTap: { inputFocused = "itemName" }) {
                    TextField(tr("Item name"), text: $model.draft.item, prompt: Text(verbatim: ""), axis: .vertical)
                        .textFieldStyle(WorkingInputStyle())
                        .focused($inputFocused, equals: "itemName").accessibilityIdentifier("itemName")
                        .frame(minHeight: 44)
                }.id("packField.itemName")
                entry(tr("Total amount needed"), text: $model.draft.needed, id: "needed")
                unitPicker("Needed unit", selection: $model.draft.unit, id: "neededUnit")
                GroceryCurrencyPicker(selection: $model.draft.currency)
                    .disabled(model.draft.hasMoneyEntries)
                    .accessibilityIdentifier("comparison.currency")
            } footer: {
                if model.draft.hasMoneyEntries {
                    Text(changeText("Clear both pack prices and the item spending limit to change currency."))
                } else {
                    Text(changeText("Enter how much you need, then check the usable amount and price on each pack."))
                }
            }
            offerSection("Pack A", label: $model.draft.aLabel, quantity: $model.draft.aQuantity, unit: $model.draft.aUnit, price: $model.draft.aPrice, conversion: $model.draft.aConversion, prefix: "a")
            if model.draft.usesSinglePack {
                Button { model.draft.singlePack = nil } label: {
                    ShopActionLabel(ledgerText("Compare another pack"), systemImage: "plus.circle")
                }
                .accessibilityIdentifier("comparison.addSecondPack")
            } else {
                offerSection("Pack B", label: $model.draft.bLabel, quantity: $model.draft.bQuantity, unit: $model.draft.bUnit, price: $model.draft.bPrice, conversion: $model.draft.bConversion, prefix: "b")
            }
            Section {
                let title = changeText("Spending limit for this item")
                DisclosureGroup(isExpanded: $limitExpanded) {
                    entry(groceryCurrencyLabel("Item spending limit (%@, optional)", model.draft.currency), text: $model.draft.cap, id: "itemCap", keyboard: .decimalPad)
                        .id("comparisonLimitEntry")
                    Text(tr("This limit covers this item only. Other groceries, fees and taxes are not included."))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                } label: { Text(title) }
                .disclosureGroupStyle(LabeledFormDisclosureStyle(label: title, identifier: "comparisonItemLimitDisclosure"))
            }
            Section {
                DisclosureGroup(isExpanded: $stockExpanded) {
                    entry(tr("Available at home"), text: $model.draft.stock, id: "stock")
                    entry(tr("Set aside within the total"), text: $model.draft.protected, id: "protected")
                    Text(tr("Use the same unit as your shopping need. Count only food available for this item. Include any set-aside portions in the total you need."))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                } label: {
                    Text(tr("Food at home and set-aside portions"))
                }
                .disclosureGroupStyle(LabeledFormDisclosureStyle(label: tr("Food at home and set-aside portions"),
                                                                identifier: "comparisonStockDisclosure"))
            }
            if let error = model.error { errorRow(error) }
            if applyEdits != nil {
                Section {
                    Button(tr("Recalculate"), action: updateResult)
                        .buttonStyle(PrimaryAction()).accessibilityIdentifier("compare")
                        .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
            }
        }
    }

    private var compareActionTitle: String {
        model.draft.usesSinglePack ? ledgerText("Review this pack only") : changeText("Compare packs")
    }

    private func compareButton(id: String) -> some View {
        Button(typeSize.isAccessibilitySize && !model.draft.usesSinglePack ? changeText("Compare") : compareActionTitle,
               action: updateResult)
            .buttonStyle(PrimaryAction())
            .accessibilityLabel(compareActionTitle)
            .accessibilityIdentifier(id)
    }

    private func nextPackField(after field: String) -> (id: String, title: String)? {
        let draft = model.draft
        switch field {
        case "itemName" where draft.needed.isEmpty: return ("needed", shopText("Next · amount"))
        case "needed" where draft.aQuantity.isEmpty: return ("aQuantity", shopText("Next · Pack A"))
        case "aQuantity" where draft.aPrice.isEmpty: return ("aPrice", shopText("Next · price"))
        case "aPrice" where !draft.usesSinglePack && draft.bQuantity.isEmpty: return ("bQuantity", shopText("Next · Pack B"))
        case "bQuantity" where draft.bPrice.isEmpty: return ("bPrice", shopText("Next · price"))
        default: return nil
        }
    }

    private func editingBar(field: String, scroll: ScrollViewProxy) -> some View {
        HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize, ["aQuantity", "aPrice", "bQuantity", "bPrice"].contains(field) {
                let first = field.hasPrefix("a")
                let title = tr(first ? "Pack A" : "Pack B")
                VStack(alignment: .leading, spacing: 1) {
                    // Keep the multiplier beside the pack so a full-shop cost cannot look like its unit price.
                    if let inputs = try? model.request(), let result = try? PackComparison.evaluate(inputs),
                       let choice = first ? result.offerA : result.offerB,
                       let count = choice.packsToBuy, count > 0, let cost = choice.totalCost {
                        let amount = moneyText(cost, locale: locale)
                        let multiplier = title + " × " + count.formatted()
                        ViewThatFits(in: .horizontal) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: multiplier).font(.subheadline.weight(.semibold))
                                ViewThatFits(in: .horizontal) {
                                    Text(shopFormat("%@ today", amount)).fixedSize()
                                    Text(amount).fixedSize()
                                }
                                .font(.footnote).monospacedDigit().foregroundStyle(Theme.secondary)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            Text(title).font(.subheadline.weight(.semibold))
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(multiplier + ", " + shopFormat("%@ today", amount))
                    } else {
                        Text(title).font(.subheadline.weight(.semibold))
                    }
                }
                .accessibilityElement(children: .combine)
                .frame(maxWidth: 116, alignment: .leading)
            }
            if let next = nextPackField(after: field) {
                Button {
                    scroll.scrollTo("packField." + next.id, anchor: .center)
                    // Let the lazy form mount the next row. Quantities and decimal
                    // prices share one native focus state across keyboard changes.
                    Task { @MainActor in
                        await Task.yield()
                        guard !reviewing, scene == .active, inputFocused == nil || inputFocused == field else { return }
                        inputFocused = next.id
                    }
                } label: {
                    ViewThatFits(in: .horizontal) {
                        Text(next.title).fixedSize()
                        Text(shopText("Next"))
                    }
                }
                .buttonStyle(PrimaryAction())
                .accessibilityLabel(next.title)
                .accessibilityIdentifier("comparison.next." + next.id)
            } else {
                compareButton(id: "comparison.compareWhileEditing")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 4)
        .background(Theme.canvas)
    }

    private func entry(_ label: String, text: Binding<String>, id: String, keyboard: UIKeyboardType = .numbersAndPunctuation) -> some View {
        WorkingField(label) {
            TextField(label, text: text, prompt: Text(recordsText("Not entered")).foregroundStyle(Theme.secondary))
                .textFieldStyle(WorkingInputStyle())
                .keyboardType(keyboard).focused($inputFocused, equals: id)
                .accessibilityIdentifier(id)
        }
        // iOS 17 exposes the entire Form row as the text field's activation
        // frame. Its center can sit between the caption and the editor.
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { inputFocused = id })
        .id("packField." + id)
    }

    @ViewBuilder private func unitPicker(_ label: String, selection: Binding<UnitOfMeasure>, id: String) -> some View {
        let title = tr(label)
        let picker = Picker(title, selection: selection) {
            ForEach(UnitOfMeasure.allCases, id: \.self) { unit in Text(unit.displayName).tag(unit) }
        }
        if typeSize.isAccessibilitySize {
            journalStackedMenu(title, value: selection.wrappedValue.displayName, id: id) {
                picker.pickerStyle(.inline)
            }
        } else {
            picker.frame(minHeight: 44).accessibilityIdentifier(id)
        }
    }

    private func offerSection(_ title: String, label: Binding<String>, quantity: Binding<String>, unit: Binding<UnitOfMeasure>, price: Binding<String>, conversion: Binding<ComparisonConversion?>, prefix: String) -> some View {
        Section {
            entry(tr("Usable amount in one pack"), text: quantity, id: prefix + "Quantity")
            unitPicker("Pack unit", selection: Binding(get: { unit.wrappedValue }, set: {
                model.draft.setPackUnit($0, for: prefix == "a" ? .a : .b)
            }), id: prefix + "Unit")
            let priceID = prefix + "Price"
            let priceLabel = groceryCurrencyLabel("Price for one pack (%@)", model.draft.currency)
            entry(priceLabel, text: price, id: priceID, keyboard: .decimalPad)
            PackConversionControl(packLabel: label.wrappedValue.isEmpty ? tr(title) : label.wrappedValue,
                                  sourceUnit: unit.wrappedValue, targetUnit: model.draft.unit,
                                  conversion: conversion, identifier: prefix + "Conversion")
            let nameTitle = tr("Pack name (optional)")
            DisclosureGroup(isExpanded: prefix == "a" ? $firstNameExpanded : $secondNameExpanded) {
                TextField(nameTitle, text: label, axis: .vertical)
                    .textFieldStyle(WorkingInputStyle())
                    .focused($inputFocused, equals: prefix + "Label").accessibilityIdentifier(prefix + "Label")
                    .frame(minHeight: 44)
            } label: { Text(nameTitle) }
            .disclosureGroupStyle(LabeledFormDisclosureStyle(label: nameTitle, identifier: prefix + "PackName"))
            .id("packField." + prefix + "Label")
            if let identity = priceIdentity {
                let scope = PantryDigestScope(origin: priceAccess?.scope.origin ?? identity.actorID, identity: identity)
                PackPaidPriceEditor(product: model.draft.item, currency: model.draft.currency, packLabel: label.wrappedValue, quantity: quantity,
                                    unit: unit, price: price, access: priceAccess, current: { priceIdentity == identity }, prefix: prefix,
                                    comparison: model.draft)
                    .id(scope.owner + scope.origin.uuidString + prefix + model.draft.currency.rawValue)
            }
        } header: {
            PackJournalHeading(tr(title))
        } footer: {
            if prefix == "a" {
                Text(changeText("For a deal such as 2 for $5, check what one pack costs on its own. Leave the price blank if you don’t know."))
            }
        }
    }

    private func results(_ result: CoreDomain.ComparisonResult, inputs: ComparisonRequest) -> some View {
        GeometryReader { viewport in
            VStack(spacing: 0) {
                // Keep the result's scrollable and accessibility bounds below native navigation.
                Theme.canvas.frame(height: 1).accessibilityHidden(true)
                resultList(result, inputs: inputs)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                // Reserve a real layout boundary above the floating tab bar.
                // The opaque footer continues behind it, so quantities cannot
                // be painted into the navigation region while scrolling.
                Theme.canvas.frame(height: 8)
                    .background(Theme.canvas.ignoresSafeArea(edges: .bottom))
                    .accessibilityHidden(true)
            }
            .fittingViewport(viewport.size)
        }
    }

    private func resultList(_ result: CoreDomain.ComparisonResult, inputs: ComparisonRequest) -> some View {
        let rates = ComparisonShelfRates(inputs: inputs, result: result, currency: model.draft.currency, locale: locale)
        // There are at most two offers. Keep both offers, the choices and the
        // source mounted when text reflows. Reusing cells for this short page
        // can discard the focused choice and jump ahead to the breakdown.
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        Text(verbatim: model.draft.item.isEmpty ? tr("One item") : model.draft.item)
                            .marketJournalTitle()
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityFocused($resultFocused, equals: .summary)
                        if !typeSize.isAccessibilitySize {
                            ShopPear(pose: model.savedAt == nil ? .math : .checked, size: 56, acknowledgement: saveCount)
                        }
                    }
                    if let savedAt = model.savedAt {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(recordsText("Saved calculation")).font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.action)
                            Text(savedAt, format: .dateTime.year().month(.abbreviated).day().hour().minute())
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("comparison.savedCalculation")
                    }
                    purchaseScope(result, inputs: inputs)
                    checkoutDecision(result, inputs: inputs)
                    Text(shopText("This item only · Before tax and fees"))
                        .font(.footnote.weight(.medium)).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("comparison.priceScope")
                    if model.draft.setAsidePack == nil, let verdict = rates.verdict {
                        comparisonLabel(verdict, icon: "ruler", id: "comparisonUnitDecision")
                            .font(.subheadline.weight(.semibold)).monospacedDigit()
                            .padding(.vertical, 3)
                    }
                    Divider().padding(.vertical, 2)
                    let currency = Text(comparisonCurrencyText(model.draft.currency))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    if let cap = inputs.itemCap {
                        let limit = Text(message("Item spending limit: %@", moneyText(cap, locale: locale)))
                            .font(.subheadline).monospacedDigit()
                            .accessibilityIdentifier("comparisonItemLimit")
                        ShopValuePair(spread: false) {
                            currency
                            limit
                        }
                    } else {
                        currency
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 9)
                VStack(alignment: .leading, spacing: 6) {
                    let canChoose = inputs.offerB != nil && result.offerA.totalCost != nil && result.offerB?.totalCost != nil
                        && result.offerA.packsToBuy != 0
                    costLine(inputs.offerA, result: result.offerA, pack: .a, rate: rates.first,
                             unit: result.unit, preferred: result.preferredOfferID == inputs.offerA.id, canChoose: canChoose)
                    if let offer = inputs.offerB, let second = result.offerB {
                        costLine(offer, result: second, pack: .b, rate: rates.second,
                                 unit: result.unit, preferred: result.preferredOfferID == offer.id, canChoose: canChoose)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 16).padding(.bottom, 6)
                Divider().padding(.horizontal, 16)
                if model.draft.setAsidePack?.excludes(result.offerA.offerID) != true {
                    recoveryActions(for: .a, result: result.offerA)
                }
                if let second = result.offerB, model.draft.setAsidePack?.excludes(second.offerID) != true {
                    recoveryActions(for: .b, result: second)
                }
                editRow
                Divider().padding(.horizontal, 16)
                if let second = inputs.offerB {
                    VStack(alignment: .leading, spacing: 4) {
                        setAsidePicker(inputs, second: second).disabled(model.saving)
                        ComparisonMetric(model.savedAt == nil ? tr("Pack choice not saved yet") : tr("Pack choice saved on this iPhone"),
                                         style: .footnote, id: "comparison.choiceStatus")
                    }
                    .padding(.vertical, 10).padding(.horizontal, 16)
                    Divider().padding(.horizontal, 16)
                }
                resultDetails(result, inputs: inputs)
            }
            // Keep the visible column within the scroll view even if a
            // large-text label rounds its measured width up to the next pixel.
            .frame(minWidth: 0, maxWidth: 640, alignment: .leading)
            .background(Theme.surface)
            .frame(minWidth: 0, maxWidth: .infinity)
        }
        .workingSurface()
        .accessibilityIdentifier("comparisonResultsScroll")
    }

    private func resultDetails(_ result: CoreDomain.ComparisonResult, inputs: ComparisonRequest) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                VStack(alignment: .leading, spacing: 4) {
                    ComparisonMetric(tr("Item-only comparison"), style: .headline,
                                     id: "comparison.scopeTitle", heading: true)
                    ComparisonMetric(tr("Other groceries, fees and taxes are not included. This does not establish whether the whole pickup fits your budget."),
                                     id: "comparison.scopeExplanation")
                }
                let stock = inputs.confirmedAtHome
                let stockText = stock.map { pQuantity($0.originalLiteral, unit: $0.unit, singular: $0.amount == .one, language: nil) }
                ComparisonMetric(ledgerFormat("Confirmed at home for this need: %@", stockText ?? recordsText("Not entered")),
                                 id: "comparisonConfirmedStock")
                if stock != nil, let remaining = result.offerA.amountToBuy {
                    ComparisonMetric(message("Needed after confirmed stock: %@", remainingQuantity(remaining)),
                                     id: "comparisonNeedAfterStock")
                }
                if let protected = inputs.protectedAmount {
                    ComparisonMetric(message("Protected within that total: %@ %@", protected.originalLiteral, protected.unit.comparisonLabel(for: protected.amount)))
                }
            }
            .modifier(ComparisonFactRow())
            resultSection(result.offerA, offer: inputs.offerA, fallbackName: tr("Pack A"),
                          conversion: model.draft.aConversion, preferred: model.draft.setAsidePack == nil && result.preferredOfferID == "a")
            if let offer = inputs.offerB, let second = result.offerB {
                resultSection(second, offer: offer, fallbackName: tr("Pack B"),
                              conversion: model.draft.bConversion, preferred: model.draft.setAsidePack == nil && result.preferredOfferID == "b")
            }
            VStack(alignment: .leading, spacing: 14) {
                ComparisonMetric(tr("Source: prices and usable amounts you entered. Estimates for this item only."), id: "comparisonSourceNote")
                if let date = model.savedAt {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(tr("Saved on this iPhone"), systemImage: "checkmark.circle")
                            .font(.headline).accessibilityIdentifier("savedStatus")
                        Text(date.formatted(date: .complete, time: .shortened))
                            .font(.footnote)
                    }.accessibilityElement(children: .combine).accessibilityIdentifier("comparisonSavedDetails")
                        .accessibilityFocused($resultFocused, equals: .saved)
                } else {
                    ComparisonSaveButton(title: tr(model.saving ? "Saving…" : "Save comparison"), enabled: !model.saving) {
                        saveComparison(focusAfterSave: .saved)
                    }
                }
            }
            .padding(16)
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .padding(16)
                    .foregroundStyle(Theme.error).accessibilityFocused($resultFocused, equals: .error)
            }
        }
    }

    private func purchaseScope(_ result: CoreDomain.ComparisonResult, inputs: ComparisonRequest) -> some View {
        let scope = Text(changeText("Buying one pack size"))
            .foregroundStyle(Theme.secondary)
            .accessibilityIdentifier("comparisonPackScope")
        return VStack(alignment: .leading, spacing: 4) {
            if let need = inputs.needed {
                let total = Text(message("Total need: %@ %@", need.originalLiteral, need.unit.comparisonLabel(for: need.amount)))
                ShopValuePair {
                    total
                    scope
                }
                if let stock = inputs.confirmedAtHome, stock.amount > .zero, let remaining = result.offerA.amountToBuy {
                    Text(shopFormat("Needed beyond what’s at home · %@", remainingQuantity(remaining)))
                        .foregroundStyle(Theme.action)
                }
            } else {
                scope
            }
        }
        .font(.subheadline.weight(.medium)).monospacedDigit()
    }

    private func checkoutDecision(_ result: CoreDomain.ComparisonResult, inputs: ComparisonRequest) -> some View {
        let options = TripPackOptions(inputs: inputs, result: result, exclusion: model.draft.setAsidePack)
        let usesWarning: Bool
        switch options {
        case .neither: usesWarning = false
        case .one(_, let retained):
            usesWarning = !retained.isResolved || (retained.itemHeadroom?.minorUnits ?? 0) < 0
        case .both:
            usesWarning = !result.offerA.isResolved || result.offerB?.isResolved != true ||
                (result.offerA.itemHeadroom?.minorUnits ?? 0) < 0 && (result.offerB?.itemHeadroom?.minorUnits ?? 0) < 0
        }
        let summaryInk = usesWarning ? Theme.warning : Theme.onSelection
        return VStack(alignment: .leading, spacing: 6) {
            if case .neither = options {
                comparisonLabel(shopText("Neither pack is selected for this trip."), icon: "minus.circle",
                                id: "comparisonPurchaseSummary").font(.title3.weight(.semibold))
            } else if result.offerA.packsToBuy == 0 {
                comparisonLabel(tr("No packs needed for this item."), icon: "checkmark.circle", id: "comparisonPurchaseSummary")
                    .font(.title3.weight(.semibold))
                if let cost = result.offerA.totalCost {
                    Text(message("Item cost to buy enough: %@", moneyText(cost, locale: locale)))
                        .font(.subheadline).accessibilityIdentifier("comparison.singleTotal")
                }
            } else if case .one(let offer, let retained) = options, model.draft.setAsidePack != nil {
                let name = packTitle(offer, fallback: tr(offer.id == inputs.offerA.id ? "Pack A" : "Pack B"))
                comparisonLabel(shopFormat("You chose %@", name), icon: "checkmark.circle.fill",
                                id: "comparisonDecision").font(.headline)
                if let cost = retained.totalCost {
                    let price = moneyText(cost, locale: locale)
                    Text(verbatim: shopFormat("%@ today", price))
                        .font(.title2.bold()).monospacedDigit()
                        .accessibilityLabel(message("Item cost to buy enough: %@", price))
                        .accessibilityIdentifier("comparison.singleTotal")
                } else {
                    Text(tr("Cost unresolved")).font(.title3.weight(.semibold))
                }
                if let cost = retained.totalCost, let other = (offer.id == inputs.offerA.id ? result.offerB : result.offerA)?.totalCost,
                   cost != other, let difference = try? (cost.minorUnits < other.minorUnits ? other.subtracting(cost) : cost.subtracting(other)) {
                    let otherName = tr(offer.id == inputs.offerA.id ? "Pack B" : "Pack A")
                    let amount = moneyText(difference, locale: locale)
                    Text(verbatim: cost.minorUnits < other.minorUnits
                         ? shopFormat("%@ less than %@", amount, otherName)
                         : shopFormat("%@ more than %@", amount, otherName))
                        .font(.subheadline).monospacedDigit()
                        .accessibilityIdentifier("comparison.keptDifference")
                }
                purchaseDetails(retained, unit: result.unit, color: summaryInk)
            } else if let summary = result.purchaseSummary {
                comparisonLabel(summary, icon: "equal.circle", id: "comparisonPurchaseSummary").font(.title3.weight(.semibold))
                if let cost = result.offerA.totalCost {
                    Text(message("Item cost to buy enough: %@", moneyText(cost, locale: locale)))
                        .font(.headline)
                }
                if let headroom = result.offerA.itemLimitText {
                    ComparisonMetric(headroom, style: .subheadline, id: "comparisonPurchaseHeadroom",
                                     color: summaryInk, tabular: true)
                }
            } else if inputs.offerB == nil, let cost = result.offerA.totalCost {
                comparisonLabel(message("Item cost to buy enough: %@", moneyText(cost, locale: locale)),
                                icon: "basket", id: "comparison.singleTotal").font(.title2.bold())
                purchaseDetails(result.offerA, unit: result.unit, color: summaryInk)
            } else if let id = result.preferredOfferID, let second = inputs.offerB, let b = result.offerB,
                      let aCost = result.offerA.totalCost, let bCost = b.totalCost {
                let firstWins = id == inputs.offerA.id
                let offer = firstWins ? inputs.offerA : second
                let choice = firstWins ? result.offerA : b
                let cost = firstWins ? aCost : bCost
                let otherCost = firstWins ? bCost : aCost
                let fallback = tr(firstWins ? "Pack A" : "Pack B")
                let name = offer.label.isEmpty ? packTitle(offer, fallback: fallback) : inputs.verdictName(for: offer)
                comparisonLabel(packFormat("%1$@ today · %2$@", moneyText(cost, locale: locale), name),
                                icon: "basket", id: "comparisonDecision").font(.title2.bold())
                if let difference = try? otherCost.subtracting(cost) {
                    Text(packFormat("%@ less than buying the other option.", moneyText(difference, locale: locale)))
                        .font(.subheadline).accessibilityIdentifier("comparisonCheckoutDifference")
                }
                purchaseDetails(choice, unit: result.unit, color: summaryInk)
            } else {
                Label(tr("Cost unresolved"), systemImage: "questionmark.circle").font(.title3.weight(.semibold))
                if inputs.needed == nil {
                    Text(shopText("Use Edit to enter how much you need.")).font(.subheadline)
                } else if let known = result.offerA.totalCost ?? result.offerB?.totalCost {
                    let pack = result.offerA.totalCost == nil ? tr("Pack B") : tr("Pack A")
                    Text(packFormat("%1$@ today · %2$@", moneyText(known, locale: locale), pack))
                        .font(.headline)
                }
            }
        }
        .monospacedDigit()
        .foregroundStyle(summaryInk)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(usesWarning ? Theme.warningSurface : Theme.selection, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // Use the same native, wrapping labels as the detailed breakdown. Each
    // figure keeps its own spoken label and follows the scroll view's clipping
    // when the verdict moves past the top of the visible content.
    @ViewBuilder private func purchaseDetails(_ choice: OfferResult, unit: UnitOfMeasure?, color: Color) -> some View {
        if let count = choice.wholePacksText, let amount = choice.purchasedAmount, let unit {
            let quantity = comparisonAmountText(amount, locale: locale) + " " + unit.comparisonLabel(for: amount)
            ComparisonMetric(count + " · " + quantity, style: .subheadline, id: "comparisonPurchaseCount",
                             color: color, tabular: true)
        }
        if let headroom = choice.itemLimitText {
            ComparisonMetric(headroom, style: .subheadline, id: "comparisonPurchaseHeadroom",
                             color: color, tabular: true)
        }
    }

    // On iOS 17 Label can pass its identifier to both the symbol and the
    // title. The full spoken verdict belongs to the text alone.
    private func comparisonLabel(_ title: String, icon: String, id: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: icon).accessibilityHidden(true)
            }
            Text(verbatim: title).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(id)
        }
    }

    @ViewBuilder private func recoveryActions(for pack: ComparisonPack, result: OfferResult) -> some View {
        if result.issues.contains(.priceUnknown) {
            recoveryAction(pack.priceTitle, id: pack.rawValue + "AddPrice") { missingInput = .price(pack) }
        }
        if result.issues.contains(.usableQuantityUnknown) {
            recoveryAction(pack.amountTitle, id: pack.rawValue + "AddAmount") { missingInput = .amount(pack) }
        }
        if result.issues.contains(.usableConversionUnknown) {
            let title = tr(pack == .a ? "Pack A" : "Pack B") + " · " + tr("Add ingredient conversion")
            recoveryAction(title, id: pack.rawValue + "AddConversion") { missingInput = .conversion(pack) }
        }
    }

    private func recoveryAction(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: "plus.circle")
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.vertical, 6)
        .foregroundStyle(Theme.action).accessibilityIdentifier(id)
    }

    private func setAsidePicker(_ inputs: ComparisonRequest, second: PackOffer) -> some View {
        let title = shopText("Packs for this trip")
        let keep = tr("Keep both options")
        let packA = inputs.offerA.label.isEmpty ? tr("Pack A") : tr("Pack A") + " · " + inputs.offerA.label
        let packB = second.label.isEmpty ? tr("Pack B") : tr("Pack B") + " · " + second.label
        return ComparisonSetAsideMenu(title: title, keepBoth: keep, packA: packA, packB: packB,
                                      selected: model.draft.setAsidePack, select: model.setAside)
            .frame(minHeight: 44)
    }

    private func costLine(_ offer: PackOffer, result: OfferResult, pack: ComparisonPack,
                          rate: String?, unit: UnitOfMeasure?, preferred: Bool, canChoose: Bool) -> some View {
        let fallback = tr(pack == .a ? "Pack A" : "Pack B")
        let kept = model.draft.setAsidePack == .keeping(pack)
        let marked = model.draft.setAsidePack == nil ? preferred : kept
        let title = packTitle(offer, fallback: fallback)
        let cost = result.totalCost.map { moneyText($0, locale: locale) } ?? tr("Cost unresolved")
        let excluded = model.draft.setAsidePack?.excludes(offer.id) == true
        let total = Text(verbatim: cost)
            .font(.headline).monospacedDigit()
            .foregroundStyle(excluded ? Theme.secondary : result.totalCost == nil ? Theme.warning : Theme.ink)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ShopValuePair {
                    Text(verbatim: title).fontWeight(.medium)
                    total
                }
                if excluded {
                    Label(shopText("Skipped for this trip"), systemImage: "minus.circle")
                        .font(.subheadline.weight(.semibold))
                }
                packBreakdown(offer, result: result, unit: unit)
                if let rate {
                    Text(verbatim: rate).font(.subheadline).monospacedDigit().foregroundStyle(Theme.secondary)
                }
            }
            .foregroundStyle(excluded ? Theme.secondary : Theme.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(offer.id + "CostSummary")
            if canChoose {
                Button {
                    model.setAside(kept ? nil : .keeping(pack))
                } label: {
                    HStack(spacing: 7) {
                        if !typeSize.isAccessibilitySize {
                            Image(systemName: kept ? "checkmark.circle.fill" : "circle").accessibilityHidden(true)
                        }
                        Text(verbatim: kept ? shopFormat("%@ kept · Undo", fallback) : shopFormat("Keep %@", fallback))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(Theme.action).font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(kept ? shopFormat("Undo keeping %@", fallback) : shopFormat("Keep %@", fallback))
                .accessibilityValue([title, cost].joined(separator: ", "))
                .accessibilityIdentifier("comparison.keep." + pack.rawValue)
                .disabled(model.saving)
            }
        }
        .padding(.horizontal, typeSize.isAccessibilitySize ? 0 : 12)
        .padding(.top, 9).padding(.bottom, canChoose ? 0 : 9)
        .background {
            if !typeSize.isAccessibilitySize {
                let panel = RoundedRectangle(cornerRadius: 15, style: .continuous)
                panel.fill(marked ? Theme.selection.opacity(0.28) : Theme.canvas)
                    .overlay { panel.strokeBorder(marked ? Theme.action : Theme.divider, lineWidth: marked ? 1.5 : 1) }
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder private func packBreakdown(_ offer: PackOffer, result: OfferResult, unit: UnitOfMeasure?) -> some View {
        let surplus = result.leftover.flatMap { amount in
            unit.map { message("Left over: %@ %@", comparisonAmountText(amount, locale: locale), $0.comparisonLabel(for: amount)) }
        }
        if let packs = result.packsToBuy, packs > 0, let price = offer.price {
            let calculation = WholePackCalculation(count: packs, price: price)
            if let surplus {
                let remainder = Text(surplus).font(.subheadline).monospacedDigit()
                ShopValuePair {
                    calculation
                    remainder
                }
            } else {
                calculation
            }
        } else {
            if let count = result.wholePacksText, result.packsToBuy != 0 {
                Text(count).font(.subheadline).monospacedDigit()
            }
            if let surplus { Text(surplus).font(.subheadline).monospacedDigit() }
        }
    }

    private func packTitle(_ offer: PackOffer, fallback: String) -> String {
        let title = offer.label.isEmpty ? fallback : fallback + " · " + offer.label
        guard let size = offer.usableQuantity else { return title }
        return title + " · " + size.originalLiteral + " " + size.unit.comparisonLabel(for: size.amount)
    }

    private func remainingQuantity(_ amount: Rational) -> String {
        let (whole, remainder) = amount.numerator.quotientAndRemainder(dividingBy: amount.denominator)
        if amount.denominator > 16 { return comparisonAmountText(amount, locale: locale) + " " + model.draft.unit.comparisonLabel(for: amount) }
        let text = whole > 0 && remainder > 0 ? "\(whole) \(remainder)/\(amount.denominator)" : amountText(amount)
        return pQuantity(text, unit: model.draft.unit, singular: amount == .one, language: nil)
    }

    private func resultSection(_ result: OfferResult, offer: PackOffer, fallbackName: String,
                               conversion: ComparisonConversion?, preferred: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ComparisonMetric(offer.label.isEmpty ? fallbackName : offer.label, style: .headline,
                                 id: result.offerID + "Header", heading: true)
                if let cost = result.totalCost {
                    Text(moneyText(cost)).font(.largeTitle.bold()).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(message("Item cost to buy enough: %@", moneyText(cost)))
                        .accessibilityIdentifier(result.offerID + "Total")
                } else {
                    Label(tr("Cost unresolved"), systemImage: "questionmark.circle")
                        .font(.title2.bold()).foregroundStyle(Theme.warning)
                }
                if preferred {
                    HStack(alignment: .top, spacing: 6) {
                        if !typeSize.isAccessibilitySize {
                            Image(systemName: "checkmark.circle.fill").accessibilityHidden(true)
                        }
                        ComparisonMetric(tr("Lower cost to buy enough for this item"),
                                         style: .headline, color: Theme.onSelection)
                    }
                    .font(.headline).foregroundStyle(Theme.onSelection)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 12)
            .background(preferred ? Theme.selection : Theme.canvas)
            offerFacts(result, offer: offer, conversion: conversion)
        }
    }

    private func offerFacts(_ result: OfferResult, offer: PackOffer, conversion: ComparisonConversion?) -> some View {
        Group {
            let amount = offer.usableQuantity.map { "\($0.originalLiteral) \($0.unit.comparisonLabel(for: $0.amount))" }
            ComparisonMetric(tr("Usable amount in one pack") + ": " + (amount ?? recordsText("Not entered")),
                             id: result.offerID + "PackQuantity")
            ComparisonMetric(groceryCurrencyLabel("Price for one pack (%@)", model.draft.currency) + ": " + (offer.price.map(moneyText) ?? recordsText("Not entered")),
                             id: result.offerID + "PackPrice")
            if let conversion {
                ComparisonMetric(conversion.readableText(), id: result.offerID + "ConversionBasis")
            }
            if let packs = result.wholePacksText { ComparisonMetric(packs, id: result.offerID + "Packs") }
            if let purchased = result.purchasedText(in: model.draft.unit) { ComparisonMetric(purchased) }
            if let shortage = result.shortageText(in: model.draft.unit) { ComparisonMetric(shortage, style: .headline) }
            if let leftover = result.leftoverText(in: model.draft.unit) { ComparisonMetric(leftover) }
            if let limitText = result.itemLimitText {
                ComparisonMetric(limitText, style: .headline, id: result.offerID + "ItemLimit")
            }
            if let ceiling = result.unitCeilingText { ComparisonMetric(ceiling) }
            ForEach(result.issues, id: \.self) { issue in
                Label(issue.explanation, systemImage: "questionmark.circle")
                    .foregroundStyle(Theme.warning)
                    .accessibilityIdentifier(result.offerID + "Issue_" + issue.rawValue)
            }
        }
        .modifier(ComparisonFactRow())
    }

    private func errorRow(_ text: String) -> some View {
        Section { Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.error).accessibilityFocused($resultFocused, equals: .error) }
    }
}

private struct ComparisonFactRow: ViewModifier {
    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 14)
            .overlay(alignment: .bottom) { Divider() }
            .padding(.horizontal, 16)
    }
}

/// Shared by the independent calculator and a list item's checkout review.
struct PackJournalHeading: View {
    let title: String
    @Environment(\.dynamicTypeSize) private var typeSize

    init(_ title: String) { self.title = title }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: "shippingbox")
                    .font(.subheadline.weight(.medium)).foregroundStyle(Theme.action)
                    .accessibilityHidden(true)
            }
            Text(verbatim: title).marketJournalTitle(.title3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .textCase(nil)
    }
}

private extension ComparisonPack {
    var priceTitle: String { tr(self == .a ? "Add Pack A price" : "Add Pack B price") }
    var amountTitle: String { tr(self == .a ? "Enter Pack A usable amount" : "Enter Pack B usable amount") }
}

/// A pack count is a whole number even when the ingredient need is fractional.
struct WholePackCalculation: View {
    let count: Int64
    let price: Money
    var total: Money? = nil
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: "shippingbox").accessibilityHidden(true)
            }
            let equation = tripFormat(count == 1 ? "%lld pack × %@" : "%lld packs × %@", count, moneyText(price, locale: locale))
            Text(total.map { packFormat("%1$@ = %2$@", equation, moneyText($0, locale: locale)) } ?? equation)
                .monospacedDigit()
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(Theme.action)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct MissingPackAmountEditor: View {
    let pack: ComparisonPack
    @State var unit: UnitOfMeasure
    let update: (String, UnitOfMeasure) -> Void
    @State private var literal = ""
    @State private var invalid = false
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            WorkingForm {
                Section {
                    WorkingField(tr("Usable amount in one pack")) {
                        TextField(tr("Usable amount in one pack"), text: $literal, prompt: Text(verbatim: ""))
                            .textFieldStyle(WorkingInputStyle())
                            .keyboardType(.numbersAndPunctuation).focused($focused)
                            .accessibilityIdentifier(pack.rawValue + "Quantity")
                    }
                    Picker(tr("Pack unit"), selection: $unit) {
                        ForEach(UnitOfMeasure.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .accessibilityIdentifier(pack.rawValue + "Unit")
                    if invalid {
                        Label(tr("Enter the amount as a number or fraction, such as 3 or 1/2."),
                              systemImage: "exclamationmark.circle")
                            .foregroundStyle(Theme.warning)
                    }
                    Button(tr("Update comparison")) {
                        guard (try? ComparisonModel.quantity(literal, unit)) != nil else { invalid = true; return }
                        update(literal, unit)
                        dismiss()
                    }
                    .buttonStyle(PrimaryAction()).accessibilityIdentifier("comparison.updateAmount")
                }
            }
            .navigationTitle(pack.amountTitle).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } } }
            .keyboardDoneAction(visible: focused, title: tr("Done"), identifier: "comparison.done." + pack.rawValue + "Quantity") {
                focused = false
            }
            .onAppear { focused = true }
        }
    }
}

private struct MissingPackPriceEditor: View {
    let target: ComparisonPack
    let currency: Currency
    let update: (String) -> Void
    @State private var literal = ""
    @State private var invalid = false
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            WorkingForm {
                Section {
                    WorkingField(groceryCurrencyLabel("Price for one pack (%@)", currency)) {
                        TextField(groceryCurrencyLabel("Price for one pack (%@)", currency), text: $literal, prompt: Text(verbatim: ""))
                            .textFieldStyle(WorkingInputStyle())
                            .keyboardType(.decimalPad).focused($focused)
                            .accessibilityIdentifier(target.rawValue + "Price")
                    }
                    if invalid {
                        Label(groceryCurrencyLabel("Enter a price in %@ with up to two decimal places.", currency), systemImage: "exclamationmark.circle")
                            .foregroundStyle(Theme.warning)
                    }
                    Button(tr("Update comparison")) {
                        guard (try? ComparisonModel.money(literal, currency: currency)) != nil else { invalid = true; return }
                        update(literal)
                        dismiss()
                    }
                    .buttonStyle(PrimaryAction()).accessibilityIdentifier("comparison.updatePrice")
                }
            }
            .navigationTitle(target.priceTitle).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } }
            }
            .keyboardDoneAction(visible: focused, title: tr("Done"), identifier: "comparison.done." + target.rawValue + "Price") {
                focused = false
            }
            .onAppear { focused = true }
        }
    }
}

struct PackConversionControl: View {
    let packLabel: String
    let sourceUnit: UnitOfMeasure
    let targetUnit: UnitOfMeasure
    @Binding var conversion: ComparisonConversion?
    let identifier: String
    @State private var editing = false

    var body: some View {
        if sourceUnit.dimension != targetUnit.dimension {
            if let conversion {
                Text(conversion.readableText()).font(.subheadline)
            }
            Button { editing = true } label: {
                Label(conversion == nil ? tr("Add ingredient conversion") : tr("Edit ingredient conversion"),
                      systemImage: "arrow.left.arrow.right")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier(identifier)
            .sheet(isPresented: $editing) {
                PackConversionEditor(packLabel: packLabel, sourceUnit: sourceUnit, targetUnit: targetUnit,
                                     conversion: $conversion)
            }
        }
    }
}

private struct PackConversionEditor: View {
    let packLabel: String
    @Binding var conversion: ComparisonConversion?
    @State private var draft: ComparisonConversion
    @State private var showError = false
    @FocusState private var focusedField: String?
    @Environment(\.dismiss) private var dismiss

    init(packLabel: String, sourceUnit: UnitOfMeasure, targetUnit: UnitOfMeasure,
         conversion: Binding<ComparisonConversion?>) {
        self.packLabel = packLabel
        _conversion = conversion
        _draft = State(initialValue: conversion.wrappedValue ?? ComparisonConversion(
            sourceLiteral: "", targetLiteral: "", sourceUnit: sourceUnit, targetUnit: targetUnit))
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                conversionForm
                    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                        // Give the next amount room above the keyboard and its Done bar on compact screens.
                        if let focusedField { scroll.scrollTo(focusedField, anchor: .top) }
                    }
            }
        }
    }

    private var conversionForm: some View {
        WorkingForm {
            Section {
                Text(tr("Enter two equivalent amounts for this food from the package label, a recipe, or your own measurement."))
                    .foregroundStyle(Theme.secondary)
                amountField(unit: draft.sourceUnit, text: $draft.sourceLiteral, id: "conversion.source")
                amountField(unit: draft.targetUnit, text: $draft.targetLiteral, id: "conversion.target")
                workingTextField(tr("Label or measurement note (optional)"), text: $draft.sourceNote, axis: .vertical)
                    .focused($focusedField, equals: "conversion.note")
                    .accessibilityIdentifier("conversion.note")
                    .id("conversion.note")
            } header: { Text(verbatim: packLabel) }
            Section {
                if showError {
                    Text(tr("Enter two positive amounts. Use a decimal or fraction and keep the source note brief."))
                        .foregroundStyle(Theme.warning)
                }
                Button(tr("Confirm conversion")) {
                    guard (try? draft.unitBasis()) != nil else { showError = true; return }
                    conversion = draft
                    dismiss()
                }.buttonStyle(PrimaryAction()).accessibilityIdentifier("conversion.confirm")
                if conversion != nil {
                    Button(tr("Remove conversion"), role: .destructive) { conversion = nil; dismiss() }
                        .accessibilityIdentifier("conversion.remove")
                }
            }
        }
        .workingSurface()
        .navigationTitle(tr("Ingredient conversion"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(tr("Cancel")) { dismiss() }.accessibilityIdentifier("conversion.cancel")
            }
        }
        .keyboardDoneAction(visible: focusedField != nil, title: tr("Done"), identifier: "conversion.done") {
            focusedField = nil
        }
    }

    private func amountField(unit: UnitOfMeasure, text: Binding<String>, id: String) -> some View {
        let label = message("Amount in %@", unit.displayName)
        return VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.subheadline).foregroundStyle(Theme.secondary)
            workingTextField(label, text: text)
                .keyboardType(.numbersAndPunctuation)
                .focused($focusedField, equals: id)
                .accessibilityLabel(label).accessibilityIdentifier(id)
                .frame(minHeight: 44)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { focusedField = id })
        .id(id)
    }
}

extension ComparisonIssue {
    var explanation: String {
        switch self {
        case .neededQuantityUnknown: return tr("How much do you need? Enter the total amount to compare enough food.")
        case .atHomeConversionUnknown: return tr("Confirm how the available stock converts to the needed unit.")
        case .protectedConversionUnknown: return tr("Confirm the unit for protected portions.")
        case .usableQuantityUnknown: return tr("How much usable food is in one pack? Leave this unresolved until you know.")
        case .usableConversionUnknown: return tr("Edit this pack to add a conversion from its label or a measurement. Until then, the number of packs to buy is unknown.")
        case .noUsableYield: return tr("This pack has no usable food for the need. Choose another pack or correct its usable amount.")
        case .priceUnknown: return tr("What is the price for one pack? The cost stays unknown until you enter it.")
        }
    }
}

/// A platform text label can remeasure a multiline result while the system changes
/// the preferred content size, including while the results list is scrolled.
private struct ComparisonMetric: UIViewRepresentable {
    let text: String
    let style: UIFont.TextStyle
    let id: String?
    let heading: Bool
    let color: Color
    let tabular: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    init(_ text: String, style: UIFont.TextStyle = .body, id: String? = nil, heading: Bool = false,
         color: Color = Theme.ink, tabular: Bool = false) {
        self.text = text
        self.style = style
        self.id = id
        self.heading = heading
        self.color = color
        self.tabular = tabular
    }

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        label.lineBreakMode = .byWordWrapping
        label.isAccessibilityElement = true
        label.isOpaque = false
        label.backgroundColor = .clear
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        label.text = text
        label.textColor = UIColor(color)
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        let font = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
        if tabular {
            let features: [[UIFontDescriptor.FeatureKey: Int]] = [
                [.type: kNumberSpacingType, .selector: kMonospacedNumbersSelector]
            ]
            label.font = UIFont(descriptor: font.fontDescriptor.addingAttributes([.featureSettings: features]), size: 0)
        } else {
            label.font = font
        }
        label.accessibilityIdentifier = id
        label.accessibilityTraits = heading ? [.header, .staticText] : .staticText
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        guard width > 0 else { return .zero }
        let measured = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(measured.height))
    }
}

/// The result above this menu can grow several screens tall when text size changes.
private struct ComparisonSetAsideMenu: UIViewRepresentable {
    let title: String
    let keepBoth: String
    let packA: String
    let packB: String
    let selected: ComparisonExclusion?
    let select: (ComparisonExclusion?) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.contentHorizontalAlignment = .fill
        button.showsMenuAsPrimaryAction = true
        button.accessibilityIdentifier = "comparison.setAsidePack"
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        let value = switch selected {
        case .a: packB
        case .b: packA
        case .both: shopText("Neither pack")
        case nil: keepBoth
        }
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        configuration.subtitle = value
        configuration.titleLineBreakMode = .byWordWrapping
        configuration.subtitleLineBreakMode = .byWordWrapping
        configuration.titleAlignment = .leading
        configuration.titlePadding = 4
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 4, bottom: 2, trailing: 4)
        configuration.image = UIImage(systemName: "chevron.up.chevron.down")
        configuration.imagePlacement = .trailing
        configuration.imagePadding = 8
        configuration.preferredSymbolConfigurationForImage = .init(textStyle: .body, scale: .small)
        configuration.baseForegroundColor = UIColor(Theme.action)
        configuration.titleTextAttributesTransformer = attributes(for: .subheadline, color: Theme.secondary, traits: traits)
        configuration.subtitleTextAttributesTransformer = attributes(for: .body, color: Theme.action, traits: traits)
        button.configuration = configuration
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.subtitleLabel?.adjustsFontForContentSizeCategory = true
        button.accessibilityLabel = title
        button.accessibilityValue = value
        button.menu = UIMenu(children: [choice(keepBoth, pack: nil), choice(packA, pack: .keeping(.a)),
                                        choice(packB, pack: .keeping(.b)), choice(shopText("Neither pack"), pack: .both)])
    }

    private func attributes(for style: UIFont.TextStyle, color: Color,
                            traits: UITraitCollection) -> UIConfigurationTextAttributesTransformer {
        UIConfigurationTextAttributesTransformer { incoming in
            var result = incoming
            result.font = .preferredFont(forTextStyle: style, compatibleWith: traits)
            result.foregroundColor = UIColor(color)
            return result
        }
    }

    private func choice(_ label: String, pack: ComparisonExclusion?) -> UIAction {
        UIAction(title: label, state: selected == pack ? .on : .off) { _ in select(pack) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        guard width > 0 else { return .zero }
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: max(44, ceil(size.height)))
    }
}

/// Keep the title, hit target and VoiceOver button in the same native control as its font scales.
private struct ComparisonSaveButton: UIViewRepresentable {
    let title: String
    let enabled: Bool
    let save: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    final class Coordinator {
        var action: (() -> Void)?
        @objc func activate() { action?() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.lineBreakMode = .byWordWrapping
        button.titleLabel?.textAlignment = .center
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.layer.cornerRadius = 14
        button.accessibilityIdentifier = "saveComparison"
        button.addTarget(context.coordinator, action: #selector(Coordinator.activate), for: .primaryActionTriggered)
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.action = save
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        button.titleLabel?.font = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traits)
        button.setTitle(title, for: .normal)
        button.backgroundColor = UIColor(Theme.action)
        button.setTitleColor(UIColor(Theme.onAction), for: .normal)
        button.isEnabled = enabled
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let height = uiView.titleLabel?.sizeThatFits(CGSize(width: max(1, width - 24), height: .greatestFiniteMagnitude)).height ?? 0
        return CGSize(width: width, height: max(52, ceil(height) + 16))
    }
}

private struct PackPaidPriceEditor: View {
    let product: String
    let currency: Currency
    let packLabel: String
    @Binding var quantity: String
    @Binding var unit: UnitOfMeasure
    @Binding var price: String
    let access: PantryDigestAccess?
    let current: @MainActor () -> Bool
    let prefix: String
    let comparison: ComparisonDraft
    @EnvironmentObject private var pickup: PickupModel
    @State private var model: PantryModel?
    @State private var expanded = false
    @State private var scan = false
    @State private var printed: (line: PriceImageLine, proposal: ReviewedShelfImage.Proposal)?
    @State private var comparePrinted = false
    @State private var store = ""
    @State private var variant = ""
    @State private var conditions = ""
    @State private var tax: PrivatePriceEvidence.TaxTreatment?
    @State private var seenAt = Date()

    var body: some View {
        DisclosureGroup(pantryText("Compare with my last purchase"), isExpanded: $expanded) {
            if expanded, current() {
                Button(pantryText("Read a shelf label")) { scan = true }
                    .accessibilityIdentifier(prefix + ".shelfScan")
                if let printed {
                    Text(verbatim: printed.line.effectiveWording)
                    Text(groceryCurrencyLabel("Check the price in %@ and the usable amount for one pack against this label.", currency))
                    let proposal = printed.proposal
                    if let scannedOffer {
                        Toggle(pantryFormat("Compare the printed offer in %@", scannedOffer.currency),
                               isOn: $comparePrinted)
                    }
                    if proposal.currencyCode == currency.rawValue || proposal.currencyUnspecified,
                       proposal.priceBasis == .bundle, (proposal.packages ?? 1) == 1,
                       let cents = proposal.amountMinor, let size = proposal.packageSize {
                        Button(groceryCurrencyLabel("Use this %@ price and printed amount for one usable pack", currency)) {
                            price = NSDecimalNumber(decimal: Decimal(cents) / 100).stringValue
                            quantity = size.amount.description
                            unit = size.unit
                            conditions = proposal.conditions ?? ""
                            comparePrinted = false
                        }
                    }
                }
                TextField(pantryText("Brand or variant"), text: $variant)
                    .accessibilityIdentifier(prefix + ".paidVariant")
                TextField(pantryText("Store"), text: $store)
                TextField(pantryText("Promotion or membership conditions"), text: $conditions)
                ShelfTaxPicker(tax: $tax)
                if let model, access?.authorized() == true {
                    if comparePrinted, let printed, let scannedOffer, let state = pickup.pantrySnapshot?.state,
                       let pack = PackCostChange.Pack.shelf(printed.line, offer: scannedOffer, comparePrinted: comparePrinted,
                                                           store: store, date: seenAt) {
                        PackCostChangeLink(model: model, items: [pack], expected: state, comparison: comparison,
                                           scannedPack: prefix == "a" ? .a : .b)
                    }
                    ShelfPaidPriceView(model: model, offer: comparePrinted ? scannedOffer ?? offer : offer, asOf: seenAt, store: store,
                                       isUnitLabel: comparePrinted && printed?.proposal.priceBasis == .unit)
                        .id(pickup.pantrySnapshot?.state.revision)
                } else {
                    Text(pantryText("No comparable paid price"))
                }
            }
        }
        .disclosureGroupStyle(LabeledFormDisclosureStyle(label: pantryText("Compare with my last purchase"),
                                                         identifier: prefix + ".paidHistory"))
        .task(id: expanded) {
            guard expanded, current(), access?.authorized() == true else { model = nil; return }
            model = pickup.makePantryModel()
            seenAt = Date()
        }
        .onChange(of: product) { _, _ in resetMatch() }
        .onChange(of: packLabel) { _, _ in resetMatch() }
        .sheet(isPresented: $scan) {
            NavigationStack {
                PriceImageReview(purpose: .shelf, currency: currency, authorized: { current() }, acceptShelf: { line in
                    guard current() else { return }
                    let proposal = ReviewedShelfImage.propose(line.effectiveWording)
                    printed = (line, proposal)
                    comparePrinted = false
                    conditions = proposal.conditions ?? ""
                })
            }
        }
        .privacySensitive()
    }

    private var offer: ShelfPriceOffer {
        let size = try? ComparisonModel.quantity(quantity, unit)
        return ShelfPriceOffer(product: product, variant: variant, pack: size.map { .init(perPackage: $0) },
                               amountMinor: (try? ComparisonModel.money(price, currency: currency))?.minorUnits,
                               currency: currency.rawValue, eligibility: conditions, tax: tax, basis: .usable)
    }
    private var scannedOffer: ShelfPriceOffer? {
        guard let printed else { return nil }
        let proposal = printed.proposal
        // A bare dollar sign can use the selected currency only when the shopper
        // confirms the labeled offer or copies it into this comparison.
        let code = proposal.currencyCode ?? (proposal.currencyUnspecified ? currency.rawValue : nil)
        guard let cents = proposal.amountMinor, let code, proposal.priceBasis != .unknown,
              let size = proposal.rateQuantity ?? proposal.packageSize else { return nil }
        let bundle = PrivatePriceEvidence.Pack(count: proposal.priceBasis == .unit ? 1 : proposal.packages ?? 1, perPackage: size)
        return ShelfPriceOffer(product: product, variant: variant, pack: bundle, amountMinor: cents,
                               currency: code, eligibility: conditions, tax: tax)
    }
    private func resetMatch() {
        printed = nil; comparePrinted = false; variant = ""; conditions = ""; tax = nil
    }
}
