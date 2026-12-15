import SwiftUI
import CoreDomain

struct StructuredCaptureField: Hashable {
    enum Control: Hashable { case name, amount, packCount, amountPerPack, purpose, destination, exclusions }
    let lineID: UUID
    let control: Control
}

@MainActor struct StructuredCaptureReviewView: View {
    static let originalAnchor = "capture.structured.original"

    enum Context {
        case list, request, recipe

        var copy: (destination: String, action: String, changed: String, mismatch: String, next: String) {
            switch self {
            case .list:
                return (
                    "Destination wording does not change where this list goes. Choose the displayed list explicitly, or cancel and open the intended list.",
                    "Continue to list review",
                    "This workspace changed. Close capture and review the current list.",
                    "Confirm the displayed destination for every item, or cancel and choose another list.",
                    "The next screen reviews duplicates before adding the reviewed list. Capture does not verify a price, receipt, food safety or arrival."
                )
            case .request:
                return (
                    "Destination wording does not change where this request goes. Confirm the displayed household destination, or cancel and open the intended household.",
                    "Continue to request review",
                    "This household or request changed. Close capture and review the current request.",
                    "Confirm the displayed request destination, or cancel and choose the intended household.",
                    "The next screen previews your own request before sending. Only the shopper can change the basket; capture does not verify price, food safety or arrival."
                )
            case .recipe:
                return (
                    "These ingredients belong to this recipe. Confirm the displayed recipe destination before continuing.",
                    "Review recipe draft",
                    "This workspace changed. Close capture and open the current recipe review.",
                    "Confirm this recipe as the destination for every ingredient before continuing.",
                    "The next screen previews the editable recipe. Saving it leaves this pickup unchanged."
                )
            }
        }
    }

    @Binding var lines: [CaptureLineDraft]
    @ObservedObject var corrections: CaptureCorrectionsModel
    let correctionScope: CaptureCorrectionScope?
    let fieldFocus: FocusState<StructuredCaptureField?>.Binding
    var naturalBatch: Binding<NaturalCaptureBatch?> = .constant(nil)
    var currentPickupID: UUID? = nil
    var availablePickups: [CapturePickup] = []
    var authorizePickup: (CapturePickup) -> Bool = { _ in false }
    let scroll: ScrollViewProxy
    let destination: String
    let source: CaptureSource
    let context: Context
    let originalText: String
    let imageData: Data?
    let authorize: () -> Bool
    let onBack: () -> Void
    let onContinue: ([CaptureImportLine]) -> Void
    @State private var validationMessage: String?
    @State private var spellingWorking = false
    @State private var confirmDisable = false
    @State private var requestedDisableScope: CaptureCorrectionScope?
    private enum ReviewTarget: Hashable { case pickup, line(UUID) }
    @AccessibilityFocusState private var reviewFocus: ReviewTarget?

    private var liveSpellingScope: CaptureCorrectionScope? {
        guard authorize(), let correctionScope, corrections.scope == correctionScope else { return nil }
        return correctionScope
    }

    var body: some View {
        let copy = context.copy
        Section {
            Text(originalText).textSelection(.enabled)
                .modifier(MarketJournalPaper(verticalInset: 10))
                .id(Self.originalAnchor)
                .accessibilityIdentifier(Self.originalAnchor)
            if let imageData, let image = UIImage(data: imageData) {
                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 240)
                    .accessibilityLabel(captureText("Selected source photo"))
            }
            if naturalBatch.wrappedValue == nil {
                Text(captureText("Actual destination") + ": " + destination).font(.headline)
                Text(captureText(copy.destination)).font(.subheadline).foregroundStyle(Theme.secondary)
            }
        } header: {
            HistoryHeading(captureText("Original wording and source"), symbol: "doc.text")
        }
        pickupSection
        ForEach(Array(lines.enumerated()), id: \.element.id) { index, snapshot in
            let placeholder = CaptureLineDraft(id: snapshot.id, proposedLineID: snapshot.proposedLineID,
                originalText: "", originalName: "", name: "")
            let line = captureDraftBinding(placeholder, in: $lines)
            Section {
                let editor = CaptureStructuredRow(line: line, corrections: corrections, fieldFocus: fieldFocus,
                    destination: destination, source: source, batchReview: naturalBatch.wrappedValue != nil,
                    authorizeSpelling: { liveSpellingScope != nil && !spellingWorking && !corrections.failed }) { original, replacement in
                        changeSpellings { await corrections.remember(original: original, replacement: replacement) }
                    }
                if naturalBatch.wrappedValue != nil {
                    DisclosureGroup {
                        editor
                    } label: {
                        naturalSummary(snapshot)
                    }
                    .accessibilityHint(captureText("Edit or skip this item."))
                    .accessibilityIdentifier("capture.naturalRow")
                    .id(ReviewTarget.line(snapshot.id))
                    .accessibilityFocused($reviewFocus, equals: .line(snapshot.id))
                } else {
                    HistoryHeading(itemPosition(index), symbol: snapshot.skip ? "minus.circle" : snapshot.confirmed ? "checkmark.circle" : "pencil.circle")
                        .id(ReviewTarget.line(snapshot.id))
                        .accessibilityFocused($reviewFocus, equals: .line(snapshot.id))
                    editor
                }
            }
        }
        if let scope = liveSpellingScope {
            Section {
                Toggle(captureText("Remember product spellings on this device"), isOn: Binding(get: { corrections.snapshot.enabled }, set: { value in
                    guard liveSpellingScope == scope, !spellingWorking else { return }
                    if value { changeSpellings { await corrections.setEnabled(true) } }
                    else { requestedDisableScope = scope; confirmDisable = true }
                })).disabled(spellingWorking || corrections.failed).accessibilityIdentifier("capture.spelling.enabled")
                Text(captureText("Only spellings you explicitly remember are saved for this profile and language. Turning this off deletes them. Previous records never change."))
                    .font(.footnote)
                if corrections.snapshot.enabled && !corrections.failed {
                    ForEach(corrections.snapshot.entries) { entry in
                        HStack {
                            Text(entry.original + " → " + entry.replacement)
                            Spacer()
                            Button(captureText("Forget spelling"), role: .destructive) {
                                changeSpellings { await corrections.forget(entry.id) }
                            }.frame(minHeight: 44).disabled(spellingWorking)
                                .accessibilityLabel(CorrectionSettingsOutcome.forgetLabel(entry))
                        }
                    }
                }
                if corrections.failed {
                    let message = switch context {
                    case .recipe: captureText("Spelling memory is unavailable. Your reviewed ingredients are still usable.")
                    case .request: captureText("Spelling memory is unavailable. You can still review this request.")
                    case .list: captureText("Spelling memory is unavailable. Your reviewed list is still usable.")
                    }
                    Text(message)
                    Button(captureText("Turn off and delete these spellings"), role: .destructive) {
                        requestedDisableScope = scope
                        confirmDisable = true
                    }.disabled(spellingWorking).accessibilityIdentifier("capture.spelling.deleteUnreadable")
                }
            } header: {
                HistoryHeading(captureText("Optional spelling memory"), symbol: "textformat.abc")
            }
            .alert(captureText("Turn off spelling memory?"), isPresented: $confirmDisable) {
                Button(captureText("Turn off and delete these spellings"), role: .destructive) {
                    guard requestedDisableScope == scope, liveSpellingScope == scope else { return }
                    requestedDisableScope = nil
                    changeSpellings { await corrections.setEnabled(false) }
                }.accessibilityIdentifier("capture.spelling.confirmDisable")
                Button(captureText("Cancel"), role: .cancel) { requestedDisableScope = nil }
                    .accessibilityIdentifier("capture.spelling.cancelDisable")
            } message: {
                Text(captureText(context == .request ? "This deletes remembered spellings for this household profile and language." :
                    "This deletes remembered spellings for this private workspace and selected language. Other languages and previously saved records stay as they are."))
            }
        }
        reviewShortcut
        Section {
            if let validationMessage {
                Text(captureText(validationMessage)).foregroundStyle(Theme.error).accessibilityIdentifier("capture.structured.error")
            }
            Button(captureText(copy.action)) {
                guard authorize() else { validationMessage = copy.changed; return }
                do {
                    let reviewed: [CaptureImportLine]
                    if let batch = naturalBatch.wrappedValue {
                        guard let pickup = batch.pickup, authorizePickup(pickup) else {
                            validationMessage = "Choose an available pickup before continuing."
                            return
                        }
                        reviewed = try batch.reviewed(lines, availablePickups: availablePickups)
                    } else {
                        reviewed = try lines.compactMap { try $0.reviewed(expectedDestination: destination) }
                    }
                    guard !reviewed.isEmpty else { throw StructuredCaptureFailure.reviewRequired }
                    if context == .request, reviewed.count != 1 {
                        validationMessage = "Keep exactly one reviewed item for this request. Skip other lines or cancel; nothing has been sent."
                        return
                    }
                    fieldFocus.wrappedValue = nil
                    onContinue(reviewed)
                } catch StructuredCaptureFailure.destinationMismatch {
                    validationMessage = copy.mismatch
                } catch {
                    validationMessage = "Review each item. Use a positive amount or leave it explicitly unknown; pack counts must be whole numbers."
                }
            }
            .buttonStyle(PrimaryAction(journal: true))
            .disabled(!authorize() || lines.isEmpty || !lines.contains(where: { !$0.skip }) || !reviewComplete)
            .accessibilityIdentifier("capture.continue")
            Button(captureText("Back to captured words")) { fieldFocus.wrappedValue = nil; onBack() }
            Text(captureText(copy.next))
                .font(.footnote)
        }
        .onChange(of: liveSpellingScope) { _, _ in
            requestedDisableScope = nil
            confirmDisable = false
        }
    }

    private var reviewComplete: Bool {
        if let batch = naturalBatch.wrappedValue {
            return batch.pickup != nil && lines.allSatisfy { $0.skip || !$0.needsNaturalClarification || $0.confirmed }
        }
        return lines.allSatisfy { $0.skip || $0.confirmed }
    }

    private func itemPosition(_ index: Int) -> String {
        String(format: captureText("Item %@ of %@"), (index + 1).formatted(), lines.count.formatted())
    }

    // Link to the blocking decision without changing a field, expanding a row or confirming it.
    @ViewBuilder private var reviewShortcut: some View {
        if lines.allSatisfy(\.skip) {
            Text(captureText("Keep at least one item to continue.")).foregroundStyle(Theme.warning)
        } else if !reviewComplete {
            if let batch = naturalBatch.wrappedValue, batch.pickup == nil {
                shortcut(captureText("Choose a pickup"), detail: captureText("Pickup for all items"), target: .pickup)
            } else if let index = lines.firstIndex(where: {
                !$0.skip && !$0.confirmed && (naturalBatch.wrappedValue == nil || $0.needsNaturalClarification)
            }) {
                shortcut(captureText("Find the next item to check"), detail: itemPosition(index), target: .line(lines[index].id))
            }
        }
    }

    private func shortcut(_ title: String, detail: String, target: ReviewTarget) -> some View {
        Button {
            guard authorize() else { return }
            fieldFocus.wrappedValue = nil
            scroll.scrollTo(target, anchor: .top)
            reviewFocus = target
        } label: {
            HistoryPanel(title, detail: detail, pose: .search, tint: DinnerTint.honey, accessory: "arrow.up")
        }
        .buttonStyle(DinnerPress())
        .listRowInsets(EdgeInsets())
        .accessibilityIdentifier("capture.findUnchecked")
    }

    @ViewBuilder private var pickupSection: some View {
        if let batch = naturalBatch.wrappedValue {
            let pickupTitles = Dictionary(grouping: availablePickups, by: \.title)
            Section {
                if let timing = batch.timing {
                    Text(captureText("Timing in your wording") + ": " + timing)
                }
                ForEach(Array(Set(lines.filter { $0.warnings.contains(.destination) }.map(\.destination))).sorted(), id: \.self) { wording in
                    Text(captureText("Destination wording") + ": " + wording)
                }
                Picker(captureText("Pickup for all items"), selection: Binding(get: { batch.pickup }, set: { pickup in
                    naturalBatch.wrappedValue?.pickup = pickup
                    validationMessage = nil
                })) {
                    Text(captureText("Choose a pickup")).tag(nil as CapturePickup?)
                    ForEach(Array(availablePickups.enumerated()), id: \.element.id) { index, pickup in
                        let duplicate = (pickupTitles[pickup.title]?.count ?? 0) > 1
                        let name = pickup.title + (duplicate ? " (#" + String(index + 1) + ")" : "")
                        Text(pickup.id == currentPickupID ? name + " (" + captureText("Current pickup") + ")" : name)
                            .tag(Optional(pickup))
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .accessibilityLabel(captureText("Pickup for all items"))
                .accessibilityIdentifier("capture.batchPickup")
                .id(ReviewTarget.pickup)
                .accessibilityFocused($reviewFocus, equals: .pickup)
            } header: {
                HistoryHeading(captureText("Pickup for all items"), symbol: "basket")
            }
        }
    }

    private func naturalSummary(_ line: CaptureLineDraft) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(line.name).font(.headline)
            if line.skip {
                Label(captureText("Skipped"), systemImage: "minus.circle").foregroundStyle(Theme.secondary)
            } else {
                if !line.amount.isEmpty {
                    Text(naturalAmount(line.amount, unit: line.unit))
                }
                if !line.packCount.isEmpty || !line.amountPerPack.isEmpty {
                    Text(captureText("Number of packs") + ": " + (line.packCount.isEmpty ? captureText("Unknown") : line.packCount))
                    if !line.amountPerPack.isEmpty {
                        Text(captureText("Usable amount in each pack") + ": " + naturalAmount(line.amountPerPack, unit: line.packUnit))
                    }
                }
                if line.amount.isEmpty && (line.packCount.isEmpty || line.amountPerPack.isEmpty) {
                    Text(captureText("Amount unknown"))
                }
                if !line.purpose.isEmpty { Text(captureText("Purpose or meal") + ": " + line.purpose) }
                if !line.exclusions.isEmpty { Text(captureText("Exclusions") + ": " + line.exclusions) }
                if line.needsNaturalClarification && !line.confirmed {
                    Label(captureText("Check this wording"), systemImage: "questionmark.circle")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.warning)
                    Text(line.originalText).font(.footnote).foregroundStyle(Theme.secondary)
                }
            }
        }
        .foregroundStyle(Theme.ink)
    }

    private func naturalAmount(_ literal: String, unit: UnitOfMeasure) -> String {
        guard let amount = try? CaptureNumber.parse(literal) else { return literal + " " + unit.displayName }
        return literal + " " + unit.comparisonLabel(for: amount)
    }

    private func changeSpellings(_ change: @escaping @MainActor () async -> Void) {
        guard let scope = liveSpellingScope, !spellingWorking else { return }
        spellingWorking = true
        Task {
            defer { spellingWorking = false }
            guard liveSpellingScope == scope else { return }
            await change()
        }
    }
}

@MainActor private struct CaptureStructuredRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var line: CaptureLineDraft
    @ObservedObject var corrections: CaptureCorrectionsModel
    let fieldFocus: FocusState<StructuredCaptureField?>.Binding
    let destination: String
    let source: CaptureSource
    let batchReview: Bool
    let authorizeSpelling: () -> Bool
    let rememberSpelling: (String, String) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(ledgerText("Original wording"))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondary)
                Text(verbatim: line.originalText).textSelection(.enabled)
            }
            Toggle(captureText("Skip this captured line"), isOn: $line.skip)
            if !line.skip {
                labeledField(captureText("Item name")) {
                    TextField(captureText("Item name"), text: field(\.name))
                        .accessibilityLabel(captureText("Item name"))
                        .focused(fieldFocus, equals: focus(.name))
                        .submitLabel(.done)
                        .onSubmit { fieldFocus.wrappedValue = nil }
                }
                if authorizeSpelling(), let suggestion = corrections.suggestion(for: line.originalName), line.name != suggestion.replacement {
                    Text(captureText("Remembered spelling to review") + ": " + suggestion.replacement)
                    Button {
                        guard authorizeSpelling() else { return }
                        line.name = suggestion.replacement
                        line.confirmed = false
                        fieldFocus.wrappedValue = nil
                    } label: {
                        Text(captureText("Use this spelling")).frame(minHeight: 44)
                    }.buttonStyle(.borderless)
                }
                quantityField(captureText("Total amount"), accessibilityTitle: captureText("Total amount, unknown if blank"),
                    value: \.amount, control: .amount, keyboard: .numbersAndPunctuation)
                unitPicker(captureText("Total unit"), value: \.unit)
                quantityField(captureText("Number of packs"), accessibilityTitle: captureText("Number of packs, unknown if blank"),
                    value: \.packCount, control: .packCount, keyboard: .numberPad)
                quantityField(captureText("Usable amount in each pack"), accessibilityTitle: captureText("Usable amount in each pack, unknown if blank"),
                    value: \.amountPerPack, control: .amountPerPack, keyboard: .numbersAndPunctuation)
                unitPicker(captureText("Unit in each pack"), value: \.packUnit)
                Text(captureText("A pack count alone is not a usable amount. Unknown fields stay unknown; complete pack amounts are checked by the list planner."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
                Divider()
                labeledField(captureText("Purpose or meal")) {
                    TextField(captureText("Purpose or meal, unknown if blank"), text: field(\.purpose), axis: .vertical)
                        .accessibilityLabel(captureText("Purpose or meal, unknown if blank"))
                        .accessibilityIdentifier("capture.field.purpose")
                        .focused(fieldFocus, equals: focus(.purpose))
                }
                if !batchReview {
                    labeledField(captureText("Destination wording")) {
                        TextField(captureText("Destination wording"), text: field(\.destination), axis: .vertical)
                            .accessibilityLabel(captureText("Destination wording"))
                            .accessibilityIdentifier("capture.field.destination")
                            .focused(fieldFocus, equals: focus(.destination))
                    }
                    Button(captureText("Use the displayed destination")) { line.destination = destination; line.confirmed = false }
                        .buttonStyle(.borderless)
                }
                labeledField(captureText("Exclusions")) {
                    TextField(captureText("Exclusions, one per line"), text: field(\.exclusions), axis: .vertical)
                        .accessibilityLabel(captureText("Exclusions, one per line"))
                        .accessibilityIdentifier("capture.field.exclusions")
                        .focused(fieldFocus, equals: focus(.exclusions))
                }
                if !line.warnings.isEmpty {
                    Label(captureText("Some wording, quantities, packs or destination were ambiguous. Compare every field with the original."), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.warning)
                }
                if line.warnings.contains(.negation) {
                    Text(captureText("Negation may describe the product or exclude it. Nothing is deleted automatically. Correct or skip this line before confirming."))
                }
                if authorizeSpelling(), corrections.snapshot.enabled, source == .speech || source == .photoOCR,
                   CaptureCorrectionStore.validProduct(line.originalName), CaptureCorrectionStore.validProduct(line.name),
                   CaptureCorrectionStore.key(line.originalName) != CaptureCorrectionStore.key(line.name) {
                    Button {
                        rememberSpelling(line.originalName, line.name)
                        fieldFocus.wrappedValue = nil
                    } label: {
                        Text(captureText("Remember this corrected product spelling")).frame(minHeight: 44)
                    }.buttonStyle(.borderless)
                }
                if batchReview && line.needsNaturalClarification {
                    Toggle(captureText("I checked this wording and amount."), isOn: $line.confirmed)
                } else if !batchReview {
                    Toggle(captureText("I reviewed this item, amounts, packs, purpose, destination and exclusions, including any unknowns."), isOn: $line.confirmed)
                }
            }
        }.onChange(of: line.skip) { _, skip in
            if skip, fieldFocus.wrappedValue?.lineID == line.id { fieldFocus.wrappedValue = nil }
        }
    }
    private func focus(_ control: StructuredCaptureField.Control) -> StructuredCaptureField {
        StructuredCaptureField(lineID: line.id, control: control)
    }
    private func quantityField(_ title: String, accessibilityTitle: String, value: WritableKeyPath<CaptureLineDraft, String>,
                               control: StructuredCaptureField.Control, keyboard: UIKeyboardType) -> some View {
        labeledField(title) {
            TextField(accessibilityTitle, text: field(value), prompt: Text(captureText("Unknown")))
                .accessibilityLabel(accessibilityTitle)
                .keyboardType(keyboard)
                .focused(fieldFocus, equals: focus(control))
        }
    }
    private func labeledField<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary).accessibilityHidden(true)
            content().textFieldStyle(WorkingInputStyle())
        }
    }
    private func field(_ path: WritableKeyPath<CaptureLineDraft, String>) -> Binding<String> {
        Binding(get: { line[keyPath: path] }, set: { line[keyPath: path] = $0; line.confirmed = false })
    }
    @ViewBuilder private func unitPicker(_ title: String, value: WritableKeyPath<CaptureLineDraft, UnitOfMeasure>) -> some View {
        let picker = Picker(title, selection: Binding(get: { line[keyPath: value] }, set: { line[keyPath: value] = $0; line.confirmed = false })) {
            ForEach(UnitOfMeasure.allCases, id: \.self) { Text(captureText(captureUnitKey($0))).tag($0) }
        }
        if dynamicTypeSize.isAccessibilitySize {
            let selectedUnit = captureText(captureUnitKey(line[keyPath: value]))
            labeledField(title) {
                Menu {
                    picker
                } label: {
                    Label(selectedUnit, systemImage: "chevron.up.chevron.down")
                        .frame(minHeight: 44, alignment: .leading)
                }
                .accessibilityLabel(title)
                .accessibilityValue(selectedUnit)
            }
        } else {
            picker
        }
    }
}
func captureUnitKey(_ unit: UnitOfMeasure) -> String {
    switch unit {
    case .count: return "Count"
    case .gram: return "Grams"
    case .kilogram: return "Kilograms"
    case .ounce: return "Ounces (weight)"
    case .pound: return "Pounds"
    case .milliliter: return "Milliliters"
    case .liter: return "Liters"
    case .fluidOunce: return "Fluid ounces"
    case .cup: return "US cups"
    }
}
