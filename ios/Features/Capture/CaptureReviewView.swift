import SwiftUI
import PhotosUI
import CoreDomain

func captureText(_ key: String) -> String { String(localized: String.LocalizationValue(key), table: "Capture") }

/// Returns a reviewed draft to the ordinary staged ledger import.
@MainActor struct CaptureReviewView: View {
    @StateObject private var model: CaptureModel
    @StateObject private var corrections = CaptureCorrectionsModel()
    @State private var structuredLines: [CaptureLineDraft] = []
    @State private var reviewingFields = false
    @State private var naturalBatch: NaturalCaptureBatch?
    @State private var stagedText: String?
    let currentPickup: CapturePickup?
    let availablePickups: [CapturePickup]
    let authorizePickup: (CapturePickup) -> Bool
    private struct VoiceSelection: Identifiable { let id = UUID(); let original: String }
    @State private var voiceSelection: VoiceSelection?
    private enum StagingIssue { case guest, timing, invalid }
    @State private var stagingIssue: StagingIssue?
    let destination: String
    let startsDictation: Bool
    @State private var usedDirectStart = false
    let requestMode: Bool
    let dismissOnReview: Bool
    let correctionScope: CaptureCorrectionScope?
    let authorize: () -> Bool
    let onCancel: (() -> Void)?
    let onReviewed: (ReviewedCapture) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var photo: PhotosPickerItem?
    @State private var loadingPhoto = false
    @State private var photoTask: Task<Void, Never>?
    @AccessibilityFocusState private var reviewFocused: Bool
    @AccessibilityFocusState private var capturedTextFocused: Bool
    @FocusState private var sourceTextFocused: Bool
    @FocusState private var structuredFieldFocus: StructuredCaptureField?

    init(initialText: String = "", initialSource: CaptureSource = .typed, localeIdentifier: String = CaptureCorrectionScope.appLanguage(),
         destination: String = captureText("This pickup"), requestMode: Bool = false, dismissOnReview: Bool = true, startsDictation: Bool = false, existingCapture: ReviewedCapture? = nil, correctionScope: CaptureCorrectionScope? = nil,
         currentPickup: CapturePickup? = nil, availablePickups: [CapturePickup] = [],
         authorizePickup: @escaping (CapturePickup) -> Bool = { _ in false }, authorize: @escaping () -> Bool,
         onCancel: (() -> Void)? = nil, onReviewed: @escaping (ReviewedCapture) -> Void) {
        let evidence = existingCapture.map { CaptureEvidence(text: $0.originalText, source: $0.source,
            uncertainLines: [], sourceImageData: $0.sourceImageData, previewImageData: $0.previewImageData) }
            ?? (initialSource == .paste && !initialText.isEmpty ? CaptureEvidence(text: initialText, source: .paste,
                uncertainLines: [], sourceImageData: nil, previewImageData: nil) : nil)
        let model = CaptureModel(initialText: existingCapture?.text ?? initialText, localeIdentifier: localeIdentifier,
            id: existingCapture?.id ?? UUID(), speech: OnDeviceSpeechCapture(punctuatesList: !requestMode), ocr: OnDeviceTextCapture(), initialEvidence: evidence,
            naturalListMode: existingCapture.map { $0.naturalBatch != nil })
        if existingCapture != nil { model.confirmed = true }
        _model = StateObject(wrappedValue: model)
        _structuredLines = State(initialValue: existingCapture?.fieldDrafts ?? [])
        _reviewingFields = State(initialValue: existingCapture?.fieldDrafts != nil)
        var existingBatch = existingCapture?.naturalBatch
        existingBatch?.refreshPickups(availablePickups)
        _naturalBatch = State(initialValue: existingBatch)
        _stagedText = State(initialValue: existingCapture?.text)
        self.currentPickup = currentPickup
        self.availablePickups = availablePickups
        self.authorizePickup = authorizePickup
        self.startsDictation = startsDictation
        self.onCancel = onCancel
        self.onReviewed = onReviewed
        self.destination = destination; self.requestMode = requestMode; self.dismissOnReview = dismissOnReview; self.correctionScope = correctionScope; self.authorize = authorize
    }

    var body: some View {
        ScrollViewReader { scroll in
            VStack(spacing: 0) {
                captureForm(scroll)
                // Live speech can insert several rows above the editor. Keep Stop in reach.
                if model.listening {
                    Button { model.stopSpeech() } label: {
                        Label(captureText("Stop recording and review"), systemImage: "stop.circle.fill")
                    }
                    .buttonStyle(PrimaryAction())
                    .accessibilityIdentifier("capture.stopSpeech")
                    .padding(.horizontal).padding(.vertical, 8)
                    .background(Theme.canvas)
                }
                if sourceTextFocused || structuredFieldFocus != nil {
                    keyboardDoneBar
                }
            }
            .task {
                guard startsDictation, !usedDirectStart, authorize(), !model.closed else { return }
                usedDirectStart = true
                model.startSpeech()
            }
            .task(id: reviewingFields) {
                guard reviewingFields else { return }
                await Task.yield()
                guard !Task.isCancelled, reviewingFields, authorize() else { return }
                scroll.scrollTo(StructuredCaptureReviewView.originalAnchor, anchor: .top)
            }
            .onChange(of: model.candidate != nil && !model.busy) { _, ready in
                guard ready else { return }
                Task { @MainActor in
                    await Task.yield()
                    guard authorize(), model.candidate != nil, !model.busy, !reviewingFields else { return }
                    scroll.scrollTo("capture.useText", anchor: .center)
                    capturedTextFocused = true
                }
            }
        }
    }

    private var keyboardDoneBar: some View {
        Button {
            sourceTextFocused = false
            structuredFieldFocus = nil
        } label: {
            Text(captureText("Done"))
                .font(.body.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.action)
        .accessibilityIdentifier(sourceTextFocused ? "capture.sourceDone" : "capture.itemNameDone")
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal)
        .background(Theme.canvas, ignoresSafeAreaEdges: [])
    }

    private func captureForm(_ scroll: ScrollViewProxy) -> some View {
        WorkingForm {
            if reviewingFields {
                if !requestMode, naturalBatch != nil, currentPickup != nil {
                    NaturalListLanguageEntry(lines: $structuredLines, locale: model.localeIdentifier, authorize: authorize)
                }
                StructuredCaptureReviewView(lines: $structuredLines, corrections: corrections, correctionScope: correctionScope,
                    fieldFocus: $structuredFieldFocus, naturalBatch: $naturalBatch, currentPickupID: currentPickup?.id,
                    availablePickups: availablePickups, authorizePickup: authorizePickup, scroll: scroll, destination: destination,
                    source: model.acceptedEvidence?.source ?? .typed, context: requestMode ? .request : .list, originalText: model.acceptedEvidence?.text ?? model.text,
                    imageData: model.acceptedEvidence?.previewImageData ?? model.acceptedEvidence?.sourceImageData,
                    authorize: authorize, onBack: { reviewingFields = false }) { lines in
                        guard authorize(), let capture = model.reviewed(lines: lines, fieldDrafts: structuredLines, naturalBatch: naturalBatch) else { return }
                        onReviewed(capture); if dismissOnReview { dismiss() }
                    }
            } else {
            HistoryPanel(captureText("Actual destination") + ": " + destination,
                detail: captureText(requestMode ? "Capture is optional. You can always type your request." : "Capture is optional. You can always type your list."),
                pose: model.candidate == nil ? .book : .search,
                tint: model.candidate == nil ? DinnerTint.lavender : DinnerTint.honey)
            if let candidate = model.candidate {
                Section {
                    evidence(candidate)
                    if !model.busy {
                        Button(captureText("Use captured text")) { model.acceptCandidate(); reviewFocused = true }
                            .buttonStyle(PrimaryAction(journal: true))
                            .accessibilityIdentifier("capture.useText")
                            .id("capture.useText").accessibilityFocused($capturedTextFocused)
                        Button(captureText("Keep my typed draft")) { model.discardCandidate() }
                    }
                } header: {
                    HistoryHeading(captureText("Captured wording — check before using"), symbol: "text.magnifyingglass")
                }
            }
            if !model.wordRepairs.isEmpty && model.candidate == nil && !model.busy {
                Section {
                    ForEach(model.wordRepairs) { repair in
                        SpeechRepairEditor(repair: repair, text: model.text) { replacement in
                            if authorize() { model.resolveWord(repair, as: replacement) }
                        }
                    }
                } header: {
                    HistoryHeading(captureText("Words to check"), symbol: "character.magnify")
                }
            }
            Section {
                if !requestMode {
                    Toggle(captureText("Split a spoken or typed list into items"), isOn: $model.naturalListMode)
                        .disabled(model.busy || loadingPhoto || model.closed)
                        .accessibilityIdentifier("capture.naturalMode")
                }
                if requestMode || !model.naturalListMode {
                    Text(captureText(requestMode ? "Review one request at a time. Check the item, amount, packs, purpose and exclusions; skip any other captured lines." : "One item per line. Check item names, amounts, units and any exclusions."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
                TextEditor(text: $model.text)
                    .captureDraftEditor(focused: sourceTextFocused)
                    .frame(minHeight: 180)
                    .overlay(alignment: .topLeading) {
                        if model.text.isEmpty && !sourceTextFocused {
                            Text(captureText("2 pears for lunch"))
                                .foregroundStyle(Theme.secondary)
                                .padding(.horizontal, 10).padding(.vertical, 12)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .focused($sourceTextFocused)
                    .accessibilityLabel(captureText(requestMode ? "Request text to review" : "List text to review"))
                    .id("capture.editor")
                    .accessibilityIdentifier("capture.editor")
                    .accessibilityFocused($reviewFocused)
                    .disabled(model.busy || loadingPhoto || model.closed)
                if (try? CaptureLimits.validate(model.text)) == nil {
                    Text(captureText("Use up to 200 lines and 20,000 characters."))
                        .font(.subheadline).foregroundStyle(Theme.error)
                }
                if let evidence = model.acceptedEvidence {
                    DisclosureGroup(captureText("Compare with the original")) { self.evidence(evidence) }
                }
                if model.containsExclusion {
                    Label(captureText("This wording may exclude an item. Check the exclusion before continuing."), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.warning)
                }
            } header: {
                HistoryHeading(captureText(requestMode ? "Your editable request" : "Your editable list"), symbol: "square.and.pencil")
            }
            Section {
                Text(captureText(requestMode ? "Speech and photo text recognition run on this iPhone. Review the request before sending." :
                    "Speech and photo text recognition run on this iPhone. Nothing is added until you review the list."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                PasteButton(payloadType: String.self) { values in
                    Task { @MainActor in
                        if authorize() && !loadingPhoto { model.stagePaste(values) }
                    }
                }
                    .accessibilityLabel(captureText("Paste selected text for review"))
                    .disabled(model.busy || loadingPhoto || model.closed)
                PhotosPicker(selection: $photo, matching: .images, preferredItemEncoding: .current) {
                    WorkingRouteLabel(captureText("Read text from a selected photo"), systemImage: "photo")
                }.disabled(model.busy || loadingPhoto || model.closed)
                if model.busy && !model.listening {
                    Button(captureText("Cancel capture")) { model.stopSpeech() }
                } else if !model.busy {
                    Button { model.startSpeech() } label: {
                        WorkingRouteLabel(captureText("Dictate on this iPhone"), systemImage: "mic")
                    }.disabled(loadingPhoto || model.closed).accessibilityIdentifier("capture.startSpeech")
                }
                if model.busy || loadingPhoto {
                    ProgressView(captureText(model.listening ? "Listening — tap Stop when finished" : "Preparing text for review…"))
                }
                Text(captureText("Recording stops after 45 seconds. Raw audio is not saved. Unsupported speech languages keep the typed path available."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
            } header: {
                HistoryHeading(captureText("Optional capture"), symbol: "text.viewfinder")
            }
            if !requestMode, !model.busy {
                Button { voiceSelection = .init(original: model.text) } label: {
                    WorkingRouteLabel(captureText("Optional online transcription"), systemImage: "cloud")
                }
                .disabled(loadingPhoto || model.closed).accessibilityIdentifier("capture.onlineVoice")
            }
            if let failure = model.failure {
                Section {
                    Text(failureText(failure)).foregroundStyle(Theme.error).accessibilityIdentifier("capture.error")
                    if failure == .permissionDenied || failure == .onDeviceUnavailable || failure == .audioUnavailable || failure == .notConfigured {
                        Button(captureText("Type item")) {
                            scroll.scrollTo("capture.editor", anchor: .center)
                            sourceTextFocused = true
                            reviewFocused = true
                        }.accessibilityIdentifier("capture.typeItem")
                    }
                }
            }
            Section {
                if !usesNaturalList {
                    Toggle(captureText("I checked the wording, amounts, units and exclusions."), isOn: $model.confirmed)
                        .disabled(model.busy || loadingPhoto || model.candidate != nil || model.closed)
                }
                Button(captureText("Review captured fields")) { stageFields() }
                    .buttonStyle(PrimaryAction(journal: true))
                    .disabled(!canStageFields || loadingPhoto || !authorize()).accessibilityIdentifier("capture.reviewFields")
                if stagingIssue == .guest {
                    Text(captureText("This may be a guest change. Open Guests and protected portions to choose the meal, group and new total before previewing."))
                    Button(captureText("This is grocery wording — review it as items")) { stageFields(explicitlyTreatAsItems: true) }
                }
                if stagingIssue == .timing {
                    Text(captureText("These items may be for different pickups. Review one pickup at a time or edit the timing in your wording."))
                        .accessibilityIdentifier("capture.timingError")
                }
                if stagingIssue == .invalid { Text(captureText("The draft could not be parsed. Keep typing or shorten the list, then review again.")) }
                Text(captureText("The next screen reviews parsed quantities and duplicates. Captured text does not verify a price, a safe ingredient, a paid receipt or what arrived."))
                    .font(.footnote)
            }
            }
        }
        .navigationTitle(captureText(requestMode ? "Capture a request" : "Capture a list"))
        .scrollDismissesKeyboard(.interactively)
        .toolbar { ToolbarItem(placement: .cancellationAction) {
            Button(captureText("Cancel")) { cancelCapture() }
        } }
        .task(id: correctionScope) { await corrections.bind(correctionScope) }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                if !authorize() { cancelCapture(); return }
            }
        }
        .onChange(of: model.text) { _, _ in stagingIssue = nil }
        .onChange(of: model.naturalListMode) { _, _ in stagingIssue = nil }
        .onChange(of: availablePickups) { _, pickups in naturalBatch?.refreshPickups(pickups) }
        .onChange(of: photo) { _, item in load(item) }
        .onChange(of: scenePhase) { _, phase in if phase == .background { cancelCapture() } }
        .sheet(item: $voiceSelection) { selection in
            let language = Locale(identifier: model.localeIdentifier).language.languageCode?.identifier ?? ""
            AssistedVoiceListView(language: language, authorized: {
                authorize() && !model.closed && !model.busy && model.text == selection.original
            }, stage: { transcript in
                guard authorize(), model.text == selection.original else { return }
                model.stageOnlineTranscript(transcript)
            })
        }
        .onDisappear { if voiceSelection == nil { close() } }
    }

    @ViewBuilder private func evidence(_ value: CaptureEvidence) -> some View {
        if let data = value.previewImageData, let image = UIImage(data: data) {
            Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 250)
                .accessibilityLabel(captureText("Selected source photo. Recognized wording is shown below."))
        }
        if value.source == .assistedSpeech { Text(captureText("Source: reviewed online transcript")) }
        Text(value.text.isEmpty ? captureText("No words recognized yet") : value.text).textSelection(.enabled)
        if !value.uncertainLines.isEmpty {
            Label(captureText("Some wording was uncertain. Compare it with the source and correct it."), systemImage: "questionmark.circle")
                .foregroundStyle(Theme.warning)
            ForEach(Array(value.uncertainLines.enumerated()), id: \.offset) { _, line in Text(line).font(.footnote) }
        }
    }
    private func load(_ item: PhotosPickerItem?) {
        photoTask?.cancel()
        guard let item, !model.closed else { loadingPhoto = false; return }
        loadingPhoto = true
        photoTask = Task { @MainActor in
            defer {
                if photo == item {
                    loadingPhoto = false
                    // Let the shopper choose this asset again after reviewing or retrying it.
                    photo = nil
                }
            }
            do {
                guard let selected = try await item.loadTransferable(type: SelectedPhotoTransfer.self) else { throw CaptureFailure.imageUnavailable }
                guard !Task.isCancelled, photo == item, !model.closed, authorize() else { return }
                model.stageImage(try selected.data)
            } catch {
                guard !Task.isCancelled, photo == item, !model.closed, authorize() else { return }
                model.photoLoadFailed(error as? ScanFailure == .tooLarge ? .inputTooLarge : .imageUnavailable)
            }
        }
    }
    private var usesNaturalList: Bool { !requestMode && model.naturalListMode }
    private var canStageFields: Bool { usesNaturalList ? model.canReviewText : model.canContinue }

    private func stageFields(explicitlyTreatAsItems: Bool = false) {
        guard canStageFields, !loadingPhoto, authorize() else { return }
        do {
            let natural = usesNaturalList
            if stagedText != model.text || natural != (naturalBatch != nil) || structuredLines.isEmpty {
                let result = try model.fields(forList: !requestMode, destination: destination, explicitlyTreatAsItems: explicitlyTreatAsItems)
                structuredLines = result.lines
                naturalBatch = natural ? NaturalCaptureBatch(timing: result.timing, lines: result.lines, currentPickup: currentPickup) : nil
                stagedText = model.text
            }
            reviewingFields = true
            stagingIssue = nil
        } catch StructuredCaptureFailure.guestReviewRequired { stagingIssue = .guest }
        catch StructuredCaptureFailure.timingReviewRequired { stagingIssue = .timing }
        catch { stagingIssue = .invalid }
    }
    private func cancelCapture() {
        close()
        if let onCancel { onCancel() } else { dismiss() }
    }

    private func close() {
        photoTask?.cancel()
        photoTask = nil
        model.close()
        corrections.invalidate()
        structuredLines = []
        stagedText = nil
        naturalBatch = nil
    }
    private func failureText(_ failure: CaptureFailure) -> String {
        switch failure {
        case .notConfigured: return captureText("Dictation is unavailable. You can type or paste your list.")
        case .permissionDenied: return captureText("Microphone or speech permission was not granted. Your typed draft is unchanged; typing, paste and photo review remain available.")
        case .onDeviceUnavailable: return captureText("On-device dictation is unavailable for this language or device. You can type or paste your list.")
        case .audioUnavailable: return captureText("The microphone is unavailable. Stop another recording or type your list.")
        case .recognitionFailed: return captureText("Recognition could not finish. Review any captured wording or keep typing. Your saved pickup is unchanged.")
        case .imageUnavailable: return captureText("This photo could not be read. Choose another image or type the text.")
        case .inputTooLarge: return captureText("Use at most 200 lines and 20,000 characters, or choose a photo under 12 MB and 30 megapixels.")
        case .noText: return captureText("No readable text was found. Choose a clearer photo or type the text.")
        }
    }
}

extension TextEditor {
    func captureDraftEditor(focused: Bool) -> some View {
        scrollContentBackground(.hidden)
            .padding(4)
            .modifier(WorkingInputBorder(isFocused: focused))
    }
}


private struct SpeechRepairEditor: View {
    let repair: SpeechWordRepair
    let text: String
    let replace: (String) -> Void
    @State private var correction = ""

    var body: some View {
        DisclosureGroup {
            ForEach(repair.alternatives, id: \.self) { value in
                Button(String(format: captureText("Use “%@”"), value)) { replace(value) }
                    .frame(minHeight: 44)
            }
            TextField(captureText("Type a replacement"), text: $correction)
                .textFieldStyle(WorkingInputStyle()).onSubmit { replace(correction) }
            Button(captureText("Replace this word")) { replace(correction) }
                .disabled(correction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(captureText("Keep the original word")) { replace(repair.word) }
        } label: {
            VStack(alignment: .leading) {
                Text(String(format: captureText("Check “%@”"), repair.word))
                if let span = Range(repair.range, in: text) {
                    let before = text[..<span.lowerBound].split(whereSeparator: \.isWhitespace).suffix(2)
                    let after = text[span.upperBound...].split(whereSeparator: \.isWhitespace).prefix(2)
                    Text(verbatim: (before.map(String.init) + [repair.word] + after.map(String.init)).joined(separator: " "))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                }
            }
        }
        .accessibilityIdentifier("capture.wordRepair-\(repair.id)")
    }
}
