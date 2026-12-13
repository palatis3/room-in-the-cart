import CoreDomain
import CryptoKit
import PhotosUI
import SwiftUI

struct PantryPackageDateSection: View {
    @ObservedObject var model: PantryModel
    let lot: InventoryLot
    let access: PantryDigestAccess
    @ObservedObject var store: PantryPackageDateStore

    var body: some View {
        let saved = access.authorized() ? (try? store.load(access.scope, lot: lot.id)) : nil
        Section(pantryText("Package label")) {
            if let current = saved {
                if let original = current.originalPrintedWording {
                    LabeledContent(pantryText("Original printed wording"), value: original)
                }
                LabeledContent(current.meaningLabel, value: current.meaning.label)
                if let lot = current.encodedSource?.gs1?.lot { LabeledContent(pantryText("Package lot number"), value: lot) }
                if let day = current.verifiedDay { LabeledContent(current.sourceLabel, value: dinnerDay(day)) }
                if current.yearNeedsReview {
                    Text(pantryText("Confirm the year from the package before saving.")).foregroundStyle(Theme.warning)
                }
            }
            NavigationLink {
                PantryPackageDateEditor(model: model, lot: lot, access: access, store: store)
            } label: {
                Label(pantryText(saved == nil ? "Add the package date" : "Edit the package date"), systemImage: "tag")
            }.accessibilityIdentifier("pantry.packageDate")
        }
    }
}

@MainActor struct PantryPackageDateEditor: View {
    @ObservedObject var model: PantryModel
    let lot: InventoryLot
    let access: PantryDigestAccess
    let store: PantryPackageDateStore
    var scannedCode: CapturedBarcode? = nil
    var reviewedDateWording: String? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @Environment(\.pantryDigestPermissionPrompt) private var permissionPrompt
    private enum Field: Hashable { case wording, year }
    @FocusState private var editing: Field?
    @State private var visible = false
    @State private var reviewedLot: InventoryLot?
    @State private var reviewedScope: PantryDigestScope?
    @State private var previous: PrintedPackageDate?
    @State private var loaded = false
    @State private var wording = ""
    @State private var meaning = PrintedDateMeaning.other
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var pendingMonthDay: PrintedPackageDate.MonthDay?
    @State private var printedYear = ""
    @State private var confirmingCalendar = false
    @State private var hasDay = false
    @State private var date = Date()
    @State private var selectedAI: String?
    @State private var photographedCode: CapturedBarcode?
    @State private var rejectedPhoto = false
    private var physicalSources: [CapturedBarcode] {
        let links = (try? PantryDigestStore.shared.packMemory.receiptLinks(lotID: lot.id, scope: access.scope)) ?? []
        return [lot.packageCode, scannedCode, previous?.encodedSource].compactMap { $0 } + links.map(\.code)
    }
    private var encodedCode: CapturedBarcode? {
        guard !rejectedPhoto else { return nil }
        return ([photographedCode] + physicalSources.map(Optional.some)).compactMap { $0 }
            .first { $0.gs1 != nil && PackageDateBinding.accepts($0, for: physicalSources) }
    }

    @State private var zone = TimeZone.current.identifier
    @State private var photoText: String?
    @State private var photoDigest: String?
    @State private var readingDigest: String?
    @State private var preview: UIImage?
    @State private var photo: PhotosPickerItem?
    @State private var camera = false
    @State private var rows: [String] = []
    @State private var uncertain: Set<String> = []
    @State private var selected: Set<Int> = []
    @State private var work: Task<Void, Never>?
    @State private var operation = UUID()
    @State private var busy = false
    @State private var saving = false
    @State private var status: String?
    @State private var photoStatus: String?
    @State private var requestingCamera = false

    private var currentAccess: Bool {
        visible && scene == .active && access.authorized() && model.phase == .ready &&
            model.snapshot?.state.workspaceID == access.scope.origin &&
            model.snapshot?.lots.first(where: { $0.id == lot.id }) == lot
    }
    private var authorized: Bool { currentAccess && reviewedLot == lot && reviewedScope == access.scope }
    private var proposal: PrintedPackageDate? {
        let day = hasDay ? try? MealDay(date: date, timeZoneIdentifier: zone) : nil
        guard !hasDay || day != nil else { return nil }
        let encoded = selectedAI.flatMap { ai in encodedCode?.gs1?.dates.first { $0.ai == ai } }
        let useEncoded = encoded != nil && day != nil && encoded?.day(zone: zone) == day && meaning == (encoded?.ai == "15" ? .bestBefore : .expires)
        let text = wording.isEmpty && useEncoded ? "GS1 (" + (encoded?.ai ?? "") + ") " + (encoded?.literal ?? "") : wording
        let value = PrintedPackageDate(wording: text, meaning: meaning, day: day, selectedPhotoText: photoText, photoDigest: photoDigest,
                                       encodedSource: encodedCode ?? previous?.encodedSource, selectedAI: useEncoded ? selectedAI : nil,
                                       wordingIsPrinted: useEncoded ? !wording.isEmpty : nil,
                                       confirmedPrintedYear: !useEncoded && !PrintedPackageDate.monthDayChoices(in: wording).isEmpty ? day?.year : nil)
        do { try value.validate(); return value } catch { return nil }
    }
    var body: some View {
        let gs1 = authorized && loaded ? encodedCode?.gs1 : nil
        let suggestedDay = gs1 == nil && !hasDay && !confirmingCalendar && pendingMonthDay == nil
            ? PrintedPackageDate.proposedDay(in: wording, zone: zone) : nil
        WorkingForm {
            if authorized && loaded {
                let reviewingSource = gs1 != nil || preview != nil || busy
                Section {
                    PantryBatchHeading(lot: lot)
                        .listRowSeparator(.hidden)
                    Text(pantryText("Copy the date as printed, even if it only gives a month and year. You can choose a check day separately."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Section {
                    WorkingField(pantryText("Original printed wording")) {
                        workingTextField(pantryText("Printed wording"), text: Binding(get: { wording }, set: { text in
                            guard text != wording else { return }
                            wording = text; pendingMonthDay = nil; printedYear = ""
                            if selectedAI == nil { hasDay = false; confirmingCalendar = false }
                        }), axis: .vertical)
                        .autocorrectionDisabled()
                        .focused($editing, equals: .wording)
                        .textFieldStyle(WorkingInputStyle())
                        .accessibilityLabel(pantryText("Original printed wording"))
                        .accessibilityIdentifier("packageDate.wording")
                    }
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { editing = .wording })
                    if let value = proposal, value.selectedAI != nil, let day = value.day {
                        LabeledContent(value.meaningLabel, value: value.meaning.label)
                        LabeledContent(value.sourceLabel, value: dinnerDay(day))
                        Button(pantryText("Review a printed date instead")) { choosePrinted() }
                    } else {
                        printedControls(suggestedDay: suggestedDay)
                    }
                    LabeledContent(pantryText("Label source"), value: proposal?.selectedAI != nil ? pantryText("Encoded package date") : (photoText == nil ? pantryText("Entered by hand") : pantryText("Selected label photo")))
                    if let photoText {
                        LabeledContent(pantryText("Selected text from your photo"), value: photoText)
                    }
                } header: {
                    Text(pantryText("Review the label")).marketJournalTitle(.title3)
                }
                if !reviewingSource {
                    Section { saveButton }
                }
                source
                if let gs1 {
                    Section(pantryText("Compare package dates")) {
                        if let lot = gs1.lot { LabeledContent(pantryText("Package lot number"), value: lot) }
                        if !wording.isEmpty {
                            LabeledContent(pantryText("Printed wording"), value: wording)
                            if let printedDay = PrintedPackageDate.proposedDay(in: wording, zone: zone) {
                                printedDateAction(pantryText("Choose printed date"), day: printedDay) {
                                    if let printed = printedDay.date {
                                        choosePrinted()
                                        date = printed; hasDay = true
                                    }
                                }
                            }
                        }
                        ForEach(gs1.dates, id: \.ai) { field in
                            if let day = field.day(zone: zone), let calendarDate = day.date {
                                let title = (field.ai == "15" ? PrintedDateMeaning.bestBefore : .expires).label
                                LabeledContent("GS1 (" + field.ai + ") · " + title, value: dinnerDay(day))
                                Button(pantryText("Choose encoded date") + " · " + title) {
                                    date = calendarDate; meaning = field.ai == "15" ? .bestBefore : .expires
                                    hasDay = true; selectedAI = field.ai
                                    pendingMonthDay = nil; printedYear = ""; confirmingCalendar = false
                                }
                            }
                        }
                    }
                }
                Section {
                    if reviewingSource { saveButton }
                    if previous != nil {
                        Button(pantryText("Remove saved label"), role: .destructive) { Task { await save(nil) } }
                            .disabled(saving || busy).accessibilityIdentifier("packageDate.remove")
                    }
                    Button(pantryText("Cancel")) { dismiss() }.disabled(saving)
                }
            } else {
                Text(pantryText("Reopen this pantry batch to review its current package label."))
            }
            if currentAccess, let status {
                Text(status).foregroundStyle(Theme.warning).accessibilityIdentifier("packageDate.status")
            }
        }
        .privacySensitive()
        .navigationTitle(pantryText(proposal?.selectedAI == nil ? "Package date" : "Encoded package date"))
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if editing != nil {
                HStack(spacing: 12) {
                    if authorized, loaded, editing == .wording, let day = suggestedDay, let chosen = day.date,
                       let timeZone = TimeZone(identifier: day.timeZoneIdentifier) {
                        let shortDate = chosen.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted,
                                                                         locale: locale, timeZone: timeZone))
                        Button {
                            acceptPrintedDay(day)
                        } label: {
                            Text(verbatim: pantryFormat("Choose %@", shortDate))
                                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel(pantryText("Choose printed date") + " · " + dinnerDay(day))
                        .accessibilityIdentifier("packageDate.chooseWhileTyping")
                    }
                    Spacer(minLength: 0)
                    Button { editing = nil } label: {
                        Text(ledgerText("Done")).fixedSize(horizontal: true, vertical: true)
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }.accessibilityIdentifier("packageDate.done")
                }.font(.body.weight(.semibold)).padding(.horizontal).background(.bar)
            }
        }
        .onAppear { visible = true; if !loaded { load() } }
        .onChange(of: currentAccess) { _, allowed in if allowed && !loaded { load() } }
        .onDisappear { if !camera { visible = false; cancelRead() } }
        .onChange(of: scene) { _, phase in if phase == .background { cancelRead(); clearPhoto() } }
        .fullScreenCover(isPresented: $camera) {
            CameraCaptureView(authorize: { authorized }) { result in
                camera = false
                guard authorized else { return }
                switch result {
                case .success(let data): read { data }
                case .failure: reportPhotoError(pantryText("Could not read this photo. Type the wording or choose another photo."))
                case nil: break
                }
            }.ignoresSafeArea()
        }
    }
    private func choosePrinted() {
        selectedAI = nil; pendingMonthDay = nil; printedYear = ""; confirmingCalendar = false
        meaning = .suggested(for: wording)
        let printed = PrintedPackageDate.proposedDay(in: wording, zone: zone)?.date
        hasDay = printed != nil
        if let printed { date = printed }
    }

    private func acceptPrintedDay(_ day: MealDay) {
        guard authorized, let chosen = day.date, PrintedPackageDate.proposedDay(in: wording, zone: zone) == day else { return }
        date = chosen
        hasDay = true
        editing = nil
    }

    private var meaningPicker: some View {
        Picker(pantryText("Meaning printed on the package"), selection: $meaning) {
            ForEach(PrintedDateMeaning.allCases, id: \.self) { Text($0.label).tag($0) }
        }
    }

    private func printedDateAction(_ title: String, day: MealDay, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title).font(.headline).foregroundStyle(Theme.action)
                if let value = day.date, let zone = TimeZone(identifier: day.timeZoneIdentifier) {
                    Text(verbatim: value.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted,
                                                                   locale: locale, timeZone: zone)))
                        .foregroundStyle(Theme.ink)
                } else {
                    Text(verbatim: day.iso8601)
                }
            }
            .multilineTextAlignment(.leading)
            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(title + " · " + dinnerDay(day))
    }

    @ViewBuilder private func printedControls(suggestedDay: MealDay?) -> some View {
        let choices = PrintedPackageDate.monthDayChoices(in: wording)
        if !choices.isEmpty && !hasDay && pendingMonthDay == nil {
            Text(pantryText("Check the date against the package. If you’re unsure, save just the wording."))
                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                .pantryPaper()
        }
        ForEach(choices, id: \.self) { choice in
            Button(choice.label(locale: locale)) {
                hasDay = false; selectedAI = nil; pendingMonthDay = choice; printedYear = ""; confirmingCalendar = false
                editing = nil
            }
            .accessibilityAddTraits(pendingMonthDay == choice ? .isSelected : [])
        }
        if typeSize.isAccessibilitySize {
            Menu {
                meaningPicker.pickerStyle(.inline)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(pantryText("Meaning printed on the package")).foregroundStyle(Theme.ink)
                    Text(verbatim: meaning.label).foregroundStyle(Theme.action)
                }
                .multilineTextAlignment(.leading)
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(pantryText("Meaning printed on the package"))
            .accessibilityValue(meaning.label)
            .accessibilityIdentifier("packageDate.meaning")
        } else {
            meaningPicker
        }
        if let choice = pendingMonthDay {
            WorkingField(pantryText("Year printed on the package")) {
                TextField(pantryText("Four-digit year"), text: $printedYear)
                    .keyboardType(.numberPad)
                    .focused($editing, equals: .year)
                    .textFieldStyle(WorkingInputStyle())
                    .accessibilityIdentifier("packageDate.year")
            }
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { editing = .year })
            if let full = choice.confirmed(year: printedYear, zone: zone), let chosen = full.date {
                printedDateAction(pantryText("Confirm printed date"), day: full) {
                    date = chosen; hasDay = true; pendingMonthDay = nil; printedYear = ""; editing = nil
                }.accessibilityIdentifier("packageDate.confirmYear")
            }
        } else {
            if editing != .wording, let printed = suggestedDay {
                printedDateAction(pantryText("Choose printed date"), day: printed) {
                    acceptPrintedDay(printed)
                }.accessibilityIdentifier("packageDate.choosePrintedDay")
            }
            Toggle(pantryText("The full calendar date is clear"), isOn: Binding(
                get: { hasDay || confirmingCalendar },
                set: { enabled in
                    if enabled, let printed = PrintedPackageDate.proposedDay(in: wording, zone: zone)?.date { date = printed }
                    hasDay = false; confirmingCalendar = enabled
                }
            )).accessibilityIdentifier("packageDate.hasDay")
            if hasDay || confirmingCalendar {
                DatePicker(pantryText("Printed calendar date"), selection: Binding(get: { date }, set: { chosen in
                    date = chosen; hasDay = false; confirmingCalendar = true
                }), displayedComponents: .date)
                    .environment(\.timeZone, TimeZone(identifier: zone) ?? .current)
                if confirmingCalendar, let full = try? MealDay(date: date, timeZoneIdentifier: zone) {
                    printedDateAction(pantryText("Confirm printed date"), day: full) {
                        hasDay = true; confirmingCalendar = false
                    }.accessibilityIdentifier("packageDate.confirmCalendar")
                }
            }
        }
    }

    private var saveButton: some View {
        Button(pantryText(proposal?.selectedAI != nil ? "Save encoded package date" : (pendingMonthDay != nil || confirmingCalendar ? "Save wording only" : "Save printed label"))) {
            Task { await save(proposal) }
        }
        .buttonStyle(PrimaryAction())
        .disabled(proposal == nil || saving || busy)
        .accessibilityIdentifier("packageDate.save")
    }

    private var source: some View {
        Section {
            if let photoStatus {
                Label(photoStatus, systemImage: "exclamationmark.circle")
                    .foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("packageDate.photoStatus")
            } else {
                Text(pantryText("Text recognition runs on this iPhone. Only the wording you select is saved."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PhotosPicker(selection: $photo, matching: .images, preferredItemEncoding: .current) {
                Label(pantryText("Choose a label photo"), systemImage: "photo")
            }.onChange(of: photo) { _, item in
                guard let item else { return }
                photo = nil
                read {
                    guard let input = try await item.loadTransferable(type: SelectedPhotoTransfer.self) else { throw ScanFailure.invalidImage }
                    return try input.data
                }
            }
            Button {
                guard authorized, !requestingCamera else { return }
                requestingCamera = true
                Task {
                    defer { requestingCamera = false }
                    do {
                        try await CameraCapturePermission.request(presenting: permissionPrompt?.presenter(for: access.scope.origin))
                        if authorized { camera = true }
                    } catch { reportPhotoError(pantryText("Camera unavailable. Choose a photo or type the printed wording.")) }
                }
            } label: {
                Label(pantryText("Photograph the printed date"), systemImage: "camera")
            }
            .disabled(requestingCamera)
            if let preview {
                Image(uiImage: preview).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 300)
                    .accessibilityLabel(pantryText("Selected package label photo"))
            }
            if busy { ProgressView(pantryText("Reading the package label…")) }
            if !rows.isEmpty {
                Text(pantryText("Select the lines that belong to this date. Review any unclear text.")).font(.footnote)
                ForEach(rows.indices, id: \.self) { index in
                    Button {
                        if selected.contains(index) { selected.remove(index) } else { selected.insert(index) }
                    } label: {
                        HStack {
                            Image(systemName: selected.contains(index) ? "checkmark.circle.fill" : "circle")
                                .font(.title3).foregroundStyle(Theme.action).accessibilityHidden(true)
                            VStack(alignment: .leading) {
                                Text(verbatim: rows[index]).foregroundStyle(Theme.ink)
                                if uncertain.contains(rows[index]) {
                                    Text(pantryText("Unclear text")).font(.subheadline).foregroundStyle(Theme.warning)
                                }
                            }
                        }
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }.accessibilityAddTraits(selected.contains(index) ? .isSelected : [])
                }
                Button(pantryText("Use selected wording")) {
                    let text = selected.sorted().map { rows[$0] }.joined(separator: "\n")
                    guard let digest = readingDigest, let draft = try? PrintedPackageDate.reviewingPhoto(text, digest: digest, zone: zone) else {
                        reportPhotoError(pantryText("Choose fewer lines or type the printed wording.")); return
                    }
                    selectedAI = nil; pendingMonthDay = nil; printedYear = ""; confirmingCalendar = false
                    wording = draft.wording
                    photoText = draft.selectedPhotoText
                    photoDigest = draft.photoDigest
                    meaning = draft.meaning
                    hasDay = draft.day != nil
                    if let value = draft.day?.date { date = value }
                    clearPhoto(); status = nil; photoStatus = nil
                }.buttonStyle(PrimaryAction()).disabled(selected.isEmpty)
            }
        } header: {
            Text(pantryText("Label photo")).marketJournalTitle(.title3)
        }
    }
    private func load() {
        guard currentAccess else { return }
        reviewedLot = lot; reviewedScope = access.scope
        do {
            let value = try store.load(access.scope, lot: lot.id)
            previous = value; selectedAI = value?.selectedAI
            if let value {
                wording = value.originalPrintedWording ?? ""; meaning = value.meaning
            } else {
                wording = reviewedDateWording ?? ""
                meaning = PrintedDateMeaning.suggested(for: wording)
            }
            hasDay = value?.verifiedDay != nil
            confirmingCalendar = value?.yearNeedsReview == true
            date = value?.day?.date ?? Date()
            zone = value?.day?.timeZoneIdentifier ?? TimeZone.current.identifier
            photoText = value?.selectedPhotoText; photoDigest = value?.photoDigest; loaded = true
        } catch { status = pantryText("The saved label could not be opened.") }
    }
    private func clearPhoto() { rows = []; uncertain = []; selected = []; preview = nil; readingDigest = nil }
    private func reportPhotoError(_ message: String) {
        guard authorized else { return }
        status = nil
        photoStatus = message
        UIAccessibility.post(notification: .announcement, argument: message)
    }
    private func cancelRead() { operation = UUID(); work?.cancel(); work = nil; busy = false }
    private func read(_ bytes: @escaping () async throws -> Data) {
        cancelRead()
        guard authorized else { return }
        let token = operation
        busy = true; clearPhoto(); status = nil; photoStatus = nil
        work = Task {
            defer { if operation == token { busy = false } }
            do {
                let data = try await bytes()
                guard !Task.isCancelled, operation == token, authorized else { return }
                let recognized = try await OnDeviceScanService().scan(data)
                guard !Task.isCancelled, operation == token, authorized else { return }
                let observed = recognized.barcodes.filter { $0.canonicalGTIN != nil }
                if !observed.isEmpty {
                    let physical = physicalSources
                    let foreign = observed.contains { code in
                        physical.contains { source in
                            source.canonicalGTIN != code.canonicalGTIN ||
                                (source.gs1?.lot != nil && code.gs1?.lot != nil && source.gs1?.lot != code.gs1?.lot)
                        }
                    }
                    let encoded = observed.filter { $0.gs1 != nil }
                    if foreign || encoded.count > 1 || encoded.first.map({ !PackageDateBinding.accepts($0, for: physical) }) == true {
                        photographedCode = nil; rejectedPhoto = true
                        if selectedAI != nil { choosePrinted() }
                        reportPhotoError(pantryText("The barcode belongs to a different pack. Check this batch."))
                        return
                    } else if let code = encoded.first {
                        if selectedAI != nil { choosePrinted() }
                        rejectedPhoto = false; photographedCode = code
                    }
                }
                rows = recognized.originalText.components(separatedBy: .newlines).filter { !$0.isEmpty }
                uncertain = Set(recognized.uncertainLines)
                preview = UIImage(data: recognized.referenceJPEG)
                readingDigest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            } catch {
                if !Task.isCancelled && operation == token && authorized {
                    reportPhotoError(pantryText("Could not read this photo. Type the wording or choose another photo."))
                }
            }
        }
    }
    private func save(_ value: PrintedPackageDate?) async {
        guard authorized, loaded, !saving else { return }
        saving = true; defer { saving = false }
        do {
            try await model.verifyDigestLot(lot, origin: access.scope.origin)
            try store.replace(previous, with: value, scope: access.scope, lot: lot.id, authorized: { authorized })
            dismiss()
        } catch { status = pantryText("The batch or its saved label changed. Reopen it before saving.") }
    }
}
