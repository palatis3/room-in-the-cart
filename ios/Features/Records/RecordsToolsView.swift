import SwiftUI
import PhotosUI
import DeviceSurfaces
import CoreDomain
import UniformTypeIdentifiers
import RecordArchive

struct RecordsKeyInput: View {
    let title: String
    let identifier: String
    let revealed: Bool
    @Binding var key: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.bold()).accessibilityHidden(true)
            Group {
                if revealed {
                    TextField(title, text: $key, prompt: Text(""), axis: .vertical)
                        .accessibilityIdentifier(identifier + ".visible")
                } else {
                    SecureField(title, text: $key, prompt: Text(""))
                        .accessibilityIdentifier(identifier)
                }
            }
            .textFieldStyle(WorkingInputStyle())
            .font(.body.monospaced())
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityLabel(title)
        }
        .privacySensitive()
    }
}

private struct RecordsRecoveryKeyField: View {
    let title: String
    let identifier: String
    let revealTitle: String
    let concealTitle: String
    @Binding var key: String
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var revealed = false

    var body: some View {
        RecordsKeyInput(title: title, identifier: identifier, revealed: revealed && scene == .active, key: $key)
        Button {
            revealed.toggle()
        } label: {
            HStack(spacing: 8) {
                if !typeSize.isAccessibilitySize {
                    Image(systemName: revealed ? "eye.slash" : "eye").accessibilityHidden(true)
                }
                Text(verbatim: revealed ? concealTitle : revealTitle)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier(identifier + ".reveal")
        .onDisappear { revealed = false }
        .onChange(of: scene) { _, phase in if phase != .active { revealed = false } }
    }
}

struct RecordsToolsView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.pickupLedger) private var liveLedger
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var ledger: LedgerModel
    @ObservedObject var model: RecordsToolsModel
    var recipeLibraryOnly = false
    var pantry: RecordsPantryToolsModel? = nil
    var pantryErasure: RecordsPantryErasureModel? = nil
    var didDismissPantryErasure: @MainActor () async -> Void = {}
    enum Tool: Hashable {
        case export, options, restore, recipes, recovered, pantry, support, pantryCleanup, shoppingCleanup
    }
    @AccessibilityFocusState private var focusedTool: Tool?
    @State private var exporting = false
    @State private var presentedSaveID: UUID?
    @State private var acknowledgedPrivate = false
    @State private var savedKey = false
    @State private var acknowledgedMedia = false
    @State private var choosingTool = false
    @State private var deletion: RecordsToolsModel.DeletionReview?
    @AccessibilityFocusState private var actionResultFocused: Bool
    @AccessibilityFocusState private var importReviewFocused: Bool
    @State private var libraryCategory: String?
    @State private var recoveryExpanded = false
    @State private var recoveredExpandedIDs: Set<String> = []
    #if DEBUG && CONTRIBUTOR_CAPTURE_UI_FIXTURE
    @Environment(\.recordsMediaUITestFiles) private var uiTestFiles
    #endif
    var body: some View {
        ScrollViewReader { proxy in
            toolsForm(in: proxy)
        }
        .navigationTitle(recordsText(recipeLibraryOnly ? "Import and use recipes" : "Data and recovery"))
        .navigationBarTitleDisplayMode(typeSize.isAccessibilitySize ? .inline : .automatic)
        .accessibilityIdentifier("records.tools")
        .task { await model.refresh() }
        .disabled(model.busy)
        .onChange(of: model.selectedIDs) { _, _ in acknowledgedPrivate = false; acknowledgedMedia = false; savedKey = false; model.dismissPreparedFile() }
        .onChange(of: model.selectedMediaIDs) { _, _ in acknowledgedMedia = false; model.dismissPreparedFile() }
        .onChange(of: model.recoveryKey) { _, _ in savedKey = false }
        .background {
            if let presentation = model.importPresentation, presentation.entry.usesFiles {
                RecordsImportFilePicker(presentation: presentation) { result in
                    Task { await model.finishFileImport(result, from: presentation) }
                }
                .id(presentation.id)
            }
        }
        .fileExporter(isPresented: $exporting, document: model.preparedDocument,
                      contentTypes: [model.preparedDocument?.contentType ?? .json], defaultFilename: model.preparedName,
                      onCompletion: { [presentedSaveID] result in
                          finishFileSave(presentedSaveID, result.map { _ in () })
                      }, onCancellation: { [presentedSaveID] in
                          finishFileSave(presentedSaveID, .failure(CancellationError()))
                      })
        .sheet(item: recipePresentation(.recipePage)) { presentation in
            RecipePageEntryView(sharedLinks: { try await model.sharedRecipeLinks(from: presentation) },
                                removeLink: { try await model.removeSharedRecipeLink($0, from: presentation) },
                                keepLink: { try await model.stagePartialRecipeLink($0, from: presentation) }) { address in
                #if DEBUG && CONTRIBUTOR_CAPTURE_UI_FIXTURE
                if let read = uiTestFiles?.recipePage {
                    try await model.importRecipePage(address, from: presentation, read: read)
                    return
                }
                #endif
                try await model.importRecipePage(address, from: presentation)
            }
        }
        .sheet(item: recipePresentation(.manualRecipe)) { presentation in
            ManualRecipeEntryView(initial: presentation.initialRecipe) { recipe in
                do {
                    try await model.stageManualRecipe(recipe, from: presentation)
                    return nil
                } catch ArchiveError.tooLarge {
                    return recordsText("This recipe is too long to save. Shorten long ingredient lines or remove some recipe text, then try again.")
                } catch ArchiveError.invalidRecipe {
                    return recordsText("Check the recipe text. The optional source must be an http or https web address without a username or password.")
                } catch {
                    return errorMessage(error as? ArchiveError ?? .unavailable)
                }
            }
        }
        .alert(deletion?.title ?? "", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }), presenting: deletion) { deletion in
            Button(recordsText("Cancel"), role: .cancel) { self.deletion = nil }
            Button(recordsText("Delete from this iPhone"), role: .destructive) {
                Task { await model.confirmDeletion(deletion) }
                self.deletion = nil
            }
        } message: { deletion in
            Text(verbatim: model.deletionMessage(for: deletion))
        }
    }

    private func toolsForm(in proxy: ScrollViewProxy) -> some View {
        WorkingForm {
            if !recipeLibraryOnly { toolDirectory(in: proxy) }
            if model.busy { ProgressView(recordsText("Working on this iPhone…")) }
            if !recipeLibraryOnly && !model.unavailableRecords.isEmpty {
                Section {
                    Text(recordsText("These records remain saved on this iPhone, but this app could not read them. Only readable selected records are included in an export."))
                    ForEach(model.unavailableRecords) { record in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(record.title?.isEmpty == false ? record.title! : recordsText("Untitled record"))
                            if record.localCopyID != nil { Text(recordsText("Recovered copy")).font(.caption) }
                            Text(unavailableMessage(record.reason)).font(.caption)
                        }
                    }
                } header: {
                    HistoryHeading(recordsText("Unavailable records · excluded from export"), symbol: "exclamationmark.triangle")
                }
            }
            if model.error != nil || model.status != nil {
                Section {
                    Group {
                        if let error = model.error {
                            let message = errorMessage(error)
                            Label(message, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(Theme.error)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(Text(verbatim: message))
                                .accessibilityIdentifier("records.error")
                        } else if let status = model.status {
                            Text(status).accessibilityIdentifier("records.status")
                        }
                    }
                    .accessibilityAddTraits(.updatesFrequently)
                    .accessibilityFocused($actionResultFocused)
                    .id("records.actionResult")
                    ForEach(model.recoveredRecords.filter { !recipeLibraryOnly && model.reopenedCopyIDs.contains($0.id) }) { saved in
                        recoveredCopy(saved)
                    }
                }
            }
            if !recipeLibraryOnly, let export = model.preparedDocument, export.kind != .recipeDraft {
                Section { preparedExportActions(export) }
            }
            if recipeLibraryOnly {
                Section {
                    if let liveLedger, liveLedger.ready {
                        DinnerPasteRecipeButton(ledger: liveLedger)
                        MealPrepPostButton(ledger: liveLedger, records: model)
                    }
                    recipePageButton
                    manualRecipeButton
                    recipeFileButton
                    recipeFileHelp
                }
            } else {
                currentSources(in: proxy)
                if model.selectedCount > 0 { exportSection }
                importSection
            }
            if let review = model.review { reviewSection(review) }
            if !model.lastImportIDs.isEmpty {
                Section { Button(recordsText("Undo imported batch")) { Task { await model.undoImport() } } }
            }
            if recipeLibraryOnly {
                savedRecipes
            } else {
                recoveredSection
                if let pantry { RecordsPantrySection(model: pantry, introFocus: $focusedTool, reader: proxy) }
                supportAndCleanup
            }
        }
        // Reopening moves the saved rows from the bottom of the form to the result.
        // A fresh list prevents iOS 17 from restoring the old offset after that move.
        .id(model.reopenedCopyIDs)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            if !recipeLibraryOnly {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        toolChoices(in: proxy)
                    } label: {
                        Label(recordsText("File tools"), systemImage: "list.bullet")
                    }
                    .accessibilityIdentifier("records.jumpMenu")
                }
            }
        }
        .task(id: model.review != nil) {
            guard model.review != nil else { return }
            importReviewFocused = false
            await Task.yield()
            guard !Task.isCancelled, model.review != nil else { return }
            proxy.scrollTo("records.importReview", anchor: .top)
            await Task.yield()
            guard !Task.isCancelled, model.review != nil else { return }
            importReviewFocused = true
        }
        .task(id: model.actionOutcomeID) {
            guard let outcomeID = model.actionOutcomeID else { return }
            recoveredExpandedIDs.formUnion(model.reopenedCopyIDs)
            actionResultFocused = false
            await Task.yield()
            guard !Task.isCancelled, model.actionOutcomeID == outcomeID else { return }
            proxy.scrollTo("records.actionResult", anchor: .top)
            await Task.yield()
            guard !Task.isCancelled, model.actionOutcomeID == outcomeID else { return }
            actionResultFocused = true
        }
    }

    private var savedRecipes: some View {
        Section(recordsText("Saved recipes")) {
            let recipes = model.recoveredRecords.filter { $0.record.kind == .recipe && $0.record.nativePayload != nil }
            if recipes.isEmpty { Text(recordsText("No saved recipes yet.")) }
            if !recipes.isEmpty {
                FamilyCookbookButton(model: model, recipes: recipes)
            }
            let categories = Set(recipes.flatMap { recipe($0.record)?.categories ?? [] }).sorted()
            if !categories.isEmpty {
                Picker(recordsText("Cookbook category"), selection: $libraryCategory) {
                    Text(recordsText("All categories")).tag(nil as String?)
                    ForEach(categories, id: \.self) { Text(verbatim: $0).tag(Optional($0)) }
                    Text(recordsText("Uncategorized")).tag(Optional(""))
                }
                .onChange(of: categories) { _, values in
                    if let libraryCategory, !libraryCategory.isEmpty, !values.contains(libraryCategory) { self.libraryCategory = nil }
                }
            }
            if let category = libraryCategory, categories.contains(category), model.review == nil {
                let selected = recipes.filter { recipe($0.record)?.categories.contains(category) == true }
                NavigationLink(recordsText("Rename this category")) {
                    CookbookCategoryEditor(source: category, current: category, known: categories,
                                           count: selected.count) { name in
                        let changed = await model.renameCookbookCategory(category, to: name, reviewed: selected)
                        if changed { libraryCategory = nil }
                        return changed
                    }
                }
            }
            ForEach(recipes.filter { saved in
                guard !categories.isEmpty, let libraryCategory else { return true }
                let names = recipe(saved.record)?.categories ?? []
                return libraryCategory.isEmpty ? names.isEmpty : names.contains(libraryCategory)
            }) { saved in
                Button(recordsTitle(saved.record)) { Task { await model.openRecovered(saved) } }
                    .accessibilityIdentifier("dinner.savedRecipe." + saved.id)
                editSavedRecipeButton(saved)
            }
        }
    }

    @ViewBuilder private var supportAndCleanup: some View {
        Section {
            Text(recordsText("Support details include only format, record count and an error code. They omit food names, receipts, account details and file paths."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
                .id(Tool.support).accessibilityFocused($focusedTool, equals: .support)
                .accessibilityIdentifier("records.supportIntroduction")
            ShareLink(item: model.supportText) {
                Label(recordsText("Share redacted support details"), systemImage: "square.and.arrow.up")
                    .frame(minHeight: 44)
            }
        } header: {
            HistoryHeading(recordsText("Privacy and support"), symbol: "lifepreserver")
        }
        if let pantryErasure {
            RecordsPantryErasureSection(model: pantryErasure, didDismiss: didDismissPantryErasure, introFocus: $focusedTool)
        }
        if model.canReviewWholeLedgerDeletion {
            Section {
                Text(recordsText("Review all lists, saved dinners and their history on this iPhone before confirming deletion."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                    .id(Tool.shoppingCleanup).accessibilityFocused($focusedTool, equals: .shoppingCleanup)
                    .accessibilityIdentifier("records.shoppingCleanupIntroduction")
                Button(recordsText("Delete all shopping lists and saved dinners…"), role: .destructive) {
                    Task { await model.reviewWholeLedgerDeletion() }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            } header: {
                HistoryHeading(recordsText("Delete local shopping data"), symbol: "trash")
            }
        }
    }

    private func toolDirectory(in reader: ScrollViewProxy) -> some View {
        let title = recordsText("File tools")
        let detail = pantry == nil
            ? recordsText("Save a copy or review a file before restoring it.")
            : recordsText("Save a copy, review a file or back up Pantry separately.")
        return Section {
            Button { choosingTool = true } label: {
                HistoryPanel(title, detail: detail, pose: .book, accessory: "chevron.down")
            }
            .buttonStyle(DinnerPress())
            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            .accessibilityLabel(title)
            .accessibilityHint(detail)
            .accessibilityIdentifier("records.toolDirectory")
            .confirmationDialog(title, isPresented: $choosingTool, titleVisibility: .visible) {
                toolChoices(in: reader)
            }
        } header: {
            Text(recordsText("Free on this iPhone, even after membership ends"))
                .textCase(nil)
                .fixedSize(horizontal: false, vertical: true)
        } footer: {
            Text(recordsText("Preparing a file doesn’t save or send it. Sharing a copy gives no account access."))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // Every choice only moves to a review or introduction. File pickers,
    // exports and deletion reviews still require their own explicit action.
    @ViewBuilder private func toolChoices(in reader: ScrollViewProxy) -> some View {
        Button(recordsText("Save a copy")) { openTool(.export, in: reader) }
        if model.selectedCount > 0 {
            Button(recordsText("View copy options")) { openTool(.options, in: reader) }
        }
        Button(recordsText("Restore from a file")) { openTool(.restore, in: reader) }
        Button(recordsText("Recovered copies and saved recipes")) { openTool(.recovered, in: reader) }
        if pantry != nil {
            Button(recordsText("Pantry backups")) { openTool(.pantry, in: reader) }
        }
        Button(recordsText("Import recipes")) { openTool(.recipes, in: reader) }
        Button(recordsText("Privacy and support")) { openTool(.support, in: reader) }
        if pantryErasure != nil {
            Button(recordsText("Review pantry deletion")) { openTool(.pantryCleanup, in: reader) }
        }
        if model.canReviewWholeLedgerDeletion {
            Button(recordsText("Review shopping data deletion")) { openTool(.shoppingCleanup, in: reader) }
        }
    }

    private func openTool(_ tool: Tool, in reader: ScrollViewProxy) {
        if tool == .recovered, !model.reopenedCopyIDs.isEmpty,
           model.recoveredRecords.allSatisfy({ model.reopenedCopyIDs.contains($0.id) }), model.deleteUndo == nil {
            actionResultFocused = false
            reader.scrollTo("records.actionResult", anchor: .top)
            Task { @MainActor in
                await Task.yield()
                actionResultFocused = true
            }
            return
        }
        focusedTool = nil
        reader.scrollTo(tool, anchor: .top)
        Task { @MainActor in
            await Task.yield()
            focusedTool = tool
        }
    }

    @ViewBuilder private func currentSources(in reader: ScrollViewProxy) -> some View {
        let selectionCount = model.selectedCount
        Section {
            if model.currentRecords.isEmpty {
                Text(recordsText(model.unavailableRecords.isEmpty ? "There are no records in this export list." : "No readable source records are available for export."))
                    .id(Tool.export).accessibilityFocused($focusedTool, equals: .export)
            } else {
                Text(recordsText("Make a private text file, a backup with a key or a helper copy of one record."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
                    .id(Tool.export).accessibilityFocused($focusedTool, equals: .export)
                    .accessibilityIdentifier("records.copyIntroduction")
                Button(recordsText("Select all available records")) { model.selectAll() }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                if selectionCount > 0 {
                    Button { openTool(.options, in: reader) } label: {
                        HistoryRouteLabel(recordsText("View copy options"),
                                          detail: recordsText("Selected records") + " · " + selectionCount.formatted(),
                                          symbol: "doc.on.doc", tint: DinnerTint.sage)
                    }
                    .buttonStyle(DinnerPress())
                    .accessibilityLabel(recordsText("View copy options"))
                    .accessibilityValue(recordsText("Selected records") + " · " + selectionCount.formatted())
                    .accessibilityIdentifier("records.copyOptions")
                    Button(recordsText("Clear selection")) { model.selectedIDs.removeAll() }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .accessibilityIdentifier("records.clearSelection")
                }
                ForEach(model.currentRecords, id: \.selfSelectionID) { record in
                    let savedDate = recordSavedDate(record)
                    let actionValue = [recordsTitle(record), recordKindLabel(record), savedDate].joined(separator: ", ")
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(isOn: Binding(get: { model.selectedIDs.contains(RecordsToolsModel.selectionID(record)) }, set: { selected in
                            let key = RecordsToolsModel.selectionID(record)
                            if selected { model.selectedIDs.insert(key) } else { model.selectedIDs.remove(key) }
                        })) { Text(recordsTitle(record)).font(.headline).fixedSize(horizontal: false, vertical: true) }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("records.source." + record.id)
                        Text(recordKindLabel(record)).font(.subheadline.weight(.medium))
                        if model.sourceListing.recoveredCopyIDsByRecord[record.selfSelectionID] != nil {
                            Text(recordsText("Recovered copy")).font(.caption).foregroundStyle(Theme.secondary)
                        }
                        if record.kind == .sharedHistory {
                            ForEach(SharedHistoryArchiveAdapter.coverageKeys(record), id: \.self) { key in
                                Text(recordsText(key)).font(.caption).foregroundStyle(Theme.secondary)
                            }
                        }
                        recordDates(record, savedDate: savedDate)
                            .foregroundStyle(Theme.secondary)
                        if selectionCount > 1, record.kind.supportsCookCopy {
                            Button {
                                Task { await model.prepareCookCopy(of: record) }
                            } label: {
                                Text(recordsText("Prepare a cook copy of only this record"))
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityValue(Text(verbatim: actionValue))
                            .accessibilityIdentifier("records.onlyCookCopy." + record.id)
                        }
                        if model.canDeleteSource(record) {
                            Button(role: .destructive) {
                                deletion = model.reviewSourceDeletion(record)
                            } label: {
                                Text(recordsText("Delete this source"))
                                    .font(.subheadline)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityValue(Text(verbatim: actionValue))
                        }
                    }
                }
            }
            if model.canUndoSourceDeletion { Button(recordsText("Undo source deletion")) { Task { await model.undoCurrentDeletion() } } }
        } header: {
            HistoryHeading(recordsText("Save a copy"), symbol: "doc.on.doc")
        }
        if pickup.pantryIsActive, pickup.pantryRouteAvailable {
            Section {
                NavigationLink {
                    PantrySetupView(pickup: pickup, ledger: ledger, destination: .receipts)
                } label: {
                    HistoryRouteLabel(recordsText("Choose a reviewed receipt to share"),
                                      detail: recordsText("Pick the details to include, then preview the receipt."),
                                      symbol: pantryReceiptSymbol, tint: DinnerTint.honey)
                }
                .accessibilityIdentifier("records.reviewedReceiptCopy")
            }
        }
    }
    private func recordSavedDate(_ record: ArchiveRecord) -> String {
        let id = RecordsToolsModel.selectionID(record)
        let hasSourceDate = record.kind == .sharedShop || record.kind == .sharedHistory || record.nativePayload == nil
            || model.sourceListing.recoveredCopyIDsByRecord[id] != nil
        return hasSourceDate
            ? RecordsDatePresentation.sourceSavedAt(record.savedAtMilliseconds, locale: recordsInterfaceLocale)
            : RecordsDatePresentation.localSavedAt(record.savedAtMilliseconds)
    }

    @ViewBuilder private func recordDates(_ record: ArchiveRecord, savedDate: String) -> some View {
        let id = RecordsToolsModel.selectionID(record)
        Text(savedDate).font(.caption).accessibilityIdentifier("records.sourceDate." + record.id)
        if let fetched = model.sourceListing.householdFetchedAtMilliseconds[id] {
            Text(RecordsDatePresentation.householdFetchedAt(fetched))
                .font(.caption).accessibilityIdentifier("records.householdFetchDate." + record.id)
        }
        if let backup = model.backupDateText(for: record) {
            Text(backup).font(.caption).accessibilityIdentifier("records.backupDate." + record.id)
        }
    }

    @ViewBuilder private var exportSection: some View {
        let selected = model.currentRecords.filter { model.selectedIDs.contains($0.selfSelectionID) }
        Section {
            LabeledContent(recordsText("Selected records"), value: selected.count.formatted())
                .font(.headline)
                .id(Tool.options).accessibilityFocused($focusedTool, equals: .options)
                .accessibilityIdentifier("records.exportSelectionCount")
            if selected.count > 1 {
                DisclosureGroup(recordsText("Check selected records")) {
                    ForEach(selected, id: \.selfSelectionID) { record in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(recordsTitle(record)).font(.headline)
                            Text(recordKindLabel(record)).font(.subheadline)
                            Text(recordSavedDate(record)).font(.caption).foregroundStyle(Theme.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .disclosureGroupStyle(LabeledFormDisclosureStyle(identifier: "records.selectedRecords"))
            } else if let record = selected.first {
                Text(recordsTitle(record)).font(.subheadline.bold())
            }
        }
        Section {
            Text(recordsText("Anyone with this text file can read private details and prices. It has no attachments. To restore records later, use a backup with a key."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            Toggle(recordsText("I understand a readable owner export includes private record data."), isOn: $acknowledgedPrivate)
                .frame(minHeight: 44)
                .accessibilityIdentifier("records.ownerDisclosure")
            Button(recordsText("Prepare readable owner export")) { Task { await model.prepareExport(.ownerText) } }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .disabled(model.selectedCount == 0 || !acknowledgedPrivate)
                .accessibilityIdentifier("records.prepareOwnerText")
        } header: {
            HistoryHeading(recordsText("Readable copy for you"), symbol: "doc.text")
        }
        Section {
            DisclosureGroup(recordsText("Encrypted personal recovery"), isExpanded: $recoveryExpanded) {
                Text(recordsText("A recovery file restores selected private records, saved history and the source references you choose below as separate copies. It excludes raw voice, credentials, membership, consent and live permissions."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                if selected.contains(where: { $0.kind == .ledger }) {
                    Text(recordsText("Shop backups include linked dinners and past quotes. Select reusable dinners separately for rotations and saved ideas."))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                }
                selectedMedia(in: selected)
                Button(recordsText("Generate recovery key")) { model.generateRecoveryKey(); savedKey = false }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("records.generateKey")
                RecordsRecoveryKeyField(title: recordsText("Recovery key"), identifier: "records.recoveryKey",
                                        revealTitle: recordsText("Show key for export"), concealTitle: recordsText("Hide key for export"), key: $model.recoveryKey)
                Text(recordsText("Save this key somewhere safe, separately from the file. If the key is lost, this app cannot recover the encrypted file."))
                    .font(.footnote)
                Toggle(recordsText("I have saved my recovery key separately."), isOn: $savedKey)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("records.savedKey")
                Button(recordsText("Prepare encrypted recovery file")) { Task { await model.prepareExport(.encryptedRecovery) } }
                    .frame(minHeight: 44)
                    .disabled(!savedKey || model.recoveryKey.isEmpty || selected.isEmpty || (model.selectedMediaCount > 0 && !acknowledgedMedia))
                    .accessibilityIdentifier("records.prepareRecovery")
            }
            .disclosureGroupStyle(LabeledFormDisclosureStyle(label: recordsText("Encrypted personal recovery"), identifier: "records.encryptedRecovery"))
        } header: {
            HistoryHeading(recordsText("Backup with a key"), symbol: "lock.doc")
        }
        helperCopies
    }

    private var helperCopies: some View {
        let unsupported = model.selectedCount == 1 && model.currentRecords.contains {
            model.selectedIDs.contains(RecordsToolsModel.selectionID($0)) && !$0.kind.supportsCookCopy
        }
        return Section {
            if unsupported {
                Text(recordsText("This shared record can’t be used for a cook or helper copy. Choose a different record."))
                    .font(.footnote).foregroundStyle(Theme.warning)
                    .accessibilityIdentifier("records.helperUnavailable")
            } else {
                Text(recordsText("Choose one record. A cook can read the text. A helper can import the structured file."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
                    .accessibilityIdentifier("records.helperIntroduction")
            }
            Text(recordsText("Both include food names, amounts and instructions. They omit financial records, private entries and attachments. Sent copies can’t be recalled."))
                .font(.footnote).foregroundStyle(Theme.secondary)
            Button(recordsText("Prepare readable cook copy")) { Task { await model.prepareExport(.helperText) } }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .disabled(model.selectedCount != 1).accessibilityIdentifier("records.prepareHelperText")
            Button(recordsText("Prepare structured helper copy")) { Task { await model.prepareExport(.helperJSON) } }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .disabled(model.selectedCount != 1).accessibilityIdentifier("records.prepareHelperJSON")
        } header: {
            HistoryHeading(recordsText("Copies for someone else"), symbol: "person.2")
        }
    }
    @ViewBuilder private func preparedExportActions(_ document: RecordsFileDocument) -> some View {
        let readableText = document.kind == .text ? String(data: document.data, encoding: .utf8) : nil
        Label(model.preparedIsPrivate ? recordsText("Private owner file ready") : recordsText("Redacted copy ready"),
              systemImage: model.preparedIsPrivate ? "lock.doc" : "doc.text")
            .font(.headline).accessibilityAddTraits(.isHeader)
        if document.kind == .recovery {
            Text(recordsText("Save the encrypted file for your own recovery. Keep its key separately."))
        } else if model.preparedIsPrivate {
            Text(recordsText("Anyone who receives this readable file can read the private records you selected."))
        } else {
            Text(recordsText("The recipient can read the food names, amounts and instructions included in this copy."))
        }
        Text(ByteCountFormatter.string(fromByteCount: Int64(document.data.count), countStyle: .file))
            .font(.subheadline).foregroundStyle(Theme.secondary)
        if let readableText {
            DisclosureGroup(recordsText("Preview readable copy")) {
                Text(readableText).textSelection(.enabled).privacySensitive().accessibilityIdentifier("records.readableText")
            }
            .disclosureGroupStyle(LabeledFormDisclosureStyle(label: recordsText("Preview readable copy"), identifier: "records.readablePreview"))
            .id(model.preparedName)
        }
        Button(recordsText("Save file…")) { savePreparedFile() }
            .buttonStyle(PrimaryAction()).accessibilityIdentifier("records.saveFile")
        if let readableText {
            ShareLink(item: readableText) { Label(recordsText("Share prepared text…"), systemImage: "square.and.arrow.up") }
        } else if document.kind != .text {
            ShareLink(item: RecordsShareFile(data: document.data, kind: document.kind), preview: SharePreview(model.preparedName)) {
                Label(recordsText("Share prepared file…"), systemImage: "square.and.arrow.up")
            }
        }
        Button(recordsText("Discard prepared file")) { model.dismissPreparedFile() }.accessibilityIdentifier("records.discardFile")
    }
    @ViewBuilder private func selectedMedia(in records: [ArchiveRecord]) -> some View {
        let sources = records.filter { $0.media?.isEmpty == false }
        let count = model.selectedMediaCount
        let bytes = model.selectedMediaBytes
        if sources.isEmpty {
            Text(recordsText("No saved source references are available for this selection."))
                .font(.footnote).foregroundStyle(Theme.secondary)
        } else {
            Text(recordsText("Choose source references · optional")).font(.headline).accessibilityAddTraits(.isHeader)
            Text(recordsText("References are off by default. Selected reduced photos, original wording, manually matched codes and receipt notes may contain private details. They remain evidence and do not change payments, food received or meal decisions."))
                .font(.subheadline)
            Text(recordsText("Only saved reduced references are available. Full-size originals and missing photos cannot be recovered."))
                .font(.footnote).foregroundStyle(Theme.secondary)
            ForEach(sources, id: \.selfSelectionID) { record in
                Text(recordsTitle(record)).font(.headline)
                ForEach(record.media ?? []) { attachment in
                    let id = RecordsToolsModel.mediaSelectionID(attachment, record: record)
                    RecordsMediaPreview(attachment: attachment, selection: Binding(
                        get: { model.selectedMediaIDs.contains(id) },
                        set: { selected in
                            if selected { model.selectedMediaIDs.insert(id) } else { model.selectedMediaIDs.remove(id) }
                        }))
                }
            }
        }
        Text(String(format: recordsText("Selected references: %lld · %@"), Int64(count), ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)))
            .font(.subheadline.bold())
            .accessibilityIdentifier("records.mediaSummary")
        if count > ArchiveCodec.maximumMediaAttachments || bytes > ArchiveCodec.maximumTotalMediaBytes {
            Label(recordsText("This selection exceeds the backup limit. Choose fewer references."), systemImage: "exclamationmark.triangle")
                .foregroundStyle(Theme.warning)
        }
        if !sources.isEmpty {
            Text(recordsText("Up to twelve references and 4.2 MB of source evidence per recovery file; the encrypted file must be under 8 MB. Choose fewer references if the file is too large."))
                .font(.footnote).foregroundStyle(Theme.secondary)
        }
        if count > 0 {
            Toggle(recordsText("I reviewed the selected references and understand they include private source details."), isOn: $acknowledgedMedia)
                .frame(minHeight: 44)
                .accessibilityIdentifier("records.mediaDisclosure")
        }
    }
    private func recipePresentation(_ entry: RecordsToolsModel.ImportEntry) -> Binding<RecordsToolsModel.ImportPresentation?> {
        let presentation = model.importPresentation.flatMap { $0.entry == entry ? $0 : nil }
        return Binding(get: {
            model.importPresentation?.entry == entry ? model.importPresentation : nil
        }, set: { value in
            if value == nil, let presentation { model.dismissImport(presentation) }
        })
    }
    private var manualRecipeButton: some View {
        Button(recordsText("Add recipe and source manually")) { model.beginImport(.manualRecipe) }
            .accessibilityIdentifier("records.addManualRecipe")
    }
    private var recipePageButton: some View {
        Button(recordsText("Import a recipe link")) { model.beginImport(.recipePage) }
            .accessibilityIdentifier("records.recipeLink")
    }
    private var recipeFileHelp: some View {
        Text(recordsText("Choose a Paprika recipe collection (.paprikarecipes), Recipe JSON-LD, or a saved draft. Review and edit recipes before saving. For large Paprika libraries, export one category at a time.")).font(.footnote).foregroundStyle(Theme.secondary)
    }
    private var recipeFileButton: some View {
        Button(recordsText("Choose a recipe or draft file…")) { chooseImportFile(recipes: true) }
            .accessibilityIdentifier("records.chooseRecipeFile")
    }
    @ViewBuilder private var importSection: some View {
        Section {
            Text(recordsText("Review the file before saving a separate copy. Your current records stay in place."))
                .font(.subheadline.weight(.medium))
                .id(Tool.restore).accessibilityFocused($focusedTool, equals: .restore)
                .accessibilityIdentifier("records.restoreIntroduction")
            Text(recordsText("Restoring a file gives no one access to your household."))
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Text(recordsText("A file can’t restore membership, consent, permissions or a retailer order."))
                .font(.footnote).foregroundStyle(Theme.secondary)
            Text(recordsText("Use the original key for an encrypted backup. Helper files open without a key."))
                .font(.subheadline)
            RecordsRecoveryKeyField(title: recordsText("Key for an encrypted recovery file"), identifier: "records.importRecoveryKey",
                                    revealTitle: recordsText("Show key for import"), concealTitle: recordsText("Hide key for import"), key: $model.recoveryKey)
            Button(recordsText("Choose recovery or helper file…")) { chooseImportFile(recipes: false) }
                .frame(minHeight: 44)
                .accessibilityIdentifier("records.chooseFile")
        } header: {
            HistoryHeading(recordsText("Restore from a file"), symbol: "folder")
        }
        Section {
            recipeFileHelp
                .id(Tool.recipes).accessibilityFocused($focusedTool, equals: .recipes)
            recipePageButton.frame(minHeight: 44)
            recipeFileButton.frame(minHeight: 44)
            manualRecipeButton.frame(minHeight: 44)
        } header: {
            HistoryHeading(recordsText("Import recipes"), symbol: "book")
        }
    }
    private func reviewSection(_ review: RecoveryReview) -> some View {
        let currentVersions = model.currentImportVersions
        return Section {
            if !recipeLibraryOnly {
                VStack(alignment: .leading, spacing: 6) {
                    importDetail(recordsText("File source"), value: review.envelope.originNamespace)
                    Text(RecordsDatePresentation.exportedAt(review.envelope.exportedAtMilliseconds))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                        .accessibilityIdentifier("records.importExportDate")
                }
            }
            if let report = model.recipeReport {
                LabeledContent(recordsText("Destination"), value: recordsText("Private recipe library on this iPhone"))
                Text(report.localizedSummary)
                if let fields = report.localizedUnsupportedFields { Text(fields).font(.caption) }
                if review.canApply {
                    CookbookCategoryReview(review: review, model: model)
                }
            }
            ForEach(review.rows) { row in
                Group {
                    importSummary(row)
                    if model.recipeReport != nil, let recipe = recipe(row.record) {
                        recipeReviewActions(recipe, row: row, review: review)
                        if recipeLibraryOnly, review.canApply, review.rows.count == 1, let liveLedger {
                            ImportedRecipeShoppingLink(recipe: recipe, ledger: liveLedger, pending: {
                                model.review?.registryGeneration == review.registryGeneration &&
                                    model.review?.rows == [row] && model.recipeVersionsReviewed && !model.busy
                            })
                        }
                    }
                    if recipeLibraryOnly, let recipe = recipe(row.record) {
                        if let source = recipe.sourceURL { Text(verbatim: source).textSelection(.enabled) }
                        if !recipe.yieldText.isEmpty { Text(verbatim: recipe.yieldText) }
                        ForEach(Array(recipe.ingredients.enumerated()), id: \.offset) { _, line in Text(verbatim: line) }
                        if !recipe.notes.isEmpty { Text(verbatim: recipe.notes) }
                        ForEach(Array(recipe.steps.enumerated()), id: \.offset) { _, step in Text(verbatim: step) }
                    } else {
                        Text(recordsText("Revision: ") + row.record.revision).font(.caption).textSelection(.enabled)
                        if let parent = row.record.parentRevision { Text(recordsText("Parent: ") + parent).font(.caption).textSelection(.enabled) }
                        importVersions(row, fileKind: review.envelope.documentKind, current: currentVersions[row.id] ?? [])
                        ForEach(row.record.media ?? []) { RecordsMediaPreview(attachment: $0) }
                    }
                }
            }
            if let media = review.envelope.mediaManifest {
                Text(String(format: recordsText("Selected references: %lld · %@"), Int64(media.entries.count), ByteCountFormatter.string(fromByteCount: Int64(media.totalBytes), countStyle: .file)))
                Text(recordsText("Selected references recover with these separate copies. They do not reopen the original photo store or restore access to another workspace.")).font(.footnote)
            }
            Text(recipeLibraryOnly
                 ? recordsText("Save these recipes to your library. Open a saved recipe to review its ingredients for a pickup.")
                 : recordsText("Your current work stays in place. A different version becomes a separate copy. An identical one reopens your saved copy. A conflict or a previously deleted record blocks the whole import."))
                .font(.footnote)
            Button(recipeLibraryOnly ? recordsText("Save reviewed recipes") : recordsText("Import reviewed copies")) {
                Task { await model.applyReviewedImport() }
            }
            .frame(minHeight: 44)
            .disabled(!review.canApply || !model.recipeVersionsReviewed).accessibilityIdentifier("records.applyImport")
            if model.recipeReport != nil, review.canApply {
                Button(recordsText("Save recipe draft to Files")) {
                    Task { if await model.prepareRecipeDraft() { savePreparedFile() } }
                }.accessibilityIdentifier("records.saveRecipeDraft")
                Text(recordsText("Saves the remaining recipes, notes and source links in a readable file. Choose On My iPhone to continue offline, then open it with Choose a recipe or draft file.")).font(.footnote)
            }
            Button(recordsText("Cancel import"), role: .cancel) { model.cancelReview() }
                .frame(minHeight: 44).accessibilityIdentifier("records.cancelImport")
        } header: {
            Text(recordsText("Review before importing"))
                .marketJournalTitle(.title2).textCase(nil)
                .id("records.importReview")
                .accessibilityFocused($importReviewFocused)
        }
    }
    private func importSummary(_ row: RecoveryReviewRow) -> some View {
        let blocked = row.disposition == .quarantined || row.disposition == .erased
        return VStack(alignment: .leading, spacing: 5) {
            Text(recordsTitle(row.record)).font(.headline).accessibilityAddTraits(.isHeader)
            if !recipeLibraryOnly {
                Text(recordKindLabel(row.record)).font(.subheadline)
                Text(RecordsDatePresentation.sourceSavedAt(row.record.savedAtMilliseconds))
                    .font(.caption).foregroundStyle(Theme.secondary)
                    .accessibilityIdentifier("records.importSourceDate." + row.record.id)
            }
            Text(dispositionLabel(row.disposition))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(blocked ? Theme.error : Theme.ink)
                .accessibilityIdentifier("records.importDisposition." + row.record.id)
        }
    }

    private func recipeReviewActions(_ recipe: ImportedRecipe, row: RecoveryReviewRow, review: RecoveryReview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !recipe.categories.isEmpty { Text(verbatim: recipe.categories.joined(separator: " · ")).font(.caption) }
            ForEach(recipe.missingFields, id: \.self) { field in
                Label(missingRecipeField(field), systemImage: "exclamationmark.circle").font(.subheadline)
            }
            if review.canApply {
                if model.recipeVersionChoices.contains(row.id) {
                    Text(recordsText("Another version or a recipe with matching content is already in this review or your library. Skip this version or save it separately."))
                    Toggle(recordsText("Save this version as a separate copy"), isOn: Binding(
                        get: { model.acceptedRecipeVersions.contains(row.id) },
                        set: { model.confirmRecipeVersion(row, selected: $0) }))
                        .accessibilityIdentifier("records.paprikaVersion." + row.record.revision)
                }
                let actions = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                    : AnyLayout(HStackLayout(spacing: 16))
                actions {
                    if row.disposition == .absent || row.disposition == .sibling {
                        Button(recordsText("Edit recipe")) { model.beginRecipeCorrection(row) }
                            .frame(minHeight: 44)
                            .accessibilityLabel(recordsText("Edit recipe") + ", " + recipe.title)
                            .accessibilityIdentifier("records.editRecipe." + row.record.id)
                    }
                    if review.rows.count > 1 || model.recipeVersionChoices.contains(row.id) {
                        Button(recordsText("Skip this recipe")) { Task { await model.skipRecipe(row) } }
                            .frame(minHeight: 44)
                            .accessibilityLabel(recordsText("Skip this recipe") + ", " + recipe.title)
                    }
                }.buttonStyle(.borderless)
            }
        }
    }

    private func importVersions(_ row: RecoveryReviewRow, fileKind: ArchiveKind,
                                current: [RecordsImportSourceVersion]) -> some View {
        let hasMatches = !current.isEmpty || !row.priorCopies.isEmpty
        let label = hasMatches ? recordsText("Compare versions") : recordsText("Record details")
        let key = importIdentityKey(row.id)
        return DisclosureGroup(label) {
            importDetail(recordsText("Record source"), value: row.id.origin)
                .accessibilityIdentifier("records.importOrigin." + key)
            importDetail(recordsText("Record ID"), value: row.id.recordID)
                .accessibilityIdentifier("records.importRecordID." + key)
            importVersion(heading: recordsText("In this file"), revision: row.id.revision,
                          date: row.record.savedAtMilliseconds, kind: fileKind,
                          referenceCount: row.record.media?.count ?? 0, projection: row.id.projection)
                .accessibilityIdentifier("records.importFileVersion." + key)
            ForEach(current) { version in
                importVersion(heading: recordsText("Current work"), revision: version.revision,
                              date: version.savedAtMilliseconds)
                    .accessibilityIdentifier("records.importCurrentVersion." + key + "." + version.revision)
            }
            ForEach(row.priorCopies) { copy in
                importVersion(heading: recordsText("Previously recovered on this iPhone"), revision: copy.id.revision,
                              date: copy.savedAtMilliseconds, kind: copy.documentKind,
                              referenceCount: copy.selectedReferenceCount, projection: copy.id.projection)
                    .accessibilityIdentifier("records.importPriorVersion." + importIdentityKey(copy.id))
            }
        }
        .disclosureGroupStyle(LabeledFormDisclosureStyle(
            label: label + ", " + recordsTitle(row.record), identifier: "records.importVersions." + key))
    }

    private func importIdentityKey(_ identity: ArchiveIdentity) -> String {
        [identity.origin, identity.recordID, identity.revision, identity.projection]
            .map { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0 }
            .joined(separator: "/")
    }

    private func importDetail(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(Theme.secondary)
            Text(verbatim: value).textSelection(.enabled)
        }.accessibilityElement(children: .combine)
    }

    private func importVersion(heading: String, revision: String, date: Int64,
                               kind: ArchiveKind? = nil, referenceCount: Int = 0, projection: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(heading).font(.subheadline.bold())
            Text(recordsText("Revision: ") + revision)
            Text(RecordsDatePresentation.sourceSavedAt(date))
            if let kind {
                Text(kind == .personalRecovery ? recordsText("Personal recovery copy") : recordsText("Helper copy"))
            }
            if referenceCount > 0, let projection {
                Text(String(format: recordsText("Selected references · %lld"), Int64(referenceCount)))
                Text(String(format: recordsText("Selection ID · %@"), projection)).foregroundStyle(Theme.secondary)
            }
        }.font(.caption).textSelection(.enabled).accessibilityElement(children: .combine)
    }
    @ViewBuilder private var recoveredSection: some View {
        let remaining = model.recoveredRecords.filter { !model.reopenedCopyIDs.contains($0.id) }
        if model.recoveredRecords.isEmpty || !remaining.isEmpty || model.deleteUndo != nil {
            Section {
                Group {
                    if model.recoveredRecords.isEmpty {
                        Text(recordsText("No recovered copies yet."))
                    } else {
                        LabeledContent(recordsText("Copies listed here"), value: remaining.count.formatted())
                    }
                }
                .font(.subheadline).foregroundStyle(Theme.secondary)
                .id(Tool.recovered).accessibilityFocused($focusedTool, equals: .recovered)
                .accessibilityIdentifier("records.recoveredIntroduction")
                if model.deleteUndo != nil { Button(recordsText("Undo recovered-copy deletion")) { Task { await model.undoRecoveredDeletion() } } }
                ForEach(remaining) { saved in recoveredCopy(saved) }
            } header: {
                HistoryHeading(recordsText("Recovered copies and saved recipes"), symbol: "tray.full")
            }
        }
    }
    private func editSavedRecipeButton(_ saved: RecoveredRecord) -> some View {
        Button(recordsText("Review changes to a saved recipe")) { Task { await model.beginSavedRecipeEdit(saved) } }
            .accessibilityLabel(recordsText("Review changes to a saved recipe") + ", " + recordsTitle(saved.record))
            .accessibilityIdentifier("records.editSavedRecipe." + saved.id)
    }

    private func recoveredCopy(_ saved: RecoveredRecord) -> some View {
        let title = recordsTitle(saved.record)
        let kind = recordKindLabel(saved.record)
        let date = RecordsDatePresentation.recoveredAt(saved.recoveredAtMilliseconds)
        return DisclosureGroup(isExpanded: Binding(get: { recoveredExpandedIDs.contains(saved.id) }, set: { expanded in
            if expanded { recoveredExpandedIDs.insert(saved.id) } else { recoveredExpandedIDs.remove(saved.id) }
        })) {
            VStack(alignment: .leading, spacing: 5) {
                Text(saved.record.origin).textSelection(.enabled)
                if saved.record.kind == .sharedShop || saved.record.kind == .sharedHistory {
                    Text(RecordsDatePresentation.sourceSavedAt(saved.record.savedAtMilliseconds))
                        .accessibilityIdentifier("records.recoveredSourceDate." + saved.record.id)
                    Text(date).accessibilityIdentifier("records.recoveryDate." + saved.record.id)
                }
                Text(recordsText("Revision: ") + saved.record.revision).textSelection(.enabled)
            }
            .font(.caption).foregroundStyle(Theme.secondary)
            if let recipe = recipe(saved.record) {
                Text(recipe.yieldText)
                ForEach(Array(recipe.ingredients.enumerated()), id: \.offset) { _, text in Text(text) }
                ForEach(Array(recipe.steps.enumerated()), id: \.offset) { _, text in Text(text) }
                if !recipe.notes.isEmpty { Text(recipe.notes) }
                if let source = recipe.sourceURL { Text(source).textSelection(.enabled).font(.caption) }
                editSavedRecipeButton(saved)
                Button(recordsText("Open saved recipe")) { Task { await model.openRecovered(saved) } }
                    .accessibilityIdentifier("records.openSavedRecipe")
            } else if saved.record.nativePayload != nil {
                Button(recordsText("Open separate recovered copy")) { Task { await model.openRecovered(saved) } }.accessibilityIdentifier("records.openRecovered." + saved.record.id)
            } else {
                Text(recordsReadableText(saved.record, owner: false)).textSelection(.enabled)
                Text(recordsText("This helper projection has no private payload and cannot replace an owner record.")).font(.footnote)
            }
            ForEach(saved.record.media ?? []) { RecordsMediaPreview(attachment: $0) }
            Button(recordsText("Delete this recovered copy"), role: .destructive) {
                deletion = model.reviewRecoveredDeletion(.copy(saved.id), title: title)
            }
            .frame(minHeight: 44).accessibilityValue(title)
            Button(recordsText("Delete recovered copies from this source"), role: .destructive) {
                deletion = model.reviewRecoveredDeletion(.origin(saved.record.origin), title: saved.record.origin)
            }
            .frame(minHeight: 44).accessibilityValue(saved.record.origin)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(kind).font(.subheadline)
                if !recoveredExpandedIDs.contains(saved.id) ||
                    (saved.record.kind != .sharedShop && saved.record.kind != .sharedHistory) {
                    Text(date).font(.caption).foregroundStyle(Theme.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .disclosureGroupStyle(LabeledFormDisclosureStyle(
            label: recordsText("Recovered copy") + ": " + title + ", " + kind + ", " + date,
            identifier: "records.recovered." + saved.record.title))
    }
    private func savePreparedFile() {
        guard let id = model.beginFileSave() else { return }
        #if DEBUG && CONTRIBUTOR_CAPTURE_UI_FIXTURE
        if let uiTestFiles, let document = model.preparedDocument {
            let result = Result { try uiTestFiles.save(document) }
            finishFileSave(id, result)
            return
        }
        #endif
        presentedSaveID = id
        exporting = true
    }
    private func finishFileSave(_ id: UUID?, _ result: Result<Void, Error>) {
        guard let id else { return }
        let date = Date.now
        Task { await model.finishFileSave(id, result: result, at: date) }
    }
    private func chooseImportFile(recipes: Bool) {
        model.beginImport(recipes ? .recipeFile : .recordsFile)
    }
    private func recordKindLabel(_ record: ArchiveRecord) -> String {
        if record.kind == .ledger {
            if record.id == "meal-library" { return recordsText("Dinner library") }
            if record.id == "shopping-library" { return recordsText("Shopping library") }
        }
        switch record.kind {
        case .comparison: return recordsText("Pack comparison")
        case .ledger: return recordsText("Shopping list and dinners")
        case .pickup: return recordsText("Pickup history")
        case .recipe: return recordsText("Recipe")
        case .sharedShop: return recordsText("Shared pickup record")
        case .sharedHistory: return recordsText("Shared pickup history")
        }
    }
    private func recipe(_ record: ArchiveRecord) -> ImportedRecipe? {
        guard record.kind == .recipe, let data = record.nativePayload else { return nil }
        return try? JSONDecoder().decode(ImportedRecipe.self, from: data)
    }
    private func dispositionLabel(_ value: RecoveryDisposition) -> String {
        switch value {
        case .absent: return recordsText("Ready to recover a separate copy")
        case .identical: return recordsText("Identical — reopen existing copy")
        case .sibling: return recordsText("Related revision — keep both copies")
        case .quarantined: return recordsText("Same identity, different content — blocked")
        case .erased: return recordsText("Previously deleted here — blocked")
        }
    }
    private func unavailableMessage(_ reason: RecordsUnavailableRecord.Reason) -> String {
        switch reason {
        case .retiredHistory: return recordsText("This pickup’s history has been retired.")
        case .unreadableStorage: return recordsText("Saved record could not be read. Its bytes were not replaced.")
        case .unsupportedStorage: return recordsText("This saved format needs a compatible app version.")
        case .invalidNative: return recordsText("This record's content could not be validated. Other readable records are still available.")
        }
    }
    private func errorMessage(_ error: ArchiveError) -> String {
        switch error {
        case .tooLarge: return recordsText("This file exceeds the supported size or complexity. Your records are unchanged.")
        case .unsupportedVersion, .unsupportedProjection, .unsupportedRecord: return recordsText("This file uses an unsupported format or record type. Your records are unchanged.")
        case .integrity, .malformed, .invalidIdentity: return recordsText("This file is incomplete or damaged. Your records are unchanged.")
        case .locked, .invalidKey: return recordsText("The recovery key could not unlock this file. Check the key and try again.")
        case .conflict: return recordsText("This batch conflicts with an existing or deleted copy. Nothing was imported.")
        case .staleReview: return recordsText("Your local copies changed during review. Select the file again before importing.")
        case .exportSelectionChanged: return recordsText("Your selection changed. Review the selected records and source references, then prepare the file again.")
        case .deletionSelectionChanged: return recordsText("The selected records changed. Review them again before deleting.")
        case .invalidRecipe: return recordsText("Check the recipe title, source link and text. Choose a Paprika collection or Recipe JSON-LD file, or enter the recipe manually.")
        case .unavailable: return recordsText("The local operation could not finish. Your current records are still available. Try again.")
        }
    }
}

/// The preview opens only bytes already validated and committed with this copy.
/// It never follows recovered namespace references into a live media store.
@MainActor private struct RecordsMediaPreview: View {
    let attachment: ArchiveMediaAttachment
    var selection: Binding<Bool>? = nil
    @State private var expanded = false
    var body: some View {
        let source = try? RecordsMediaCodec.decode(attachment)
        if let selection {
            Toggle(isOn: selection) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(source?.reviewedLabel ?? recordsText("Source reference"))
                    Text(kindLabel + " · " + ByteCountFormatter.string(fromByteCount: Int64(attachment.data.count), countStyle: .file))
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
            }
            .frame(minHeight: 44)
            .accessibilityIdentifier("records.mediaSelection." + attachment.id)
        }
        if let source {
            DisclosureGroup(recordsText("Preview source reference"), isExpanded: $expanded) {
                Text(source.reviewedLabel).font(.headline)
                Text(kindLabel).font(.caption)
                if attachment.captureNamespace != nil { Text(recordsText("Captured in a separate recovered workspace.")).font(.caption) }
                Text(ByteCountFormatter.string(fromByteCount: Int64(attachment.data.count), countStyle: .file)).font(.caption)
                Text(source.capturedAt, format: .dateTime.year().month().day().hour().minute()).font(.caption)
                if let data = source.imageJPEG, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 260)
                        .accessibilityLabel(recordsText("Selected reduced source photo"))
                        .accessibilityIdentifier("records.mediaImage." + attachment.id)
                }
                SourceReferenceWording(source: source, originalIdentifier: "records.mediaWording." + attachment.id)
                if let barcode = source.barcode { Text(barcode.value).textSelection(.enabled) }
                ForEach(source.receiptLines) { row in
                    VStack(alignment: .leading) {
                        Text(row.originalText).font(.footnote)
                        Text(row.reviewedText)
                        if !row.quantityNote.isEmpty { Text(row.quantityNote) }
                        if !row.priceNote.isEmpty { Text(row.priceNote) }
                    }
                }
            }
            .disclosureGroupStyle(LabeledFormDisclosureStyle(label: recordsText("Preview source reference") + ": " + source.reviewedLabel,
                identifier: "records.mediaPreview." + attachment.id))
            .privacySensitive()
        }
    }
    private var kindLabel: String {
        switch attachment.kind {
        case .packageReference: return recordsText("Package reference")
        case .recipeSource: return recordsText("Recipe source")
        case .receiptEvidence: return recordsText("Receipt evidence")
        }
    }
}

private extension ArchiveRecord {
    var selfSelectionID: RecordsSelectionID { RecordsToolsModel.selectionID(self) }
}

private struct RecordsImportFilePicker: View {
    let presentation: RecordsToolsModel.ImportPresentation
    let completion: (Result<URL, Error>) -> Void
    @State private var presented = false
    #if DEBUG && CONTRIBUTOR_CAPTURE_UI_FIXTURE
    @Environment(\.recordsMediaUITestFiles) private var uiTestFiles
    #endif

    var body: some View {
        Color.clear
            .fileImporter(isPresented: $presented, allowedContentTypes: presentation.entry == .recipeFile
                          ? [.json, .data] : [.json, .roomRecovery, .roomHelper, .data], allowsMultipleSelection: false,
                          onCompletion: { result in
                completion(result.flatMap { urls in
                    guard let url = urls.first else { return .failure(CancellationError()) }
                    return .success(url)
                })
            }, onCancellation: { completion(.failure(CancellationError())) })
            .onAppear {
                #if DEBUG && CONTRIBUTOR_CAPTURE_UI_FIXTURE
                if let uiTestFiles {
                    if let url = uiTestFiles.selectedURL() { completion(.success(url)) }
                    else { completion(.failure(CancellationError())) }
                    return
                }
                #endif
                presented = true
            }
    }
}

private struct RecipePageEntryView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var task: Task<Void, Never>?
    @State private var message: String?
    @State private var links: [SharedCaptureEntry]?
    @State private var removing: SharedCaptureEntry?
    @State private var inboxError: String?
    let sharedLinks: () async throws -> [SharedCaptureEntry]
    let removeLink: (SharedCaptureEntry) async throws -> Void
    let keepLink: (String) async throws -> Void
    let submit: (String) async throws -> Void

    var body: some View {
        NavigationStack {
            WorkingForm {
                TextField(recordsText("HTTPS recipe link"), text: $address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .disabled(task != nil)
                Text(recordsText("This iPhone contacts the website when you choose Read recipe. You can edit the results before saving."))
                    .font(.footnote)
                if let message { Text(message).accessibilityAddTraits(.updatesFrequently) }
                if task != nil { ProgressView(recordsText("Reading recipe…")) }
                Button(recordsText("Read recipe")) {
                    guard task == nil else { return }
                    message = nil
                    task = Task {
                        defer { task = nil }
                        do {
                            try await submit(address)
                            try Task.checkCancellation()
                            dismiss()
                        } catch {
                            guard !Task.isCancelled else { return }
                            message = recordsText("Could not read this recipe. Keep the link in a draft and add the missing details.")
                        }
                    }
                }.disabled(task != nil || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if (try? RecipePageReader.partialRecipe(at: address)) != nil {
                    Button(recordsText("Review a draft with this link")) {
                        guard task == nil else { return }
                        task = Task {
                            defer { task = nil }
                            do {
                                try await keepLink(address)
                                try Task.checkCancellation()
                                dismiss()
                            } catch {
                                if !Task.isCancelled { message = recordsText("Reopen the recipe link to review it again.") }
                            }
                        }
                    }.disabled(task != nil).accessibilityIdentifier("records.keepPartialLink")
                }
                Section {
                    Button(recordsText("Choose a shared recipe link")) {
                        task = Task {
                            defer { task = nil }
                            await refreshLinks()
                        }
                    }
                    if let links {
                        if links.isEmpty { Text(recordsText("No shared recipe links. Share a page from your browser or paste its address above.")) }
                        ForEach(links) { link in
                            VStack(alignment: .leading) {
                                Button { address = link.envelope.value; self.links = nil; message = nil } label: {
                                    Text(verbatim: link.envelope.value)
                                }
                                Button(recordsText("Remove saved link"), role: .destructive) { removing = link }
                            }.buttonStyle(.borderless)
                        }
                        if !links.isEmpty {
                            Text(recordsText("Shared links stay on this device for seven days. Choose one, then tap Read recipe.")).font(.footnote)
                        }
                    }
                    if let inboxError { Text(inboxError).accessibilityAddTraits(.updatesFrequently) }
                }.disabled(task != nil)
            }
            .navigationTitle(recordsText("Import a recipe link"))
            .toolbar { ToolbarItem(placement: .cancellationAction) {
                Button(recordsText("Cancel")) { task?.cancel(); dismiss() }
            } }
        }
        .confirmationDialog(recordsText("Remove this shared link?"), isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { link in
            Button(recordsText("Remove saved link"), role: .destructive) {
                task = Task {
                    defer { task = nil }
                    do { try await removeLink(link); await refreshLinks() }
                    catch { inboxError = recordsText("Could not remove this link. Open the shared links again and retry.") }
                }
            }
            Button(recordsText("Cancel"), role: .cancel) {}
        }
        .onDisappear { task?.cancel() }
    }

    private func refreshLinks() async {
        inboxError = nil
        do {
            let pending = try await sharedLinks()
            try Task.checkCancellation()
            links = pending
        } catch {
            guard !Task.isCancelled else { return }
            links = nil
            inboxError = recordsText("Shared links are unavailable. Paste an HTTPS address or choose a recipe file.")
        }
    }
}

private struct CookbookCategoryReview: View {
    let review: RecoveryReview
    @ObservedObject var model: RecordsToolsModel

    var body: some View {
        let recipes = review.rows.filter { [.absent, .sibling].contains($0.disposition) }
            .compactMap { row in row.record.nativePayload.flatMap { try? JSONDecoder().decode(ImportedRecipe.self, from: $0) } }
        let grouped = Dictionary(grouping: recipes.flatMap { recipe in
            (recipe.filing ?? []).map { (filing: $0, title: recipe.title) }
        }, by: { $0.filing.source })
        let sources = grouped.keys.sorted()
        let known = Set(model.recoveredRecords.filter { $0.record.kind == .recipe }
            .compactMap { $0.record.nativePayload }.compactMap { try? JSONDecoder().decode(ImportedRecipe.self, from: $0) }
            .flatMap(\.categories)).sorted()
        if !sources.isEmpty {
            DisclosureGroup(recordsText("Map cookbook categories")) {
                ForEach(sources, id: \.self) { source in
                    let matches = grouped[source] ?? []
                    let current = matches.first?.filing.category ?? ""
                    NavigationLink {
                        CookbookCategoryEditor(source: source, current: current, known: known, count: matches.count) { destination in
                            await model.mapCookbookCategory(source, to: destination, reviewed: review)
                        }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(verbatim: source).font(.headline)
                            LabeledContent(recordsText("Private category name"), value: current.isEmpty ? recordsText("Uncategorized") : current)
                            LabeledContent(recordsText("Recipes"), value: matches.count.formatted())
                            if let sample = matches.first { Text(verbatim: sample.title).font(.caption) }
                        }
                    }
                }
                LabeledContent(recordsText("Uncategorized"), value: recipes.filter { $0.categories.isEmpty }.count.formatted())
            }
        }
    }
}

private struct CookbookCategoryEditor: View {
    @Environment(\.dismiss) private var dismiss
    let source: String
    let known: [String]
    let count: Int
    let apply: (String) async -> Bool
    @State private var destination: String
    @State private var saving = false
    @State private var failed = false

    init(source: String, current: String, known: [String], count: Int, apply: @escaping (String) async -> Bool) {
        self.source = source
        self.known = known
        self.count = count
        self.apply = apply
        _destination = State(initialValue: current)
    }

    var body: some View {
        WorkingForm {
            Text(verbatim: source).font(.headline)
            LabeledContent(recordsText("Recipes"), value: count.formatted())
            TextField(recordsText("Private category name"), text: $destination)
            if !known.isEmpty {
                Menu(recordsText("Use a saved category")) {
                    ForEach(known, id: \.self) { name in Button(name) { destination = name } }
                }
            }
            Text(recordsText("Leave the name blank to remove that category. The original label stays with the private recipe."))
            Button(recordsText("Apply to reviewed recipes")) {
                saving = true
                Task {
                    let applied = await apply(destination)
                    saving = false
                    if applied { dismiss() } else { failed = true }
                }
            }.disabled(!destination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                       !ImportedRecipe.Filing.valid(destination.trimmingCharacters(in: .whitespacesAndNewlines)))
            if failed { Text(recordsText("Your local copies changed during review. Select the file again before importing.")) }
        }.navigationTitle(recordsText("Cookbook category")).disabled(saving)
    }
}

private func missingRecipeField(_ field: ImportedRecipe.MissingField) -> String {
    switch field {
    case .servings: return recordsText("Missing servings or yield")
    case .ingredients: return recordsText("Missing ingredients")
    case .instructions: return recordsText("Missing instructions")
    }
}

private struct ManualRecipeEntryView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let submit: (ImportedRecipe) async -> String?
    let initial: ImportedRecipe?
    private let stepSeparator: String

    init(initial: ImportedRecipe?, submit: @escaping (ImportedRecipe) async -> String?) {
        self.initial = initial
        self.submit = submit
        let separator = initial?.steps.contains(where: { $0.contains("\n") }) == true ? "\n\n" : "\n"
        stepSeparator = separator
        _stepEdits = State(initialValue: RecipeStepEdits(reviewed: initial?.cookingSteps ?? [], ingredientLines: initial?.ingredients ?? []))
        _title = State(initialValue: initial?.title ?? "")
        _servings = State(initialValue: initial?.yieldText ?? "")
        _ingredients = State(initialValue: initial?.ingredients.joined(separator: "\n") ?? "")
        _steps = State(initialValue: initial?.steps.joined(separator: separator) ?? "")
        _source = State(initialValue: initial?.sourceURL ?? "")
        _notes = State(initialValue: initial?.notes ?? "")
    }
    @State private var supplementPhoto: PhotosPickerItem?
    @State private var supplement = ""
    @State private var photoError = false
    @State private var submitting = false
    @State private var submissionError: String?
    @AccessibilityFocusState private var errorFocused: Bool
    private enum Field { case title, servings, ingredients, steps, source, notes, supplement }
    @FocusState private var editing: Field?
    @State private var title = ""
    @State private var servings = ""
    @State private var ingredients = ""
    @State private var steps = ""
    @State private var source = ""
    @State private var notes = ""
    @State private var stepEdits: RecipeStepEdits
    private var ingredientLines: [String] { reviewedLines(ingredients, original: initial?.ingredients, separator: "\n") }
    private var instructionLines: [String] { reviewedLines(steps, original: initial?.steps, separator: stepSeparator) }
    private var currentSteps: [RecipeStep] {
        stepEdits.current(instructions: instructionLines, ingredients: ingredientLines)
    }
    private func reviewedLines(_ text: String, original: [String]?, separator: String) -> [String] {
        if let original, original.joined(separator: separator) == text { return original }
        return text.components(separatedBy: separator).filter { !$0.isEmpty }
    }
    private var hasSupplement: Bool {
        !supplement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var supplementSection: some View {
        DisclosureGroup(recordsText("Add missing text from a screenshot or paste")) {
            PhotosPicker(selection: $supplementPhoto, matching: .images, preferredItemEncoding: .current) {
                Text(recordsText("Read a recipe screenshot on this iPhone"))
            }.disabled(supplementPhoto != nil || !supplement.isEmpty)
            if supplementPhoto != nil { ProgressView(recordsText("Reading recipe…")) }
            if photoError { Text(recordsText("Could not read the screenshot. Paste or type its text below.")) }
            TextField(recordsText("Review or paste the missing text"), text: $supplement, axis: .vertical)
                .lineLimit(2...12).focused($editing, equals: .supplement).disabled(supplementPhoto != nil)
            if hasSupplement {
                Button(recordsText("Append to ingredients")) { appendSupplement(to: &ingredients, separator: "\n") }
                Button(recordsText("Append to steps")) { appendSupplement(to: &steps, separator: stepSeparator) }
                Button(recordsText("Append to notes")) { appendSupplement(to: &notes, separator: "\n") }
                Button(recordsText("Discard this extra text"), role: .destructive) { supplement = "" }
            }
        }
        .task(id: supplementPhoto) {
            guard let item = supplementPhoto else { return }
            photoError = false
            defer { if !Task.isCancelled { supplementPhoto = nil } }
            do {
                guard let photo = try await item.loadTransferable(type: SelectedPhotoTransfer.self) else { throw ScanFailure.invalidImage }
                let evidence = try await OnDeviceTextCapture().recognize(photo.data)
                try Task.checkCancellation()
                supplement = evidence.text
            } catch {
                if !Task.isCancelled { photoError = true }
            }
        }
    }

    private func appendSupplement(to field: inout String, separator: String) {
        let text = supplement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        field += field.isEmpty ? text : separator + text
        supplement = ""
    }

    var body: some View {
        NavigationStack {
            WorkingForm {
                TextField(recordsText("Meal title"), text: $title)
                    .focused($editing, equals: .title)
                TextField(recordsText("Servings or yield, in your words"), text: $servings)
                    .focused($editing, equals: .servings)
                TextField(recordsText("Ingredients, one per line"), text: $ingredients, axis: .vertical).lineLimit(3...12)
                    .focused($editing, equals: .ingredients)
                TextField(stepSeparator == "\n" ? recordsText("Steps, one per line") : recordsText("Steps, one per paragraph"), text: $steps, axis: .vertical).lineLimit(3...12)
                    .focused($editing, equals: .steps)
                if !instructionLines.isEmpty {
                    NavigationLink(recordsText("Review ingredients and timers by step")) {
                        RecipeStepReviewView(steps: currentSteps, ingredients: ingredientLines) { index, value in
                            stepEdits.apply(value, at: index, instructions: instructionLines, ingredients: ingredientLines)
                        }.onAppear { editing = nil }
                    }
                }
                TextField(recordsText("Source URL (optional)"), text: $source).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($editing, equals: .source)
                TextField(recordsText("Your notes"), text: $notes, axis: .vertical).lineLimit(3...12)
                    .focused($editing, equals: .notes)
                supplementSection
                Text(recordsText("Your meal remains editable even if its source website disappears. The URL does not fetch or import a web page."))
                    .font(.footnote)
                if hasSupplement {
                    Text(recordsText("Choose where to append the extra text or discard it before reviewing."))
                        .font(.footnote)
                }
                Button(recordsText("Review recipe")) {
                    guard !submitting else { return }
                    editing = nil
                    submitting = true
                    var recipe = ImportedRecipe(title: title, yieldText: servings,
                        ingredients: ingredientLines, steps: instructionLines,
                        sourceURL: source.isEmpty ? nil : source, notes: notes, reviewedSteps: currentSteps)
                    recipe.filing = initial?.filing
                    Task {
                        submissionError = await submit(recipe)
                        submitting = false
                        if submissionError == nil { dismiss() }
                        else if !dynamicTypeSize.isAccessibilitySize {
                            await Task.yield()
                            errorFocused = true
                        }
                    }
                }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || supplementPhoto != nil || hasSupplement)
            }
            .scrollDismissesKeyboard(.interactively)
            .keyboardDoneAction(visible: editing != nil, title: ledgerText("Done"), identifier: "records.recipeEditorDone") { editing = nil }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let submissionError, !dynamicTypeSize.isAccessibilitySize {
                    Text(submissionError)
                        .foregroundStyle(.red)
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.bar)
                        .accessibilityFocused($errorFocused)
                        .accessibilityIdentifier("records.manualRecipeError")
                }
            }
            .alert(recordsText("Review recipe"), isPresented: Binding(
                get: { dynamicTypeSize.isAccessibilitySize && submissionError != nil },
                set: { if !$0 { submissionError = nil } }
            )) {
                Button(ledgerText("Done"), role: .cancel) {}
            } message: {
                Text(submissionError ?? "")
            }
            .navigationTitle(initial == nil ? recordsText("Save a recipe") : recordsText("Edit recipe"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(recordsText("Cancel")) { dismiss() }.disabled(submitting) } }
            .disabled(submitting)
        }
        .interactiveDismissDisabled(submitting)
    }
}
