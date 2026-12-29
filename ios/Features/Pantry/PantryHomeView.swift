import CoreDomain
import SwiftUI

/// Keep the status symbol and its wording in one text element, including in native list cells.
struct PantryNoticeLabel: View {
    let notice: PantryModel.Notice
    let identifier: String

    var body: some View {
        let title = pantryNotice(notice)
        let symbol = Image(systemName: notice.isSaved ? "checkmark.circle" : "exclamationmark.circle")
        Text("\(symbol)  \(title)")
            .accessibilityIdentifier(identifier)
            // Apply one label to the element after composing the symbol and text runs.
            .accessibilityLabel(Text(verbatim: title))
    }
}

enum PantrySheet: Identifiable {
    case add, found(PantryShelfCount), recount(UUID), purchase(PantryRecentPurchase), review, receipt, resumeReceipt(ReceiptDraftRoute), products, prices, aliases
    var isFoodEditor: Bool {
        switch self {
        case .add, .found, .recount, .purchase: true
        default: false
        }
    }

    // A receipt or scan can push a saved lot backed by the very same model.
    // Only the editor for this operation may present or cancel its review.
    func ownsReview(_ command: InventoryCommand) -> Bool {
        switch (self, command.change) {
        case (.add, .create), (.found, .create), (.review, _): true
        case (.recount(let lotID), .count): command.lotID == lotID
        case (.purchase(let row), .revise): command.lotID == row.id
        default: false
        }
    }

    var id: String {
        switch self { case .found(let shelf): return "found-" + shelf.id.uuidString; case .add: return "add"; case .recount(let id): return "recount-\(id)"; case .purchase(let row): return "purchase-\(row.id)"; case .review: return "review"; case .receipt, .resumeReceipt: return "receipt"; case .products: return "products"; case .prices: return "prices"; case .aliases: return "aliases" }
    }
}

/// Composition owns authorization and migration. This surface never activates a database.
struct PantryHomeView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.pantryDigestAccess) private var digestAccess
    @ObservedObject var model: PantryModel
    let accessAllowed: Bool
    var offersTonight = false
    var offersStaplePrompts = false
    var allowsPackageReview = false
    var household: HouseholdModel?
    var mealPreview: PantryDinnerShelfPreview? = nil
    var holdsLoadedReview: () -> Bool = { false }
    var recoveredHistoryAccess: (@MainActor () -> Bool)? = nil
    var initialSheet: Binding<PantrySheet?>? = nil
    var openTools: Binding<Bool>? = nil
    var openShelfLot: ((UUID) -> Void)? = nil
    @State private var sheet: PantrySheet?
    @State private var shelfFilter = PantryShelfFilter.all
    private enum ShelfAnchor { case introduction }
    @State private var query = ""
    @FocusState private var searching: Bool
    @State private var revealedLot: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasQuery: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var showingSearch: Bool { searching || hasQuery }

    private func resetSearch() {
        query = ""
        searching = false
    }
    @State private var openMealIdeas = false
    @ObservedObject private var digestStore = PantryDigestStore.shared
    @Environment(\.scenePhase) private var scene
    @State private var clock = Date()
    @State private var digest: (basis: DigestBasis, document: PantryDigestDocument)?
    private struct DigestBasis: Equatable {
        let scope: PantryDigestScope
        let generation: UUID
    }

    private var digestBasis: DigestBasis? {
        guard scene == .active, accessAllowed, model.phase == .ready, let snapshot = model.snapshot, !snapshot.lots.isEmpty,
              let digestAccess, digestAccess.authorized(), digestAccess.scope.origin == snapshot.state.workspaceID else { return nil }
        return DigestBasis(scope: digestAccess.scope, generation: digestStore.generation)
    }

    private struct ToolsScope: Hashable {
        let origin: UUID
        let model: ObjectIdentifier
        let generation: UUID
    }
    private var toolsScope: ToolsScope? {
        guard accessAllowed, model.phase == .ready, let origin = model.snapshot?.state.workspaceID,
              recoveredHistoryAccess?() ?? true else { return nil }
        return ToolsScope(origin: origin, model: ObjectIdentifier(model), generation: model.generation)
    }
    private struct BarcodeRoute: Hashable {
        let scope: ToolsScope
        let code: String
    }
    @State private var barcodeRoute: BarcodeRoute?
    @State private var openToolsScope: ToolsScope?
    @State private var toolResult: UUID?
    @State private var choosingLocation = false
    private struct PlaceRoute: Hashable {
        let scope: ToolsScope
        let place: PantryPlace
    }
    @State private var managedPlace: PlaceRoute?
    @State private var selectedDigest: DigestSelection?
    private struct DigestSelection {
        let model: PantryModel
        let access: PantryDigestAccess
        var selectedLotID: UUID?
        var selectedCheckDay: String?
        var filter: PantryShelfFilter
    }
    @AccessibilityFocusState private var checkFocused: Bool
    @AccessibilityFocusState private var focusedLot: UUID?

    private func shelf(checks: [PantryDigestDocument.HomeCheck]) -> some View {
        ScrollViewReader { reader in
            pantryList(checks: checks).modifier(PantryEntryPresentation(model: model, accessAllowed: accessAllowed, sheet: $sheet,
                // While recipe ideas are open their editor owns any pending recount. A remounted
                // shelf must not attempt to recover the same save before that editor finishes.
                holdsLoadedReview: holdsLoadedReview, loadsOnAppearance: !openMealIdeas,
                handlesReview: sheet != nil, revealSavedLot: { id in
                    revealLot(id, reader: reader)
                }))
                .onAppear {
                    if let id = toolResult {
                        toolResult = nil
                        revealLot(id, reader: reader)
                    }
                }
                .onChange(of: showingSearch) { _, active in
                    // The smaller search header replaces the illustrated shelf. Clear
                    // any offset left by revealing a newly saved batch once, on entry.
                    if active { reader.scrollTo(ShelfAnchor.introduction, anchor: .top) }
                }
                .navigationDestination(item: $managedPlace) { route in
                    if route.scope == toolsScope, recoveredHistoryAccess == nil {
                        PantryNamedPlacesView(model: model, origin: route.scope.origin, initialPlace: route.place)
                    }
                }
                .navigationDestination(item: $barcodeRoute) { opened in
                    if opened.scope == toolsScope, allowsPackageReview, recoveredHistoryAccess == nil {
                        PantryPackFind(model: model, origin: opened.scope.origin, allowsPackageReview: true,
                                       initialBarcode: opened.code)
                    }
                }
                .navigationDestination(item: $openToolsScope) { opened in
                    PantryToolsDirectory(model: model, origin: opened.origin, accessAllowed: toolsScope == opened,
                        offersTonight: offersTonight, offersStaplePrompts: offersStaplePrompts,
                        allowsPackageReview: allowsPackageReview, recoveredAccess: recoveredHistoryAccess,
                        household: household) { id in
                            guard openToolsScope == opened, toolsScope == opened else { return }
                            toolResult = id
                            openToolsScope = nil
                        }
                }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showsActionBar && !searching {
                HStack(alignment: .center, spacing: 14) {
                    addFood
                    ReceiptAddButton(model: model, identifier: "pantry.receipt") { sheet = .receipt }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Theme.canvas)
                .overlay(alignment: .top) { Divider().accessibilityHidden(true) }
            }
        }
        .task(id: revealedLot) {
            guard revealedLot != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            revealedLot = nil
        }
    }

    private func revealLot(_ id: UUID, reader: ScrollViewProxy) {
        guard accessAllowed, model.phase == .ready, model.snapshot?.lots.contains(where: { $0.id == id }) == true else { return }
        resetSearch()
        if let lot = model.snapshot?.lots.first(where: { $0.id == id }), !shelfFilter.includes(lot) {
            shelfFilter = .all
        }
        revealedLot = id
        Task { @MainActor in
            await Task.yield()
            guard accessAllowed, model.phase == .ready, model.snapshot?.lots.contains(where: { $0.id == id }) == true else { return }
            reader.scrollTo(id, anchor: .center)
            focusedLot = id
        }
    }

    var body: some View {
        let checks = showingSearch ? [] : homeChecks
        return shelf(checks: checks)
            .navigationDestination(isPresented: $openMealIdeas) {
                TonightEntry(pantryDiscovery: true)
            }
            .onChange(of: toolsScope) { _, scope in
                openMealIdeas = false
                choosingLocation = false
                managedPlace = nil
                selectedDigest = nil
                if openToolsScope != scope { openToolsScope = nil }
                if barcodeRoute?.scope != scope { barcodeRoute = nil }
                toolResult = nil
                resetSearch()
                revealedLot = nil
                shelfFilter = .all
            }
            .onChange(of: model.snapshot?.state.revision) { _, _ in
                guard let snapshot = model.snapshot, snapshot.state.workspaceID == toolsScope?.origin else { return }
                shelfFilter = shelfFilter.retainingPlace(in: snapshot.lots)
            }
            .task(id: digestBasis) {
                digest = nil
                clock = Date()
                if let basis = digestBasis, let document = try? digestStore.document(basis.scope) {
                    digest = (basis, document)
                }
            }
            .onReceive(NotificationCenter.default.pantryClockChanges(for: .NSCalendarDayChanged)) { _ in clock = Date() }
            .onReceive(NotificationCenter.default.pantryClockChanges(for: UIApplication.significantTimeChangeNotification)) { _ in clock = Date() }
            .onDisappear { model.dismissConsumptionReceipt() }
            .onChange(of: sheet?.id) { _, destination in
                if destination != nil {
                    searching = false
                    model.dismissConsumptionReceipt()
                }
            }
            .navigationTitle(pantryText("My Pantry"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if accessAllowed && model.phase == .ready && openToolsScope == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            searching = false
                            openToolsScope = toolsScope
                        } label: {
                            if typeSize.isAccessibilitySize {
                                Image(systemName: "slider.horizontal.3")
                            } else {
                                Text(pantryText(widthClass == .compact ? "Tools" : "Pantry tools"))
                            }
                        }
                        .disabled(toolsScope == nil)
                        .accessibilityLabel(pantryText("Pantry tools"))
                        .accessibilityInputLabels([Text(pantryText("Tools")), Text(pantryText("Pantry tools"))])
                        .accessibilityIdentifier("pantry.moreTools")
                    }
                }
            }
            .onChange(of: model.canEdit, initial: true) { _, ready in
                if ready, accessAllowed, let openTools, openTools.wrappedValue {
                    openTools.wrappedValue = false
                    openToolsScope = toolsScope
                }
                if ready, accessAllowed, let initialSheet, let requested = initialSheet.wrappedValue {
                    initialSheet.wrappedValue = nil
                    sheet = requested
                }
            }
            .navigationDestination(isPresented: Binding(get: { selectedDigest != nil }, set: { presented in
                if !presented {
                    let fromHomeCheck = selectedDigest?.selectedCheckDay != nil || selectedDigest?.selectedLotID != nil
                    selectedDigest = nil
                    if fromHomeCheck && UIAccessibility.isVoiceOverRunning { checkFocused = true }
                }
            })) {
                if let selectedDigest {
                    PantryDigestList(model: selectedDigest.model, access: selectedDigest.access, selectedLotID: selectedDigest.selectedLotID,
                                    selectedCheckDay: selectedDigest.selectedCheckDay, filter: selectedDigest.filter)
                }
            }
            .privacySensitive()
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondary).accessibilityHidden(true)
            let prompt = pantryText("Search food or places")
            TextField(prompt, text: $query, prompt: Text(verbatim: prompt).foregroundStyle(Theme.secondary))
                .focused($searching)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { searching = false }
                .frame(minHeight: 46)
                .accessibilityIdentifier("pantry.search")
            if !query.isEmpty || searching {
                Button {
                    resetSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(Theme.action)
                .accessibilityLabel(pantryText(query.isEmpty ? "Cancel" : "Clear search"))
                .accessibilityIdentifier("pantry.search.clear")
            }
        }
        .padding(.leading, 14).padding(.trailing, 4)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(searching ? Theme.action : Theme.controlEdge, lineWidth: searching ? 2 : 1)
                .allowsHitTesting(false)
        }
    }

    private func locationFilter(count: Int) -> some View {
        let title = pantryText("Filter by location")
        let value = shelfFilter.title
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text(count == 1 ? pantryText("1 batch") : pantryFormat("%lld batches", Int64(count)))
                .marketJournalTitle(.title3)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
                .accessibilityIdentifier("pantry.resultCount")
            if typeSize < .xxLarge { Spacer(minLength: 0) }
            Button {
                searching = false
                choosingLocation = true
            } label: {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.subheadline).foregroundStyle(Theme.secondary)
                        filterValue(value)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                } else {
                    filterValue(value).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title).accessibilityValue(value).accessibilityIdentifier("pantry.locationFilter")
        }
        .sheet(isPresented: $choosingLocation) {
            if toolsScope != nil, let lots = model.snapshot?.lots {
                PantryShelfSelection(selected: $shelfFilter, lots: lots)
            }
        }
    }

    private func filterValue(_ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: value).font(.subheadline.weight(.semibold))
            if typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            Image(systemName: "chevron.up.chevron.down").imageScale(.small).accessibilityHidden(true)
        }
        .foregroundStyle(Theme.action)
        .padding(.horizontal, typeSize.isAccessibilitySize ? 0 : 10).padding(.vertical, 6)
        .background(typeSize.isAccessibilitySize ? Color.clear : Theme.action.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var showsActionBar: Bool {
        accessAllowed && model.phase == .ready && model.snapshot?.lots.isEmpty == false && !typeSize.isAccessibilitySize
    }

    private var addFood: some View {
        Button { sheet = .add } label: {
            if typeSize.isAccessibilitySize {
                Text(pantryText("Add food"))
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
            } else {
                Label(pantryText("Add food"), systemImage: "plus")
            }
        }
            .buttonStyle(PrimaryAction()).disabled(!model.canEdit)
            .accessibilityIdentifier("pantry.add")
    }

    private var receiptEntry: some View {
        ReceiptStartButton(model: model, presentingReceipt: sheet?.id == "receipt", identifier: "pantry.receipt",
                           includesAdd: !showsActionBar, resume: { sheet = .resumeReceipt($0) }) {
            sheet = .receipt
        }
    }

    @ViewBuilder private func checkCard(_ item: PantryDigestDocument.HomeCheck, checks: [PantryDigestDocument.HomeCheck], access: PantryDigestAccess) -> some View {
        if checks.count > 1 {
            let commonName = checks.allSatisfy { $0.lot.name == item.lot.name }
            let count = pantryFormat("%lld batches", Int64(checks.count))
            VStack(alignment: .leading, spacing: 5) {
                Label(item.checkTitle(now: clock, zone: .current), systemImage: "calendar")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                Text(verbatim: commonName ? item.lot.name : count).marketJournalTitle(.title2)
                if commonName { Text(verbatim: count).foregroundStyle(Theme.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("pantry.digest.heading")

            ForEach(Array(checks.prefix(2)), id: \.lot.id) { check in
                VStack(alignment: .leading, spacing: 4) {
                    if !commonName { Text(verbatim: check.lot.name).marketJournalTitle(.headline) }
                    Text(verbatim: check.location).font(.headline)
                    Text(verbatim: pantryCount(check.lot.count, estimate: check.lot.countWording))
                    Text(verbatim: check.sourceTitle).font(.subheadline).foregroundStyle(Theme.secondary)
                    if checks.contains(where: { $0.lot.id != check.lot.id && $0.lot.name == check.lot.name && $0.location == check.location }) {
                        Text(verbatim: check.lot.packageBatchLabel).font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("pantry.digest.preview.\(check.lot.id)")
            }
            Button(pantryText("Choose a batch")) {
                guard access.authorized(), homeChecks.map(\.rule) == checks.map(\.rule) else { return }
                selectedDigest = DigestSelection(model: model, access: access, selectedCheckDay: item.rule.day.iso8601, filter: shelfFilter)
            }
            .buttonStyle(PrimaryAction())
            .accessibilityValue(Text(verbatim: count))
            .accessibilityFocused($checkFocused)
            .accessibilityIdentifier("pantry.digest")
        } else {
            Button {
                guard access.authorized(), homeChecks.map(\.rule) == checks.map(\.rule) else { return }
                selectedDigest = DigestSelection(model: model, access: access, selectedLotID: item.lot.id, filter: shelfFilter)
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: item.checkTitle(now: clock, zone: .current))
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.onSelection)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Theme.selection, in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityAddTraits(.isHeader)
                        Text(verbatim: item.lot.name).marketJournalTitle(.title2)
                        Text(verbatim: [pantryCount(item.lot.count, estimate: item.lot.countWording), item.location].joined(separator: " · "))
                            .font(.subheadline)
                        Text(verbatim: item.sourceTitle).font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if typeSize <= .large { PantryPear(pose: .dates, size: 76) }
                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.action).accessibilityHidden(true)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityFocused($checkFocused)
            .accessibilityIdentifier("pantry.digest")
            .listRowInsets(EdgeInsets())
            .listRowBackground(Theme.surface)
        }
    }

    private var homeChecks: [PantryDigestDocument.HomeCheck] {
        guard let basis = digestBasis, let digest, digest.basis == basis, let lots = model.snapshot?.lots else { return [] }
        return digest.document.earliestHomeChecks(lots: lots.filter(shelfFilter.includes), now: clock, zone: .current)
    }

    private func introduction(_ snapshot: PantryRepository.Snapshot, hasCheckCard: Bool) -> some View {
        let empty = snapshot.lots.isEmpty
        let privacy = recoveredHistoryAccess == nil ? pantryText("Private · On this iPhone") : recordsText("Recovered workspace")
        return Section {
            VStack(alignment: .leading, spacing: 10) {
                // Use soon already highlights the food. Keep one illustrated card above the shelf.
                if empty || (!showingSearch && !hasCheckCard) {
                    let title = empty || mealPreview == nil ? pantryText("Food at home") : pantryTodayText("My kitchen today")
                    PantryJournalHeading(title: title, isEmpty: empty, privacy: privacy,
                                         recovered: recoveredHistoryAccess != nil, saved: revealedLot != nil)
                } else {
                    BrandScopeLabel(privacy, systemImage: recoveredHistoryAccess == nil ? "lock" : "archivebox")
                }
                if empty {
                    Text(pantryText("No food recorded here.")).foregroundStyle(Theme.secondary)
                } else {
                    searchField
                }
                if !showsActionBar && !searching { addFood }
                if !searching { receiptEntry }
            }
            .id(ShelfAnchor.introduction)
            .padding(.bottom, 3)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Theme.canvas)
        }
    }

    @ViewBuilder private func shortcuts(_ snapshot: PantryRepository.Snapshot, checks: [PantryDigestDocument.HomeCheck]) -> some View {
        Section {
            if let digestAccess, let first = checks.first {
                checkCard(first, checks: checks, access: digestAccess)
            }
            if offersTonight {
                if snapshot.lots.isEmpty {
                    ThreeFoodsLink(purchases: model.threeFoodReceiptNames)
                }
                Button {
                    guard toolsScope?.origin == snapshot.state.workspaceID, model.snapshot?.state == snapshot.state,
                          scene == .active, model.pending == nil else { return }
                    openMealIdeas = true
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            if let mealPreview { mealPreview } else { PantryDinnerLabel() }
                            if shelfFilter != .all {
                                Text(pantryText("Uses food from all locations"))
                                    .font(.footnote.weight(.medium)).foregroundStyle(Theme.secondary)
                            }
                        }
                        if !typeSize.isAccessibilitySize {
                            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                                .foregroundStyle(Theme.secondary).accessibilityHidden(true)
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(model.pending != nil).accessibilityIdentifier("pantry.discoverMeals")
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            }
            if let mealPreview, model.pending == nil, recoveredHistoryAccess == nil {
                PantryTodayShopLink(ledger: mealPreview.ledger, pickup: mealPreview.pickup, owner: mealPreview.owner,
                                    origin: mealPreview.origin, shelfRevision: mealPreview.shelfRevision)
            }
            if !snapshot.lots.isEmpty, let household {
                NavigationLink {
                    PantryVoiceView(model: model, household: household, origin: snapshot.state.workspaceID)
                } label: {
                    PantryRouteLabel(pantryText("Record food I used"),
                                     detail: shelfFilter == .all ? nil : pantryText("Searches all locations"),
                                     systemImage: "waveform")
                }
                .disabled(!model.canEdit)
                .accessibilityIdentifier("pantry.recordFoodUse")
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            }
            if offersStaplePrompts && !snapshot.lots.isEmpty {
                PantryRecheckLink(model: model)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            }
        }
    }

    private func pantryList(checks: [PantryDigestDocument.HomeCheck]) -> some View {
        Group {
            if accessAllowed {
                JournalList(sectionSpacing: 9) {
                    if let notice = model.notice, notice != .saved || !showingSearch {
                        Section {
                            PantryNoticeLabel(notice: notice, identifier: "pantry.status")
                                .foregroundStyle(notice.isSaved ? Theme.ink : Theme.warning)
                        }
                    }
                    if model.pending != nil {
                        Section {
                            Button(pantryText("Review pending save")) { sheet = .review }
                                .buttonStyle(PrimaryAction())
                        }
                    }
                    if model.phase == .ready, let snapshot = model.snapshot, let index = model.shelfIndex {
                        introduction(snapshot, hasCheckCard: digestAccess != nil && !checks.isEmpty)
                        if !showingSearch {
                            shortcuts(snapshot, checks: checks)
                        }
                        shelfRows(snapshot, index: index)
                    } else {
                        Section { Text(pantryPhase(model.phase)) }
                    }
                    if model.phase != .accessDenied && model.phase != .ready {
                        Section {
                            Button(pantryText("Refresh pantry")) { Task { await model.load() } }
                                .frame(minHeight: 44).disabled(model.busy).accessibilityIdentifier("pantry.refresh")
                        }
                    }
                    if model.busy { ProgressView(pantryText("Working…")) }
                }
                .contentMargins(.top, 10, for: .scrollContent)
            } else { Text(pantryText("Unlock the authorized private workspace to view pantry food.")) }
        }
    }

    @ViewBuilder private func shelfRows(_ snapshot: PantryRepository.Snapshot, index: PantryShelfIndex) -> some View {
        let groups = index.groups(for: shelfFilter, matching: query)
        let count = groups.reduce(0) { $0 + $1.lots.count }
        locationFilter(count: count)
            .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
            .listRowBackground(Theme.canvas)
            .listRowSeparator(.hidden)
        if case .place(let place) = shelfFilter, place.namedPlace != nil, !showingSearch,
           !groups.isEmpty, recoveredHistoryAccess == nil {
            Button {
                guard let scope = toolsScope, scope.origin == snapshot.state.workspaceID, model.canEdit,
                      model.snapshot?.state == snapshot.state, shelfFilter == .place(place) else { return }
                managedPlace = PlaceRoute(scope: scope, place: place)
            } label: {
                JournalActionLabel(pantryTodayText("Manage this place"), systemImage: "pencil")
            }
            .buttonStyle(.plain).disabled(!model.canEdit)
            .accessibilityValue(Text(verbatim: place.path))
            .accessibilityIdentifier("pantry.managePlace")
        }
        if groups.isEmpty && !snapshot.lots.isEmpty {
            Section {
                HStack(spacing: 12) {
                    if !typeSize.isAccessibilitySize { PantryPear(pose: .searching, size: 72) }
                    Text(pantryText(hasQuery ? "No matching food here." : "No food recorded here."))
                        .font(.headline).fixedSize(horizontal: false, vertical: true)
                }
                let digits = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if allowsPackageReview, recoveredHistoryAccess == nil, (8...14).contains(digits.count),
                   digits.allSatisfy(\.isNumber), let digestAccess, digestAccess.authorized(),
                   digestAccess.scope.origin == snapshot.state.workspaceID {
                    Button {
                        guard let scope = toolsScope, scope.origin == snapshot.state.workspaceID,
                              digestAccess.authorized(), query.trimmingCharacters(in: .whitespacesAndNewlines) == digits else { return }
                        searching = false
                        barcodeRoute = BarcodeRoute(scope: scope, code: digits)
                    } label: {
                        PantryRouteLabel(pantryText("Find barcode"), detail: digits, systemImage: "barcode")
                    }
                    .accessibilityIdentifier("pantry.search.barcode")
                }
                if hasQuery && shelfFilter != .all && index.hasMatch(inAnyLocation: query) {
                    Button { searching = false; shelfFilter = .all } label: {
                        PantryRouteLabel(pantryText("Search all locations"), systemImage: "magnifyingglass")
                    }
                    .accessibilityIdentifier("pantry.search.allLocations")
                } else {
                    Button(pantryText("Show all food")) { resetSearch(); shelfFilter = .all }
                        .frame(minHeight: 44).accessibilityIdentifier("pantry.clearFilter")
                }
            }
        }
        ForEach(groups) { group in
            Section {
                ForEach(group.lots) { lot in
                    let label = PantryShelfLotLabel(lot: lot, availability: index.availabilityByID[lot.id],
                        distinguishesBatches: group.repeatedNames.contains(lot.name.lowercased()))
                    Group {
                        if let openShelfLot {
                            Button { openShelfLot(lot.id) } label: {
                                HStack {
                                    label
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                                        .foregroundStyle(Theme.secondary).accessibilityHidden(true)
                                }.contentShape(Rectangle())
                            }
                        } else {
                            NavigationLink {
                                PantryLotEntryView(model: model, lotID: lot.id, accessAllowed: accessAllowed, offersTonight: offersTonight,
                                                   household: household, recoveredHistoryAccess: recoveredHistoryAccess)
                            } label: { label }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(revealedLot == lot.id ? Theme.selection : Theme.surface)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: revealedLot)
                    .accessibilityIdentifier("pantry.lot.\(lot.id)")
                    .accessibilityFocused($focusedLot, equals: lot.id)
                    .id(lot.id)
                }
            } header: {
                Label {
                    Text(verbatim: group.id.shortPath)
                } icon: {
                    Image(systemName: group.symbol).foregroundStyle(Theme.action).accessibilityHidden(true)
                }
                .textCase(nil)
                .font(.subheadline.weight(.bold)).foregroundStyle(Theme.ink)
                .accessibilityRepresentation {
                    Text(verbatim: group.id.shortPath).accessibilityAddTraits(.isHeader)
                }
            }
        }
    }
}

private struct PantryToolsDirectory: View {
    @ObservedObject var model: PantryModel
    let origin: UUID
    let accessAllowed: Bool
    let offersTonight: Bool
    let offersStaplePrompts: Bool
    let allowsPackageReview: Bool
    let recoveredAccess: (@MainActor () -> Bool)?
    let household: HouseholdModel?
    let revealSavedLot: (UUID) -> Void
    @Environment(\.pantryDigestAccess) private var digestAccess
    @State private var sheet: PantrySheet?
    @State private var countingShelf: PantryDigestAccess?
    @State private var checkingDates: PantryDigestAccess?

    private var live: Bool {
        accessAllowed && model.phase == .ready && model.snapshot?.state.workspaceID == origin && (recoveredAccess?() ?? true)
    }

    var body: some View {
        Group {
            if live {
                JournalList(sectionSpacing: 14) {
                    if let notice = model.notice {
                        Section {
                            PantryNoticeLabel(notice: notice, identifier: "pantry.tools.status")
                                .foregroundStyle(notice.isSaved ? Theme.ink : Theme.warning)
                        }
                    }
                    if model.pending != nil {
                        Section {
                            Button(pantryText("Review pending save")) { sheet = .review }
                                .buttonStyle(PrimaryAction())
                                .accessibilityIdentifier("pantry.tools.pending")
                        }
                    }
                    food
                    stock
                    purchases
                    if offersTonight {
                        Section(pantryText("Dinner")) {
                            NavigationLink { TonightEntry() } label: {
                                PantryRouteLabel(tonightText("Tonight"), systemImage: "fork.knife")
                            }.accessibilityIdentifier("pantry.tonight")
                            ThreeFoodsLink(purchases: model.threeFoodReceiptNames)
                            QuickDinnerButton()
                            if let household { HouseholdTonightLink(household: household) }
                        }
                    }
                    Section {
                        Button { Task { await model.load() } } label: {
                            PantryRouteLabel(pantryText("Refresh pantry"), systemImage: "arrow.clockwise")
                        }.disabled(model.busy).accessibilityIdentifier("pantry.refresh")
                    }
                }
                .accessibilityIdentifier("pantry.tools")
                .modifier(PantryEntryPresentation(model: model, accessAllowed: live, sheet: $sheet,
                    loadsOnAppearance: false, handlesReview: sheet != nil, revealSavedLot: revealSavedLot))
            } else {
                Text(pantryText("Unlock the authorized private workspace to view pantry food."))
            }
        }
        .navigationTitle(pantryText("Pantry tools"))
        .navigationBarTitleDisplayMode(.inline)
        // Keep the destination independent of its row while iOS asks for permission.
        .navigationDestination(isPresented: Binding(get: { countingShelf != nil }, set: { if !$0 { countingShelf = nil } })) {
            if let countingShelf, live { PantryShelfView(model: model, openingAccess: countingShelf) }
        }
        .navigationDestination(isPresented: Binding(get: { checkingDates != nil }, set: { if !$0 { checkingDates = nil } })) {
            if let checkingDates, live { PantryDigestList(model: model, access: checkingDates) }
        }
        .onChange(of: live) { _, allowed in
            if !allowed { sheet = nil; countingShelf = nil; checkingDates = nil }
        }
        .onDisappear { model.dismissConsumptionReceipt() }
        .privacySensitive()
    }

    private var food: some View {
        Section(pantryText("Find or update food")) {
            if recoveredAccess == nil { LeftoverLabelsLink(model: model, origin: origin) }
            if let household {
                NavigationLink {
                    PantryVoiceView(model: model, household: household, origin: origin)
                } label: {
                    PantryRouteLabel(pantryText("Record food I used"), detail: pantryText("Talk or type about pantry food"), systemImage: "waveform")
                }.disabled(!model.canEdit).accessibilityIdentifier("pantry.voiceEntry")
            }
            NavigationLink {
                PantryPackFind(model: model, origin: origin, allowsPackageReview: allowsPackageReview, recoveredAccess: recoveredAccess)
            } label: {
                PantryRouteLabel(pantryText("Find a package I already have"),
                                 detail: pantryText(recoveredAccess == nil ? "Look up food by barcode or name." : "Find by food name"),
                                 systemImage: "magnifyingglass")
            }.accessibilityIdentifier("pantry.findPack")
            Button { sheet = .products } label: {
                PantryRouteLabel(pantryText("Scan products to add"), detail: pantryText("Review the packages before adding food."), systemImage: "barcode.viewfinder")
            }.disabled(!model.canEdit).accessibilityIdentifier("pantry.productBatch")
            NavigationLink {
                PantryCSVImportView(model: model, origin: origin)
            } label: {
                PantryRouteLabel(pantryText("Import from a spreadsheet"), detail: pantryText("Review food from a CSV file."), systemImage: "tablecells")
            }.disabled(!model.canEdit).accessibilityIdentifier("pantry.importCSV")
        }
    }

    private var stock: some View {
        Section(pantryText("Shelves and stock checks")) {
            if let digestAccess, digestAccess.scope.origin == origin, digestAccess.authorized() {
                Button {
                    countingShelf = digestAccess
                } label: {
                    PantryRouteLabel(pantryText("Count one shelf"), detail: pantryText("Check what’s there and correct the amounts."), systemImage: "checklist")
                }.accessibilityIdentifier("pantry.shelfCount")
                Button {
                    checkingDates = digestAccess
                } label: {
                    PantryRouteLabel(pantryText("Use soon"), detail: pantryText("See foods by the check dates you set."), systemImage: "calendar")
                }
                .accessibilityInputLabels([Text(pantryText("Use soon")), Text(pantryText("My check dates"))])
                .accessibilityIdentifier("pantry.allCheckDates")
                NavigationLink {
                    PantryStandingChecksView(scope: digestAccess.scope)
                } label: {
                    PantryRouteLabel(pantryText("Schedule a stock check"), detail: pantryText("Choose when to revisit a shelf."), systemImage: "repeat")
                }.accessibilityIdentifier("pantry.standingChecks")
                NavigationLink {
                    PantryMinimumsView(model: model, scope: digestAccess.scope)
                } label: {
                    PantryRouteLabel(pantryText("Staple minimums"), detail: pantryText("Set how much you like to keep on hand."), systemImage: "slider.horizontal.3")
                }
            }
            if offersStaplePrompts && model.supportsReceiptAliases {
                NavigationLink { PantryStaplesView(model: model) } label: {
                    PantryRouteLabel(pantryText("Running-low staples"), detail: pantryText("See which staples may need a refill."), systemImage: "basket")
                }.accessibilityIdentifier("pantry.staples")
            }
            NavigationLink { PantryNamedPlacesView(model: model, origin: origin) } label: {
                PantryRouteLabel(pantryText("Named pantry places"), detail: pantryText("Label shelves, drawers and other spots."), systemImage: "cabinet")
            }.accessibilityIdentifier("pantry.namedPlaces")
            if recoveredAccess == nil {
                PantryShelfPhotoLink(expectedOrigin: origin, detail: pantryText("Keep a private photo for reference."))
            }
        }
    }

    private var purchases: some View {
        Section(pantryText("Receipts and purchases")) {
            Button { sheet = .prices } label: {
                PantryRouteLabel(pantryText("Receipt history"), detail: pantryText("Reopen past receipts and check prices."), systemImage: pantryReceiptSymbol)
            }.disabled(!model.canEdit).accessibilityIdentifier("pantry.receiptHistory")
            if model.supportsReceiptAliases {
                Button { sheet = .aliases } label: {
                    PantryRouteLabel(pantryText("Saved receipt spellings"), detail: pantryText("See how store abbreviations match your food."), systemImage: "textformat")
                }
                .accessibilityInputLabels([Text(pantryText("Saved receipt spellings"))])
                .accessibilityIdentifier("pantry.savedSpellings")
            }
            if !model.recentPurchases.isEmpty {
                DisclosureGroup {
                    ForEach(model.recentPurchases) { row in
                        Button { sheet = .purchase(row) } label: {
                            VStack(alignment: .leading) {
                                Text(row.reviewedFood.name)
                                Text(pantryFormat("Received %@ on %@", pantryQuantity(row.received),
                                    row.receivedAt.formatted(date: .abbreviated, time: .omitted)))
                                Text(pantryFormat("Batch %@", String(row.id.uuidString.suffix(8))))
                            }.accessibilityElement(children: .combine)
                        }.disabled(!model.canEdit)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("pantry.purchase.\(row.id)")
                    }
                } label: {
                    PantryRouteLabel(pantryText("Choose a recent purchase"), detail: pantryText("Review how much of a purchased batch is left."), systemImage: "bag")
                }.accessibilityIdentifier("pantry.recentPurchases")
            }
        }
    }
}

extension PantryDigestDocument {
    struct HomeCheck {
        let lot: InventoryLot
        let rule: PantryDigestRule

        var location: String { pantryPlacePath(lot.location, lot.namedPlace) }
        var sourceTitle: String {
            pantryText(rule.source == .foodKeeper ? "Storage guide estimate" : "Your check date")
        }
        var dateLabel: String {
            rule.day.date.map {
                $0.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: TimeZone(identifier: rule.day.timeZoneIdentifier) ?? .current))
            } ?? rule.day.iso8601
        }
        var caption: String {
            pantryFormat(rule.source == .foodKeeper ? "Storage guide estimate · %@" : "Your check date · %@", dateLabel)
        }
        func checkTitle(now: Date, zone: TimeZone) -> String {
            if let today = try? MealDay(date: now, timeZoneIdentifier: zone.identifier) {
                if rule.day.iso8601 == today.iso8601 { return pantryText("Check today") }
                if rule.day.iso8601 < today.iso8601 { return pantryFormat("Check from %@", dateLabel) }
            }
            return pantryFormat("Check on %@", dateLabel)
        }
    }

    /// Show a recorded check by the end of the next two local calendar days.
    /// Its source and date are displayed separately from any printed package date.
    func earliestHomeChecks(lots: [InventoryLot], now: Date, zone: TimeZone, location: InventoryLocation? = nil) -> [HomeCheck] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard let horizon = calendar.date(byAdding: .day, value: 2, to: now),
              let lastDay = try? MealDay(date: horizon, timeZoneIdentifier: zone.identifier) else { return [] }
        var current = self
        let scopedLots = lots.filter { $0.source.originID == origin && (location == nil || $0.location == location) }
        current.reconcile(scopedLots)
        guard let day = current.rules.map({ $0.day.iso8601 }).min(), day <= lastDay.iso8601 else { return [] }
        return current.checks(on: day, lots: scopedLots)
    }

    /// The shopper's recorded calendar day stays the same when the device changes zones.
    func checks(on day: String, lots: [InventoryLot]) -> [HomeCheck] {
        let heads = Dictionary(uniqueKeysWithValues: lots.filter { $0.source.originID == origin }.map { ($0.id, $0) })
        return rules.filter { $0.day.iso8601 == day }.compactMap { rule in
            heads[rule.lotID].map { HomeCheck(lot: $0, rule: rule) }
        }.sorted { ($0.lot.name, $0.location, $0.lot.id.uuidString) < ($1.lot.name, $1.location, $1.lot.id.uuidString) }
    }
}

/// Shared canonical lot entry for My Pantry and live pickup readers. A source
/// alias never becomes a new acquisition: every action names this canonical ID.
struct PantryLotEntryView: View {
    @ObservedObject var model: PantryModel
    let lotID: UUID
    let accessAllowed: Bool
    var offersTonight = false
    var availabilityNeedsReview = false
    var household: HouseholdModel? = nil
    var recoveredHistoryAccess: (@MainActor () -> Bool)? = nil
    var originalShelf: PantryDigestScope? = nil
    @State private var sheet: PantrySheet?

    var body: some View {
        PantryLotView(model: model, lotID: lotID, accessAllowed: accessAllowed, offersTonight: offersTonight,
                      availabilityNeedsReview: availabilityNeedsReview, household: household,
                      recoveredHistoryAccess: recoveredHistoryAccess, originalShelf: originalShelf) { sheet = .recount(lotID) }
            .safeAreaInset(edge: .bottom) {
                if accessAllowed, model.pending != nil {
                    Button(pantryText("Review pending save")) { sheet = .review }
                        .buttonStyle(PrimaryAction())
                        .padding(.horizontal)
                } else if accessAllowed, model.phase != .ready, model.phase != .accessDenied {
                    Button(pantryText("Refresh pantry")) { Task { await model.load() } }
                        .frame(minHeight: 44).disabled(model.busy)
                }
            }
            .navigationBarBackButtonHidden(accessAllowed && model.phase != .accessDenied && (model.busy || model.pending != nil))
            .interactiveDismissDisabled(model.busy || model.pending != nil)
            .modifier(PantryEntryPresentation(model: model, accessAllowed: accessAllowed, sheet: $sheet,
                                             availabilityNeedsReview: availabilityNeedsReview))
    }
}

private struct LivePantryHouseholdKey: EnvironmentKey {
    static let defaultValue: HouseholdModel? = nil
}

extension EnvironmentValues {
    var livePantryHousehold: HouseholdModel? {
        get { self[LivePantryHouseholdKey.self] }
        set { self[LivePantryHouseholdKey.self] = newValue }
    }
}

/// Resolves a result by immutable lot ID every time it opens, within its original private scope.
struct PantrySavedLotLink<Label: View>: View {
    @ObservedObject var model: PantryModel
    let lotID: UUID
    let scope: PantryDigestScope
    @Binding var selection: PantrySavedLotRoute?
    @ViewBuilder var label: () -> Label
    @Environment(\.pantryDigestAccess) private var access

    var body: some View {
        if let access, access.scope == scope, access.authorized(),
           model.snapshot?.state.workspaceID == scope.origin {
            Button {
                guard access.authorized(), model.snapshot?.state.workspaceID == scope.origin else { return }
                selection = PantrySavedLotRoute(lotID: lotID, opening: access)
            } label: {
                HStack {
                    label()
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.secondary).accessibilityHidden(true)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

struct PantrySavedLotRoute: Hashable {
    let lotID: UUID
    let opening: PantryDigestAccess
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.lotID == rhs.lotID && lhs.opening.scope == rhs.opening.scope }
    func hash(into hasher: inout Hasher) {
        hasher.combine(lotID)
        hasher.combine(opening.scope.origin)
        hasher.combine(opening.scope.owner)
    }
}

extension View {
    // Present from the source screen so nested scans keep their place and a refreshing row can disappear.
    func pantrySavedLotNavigation(model: PantryModel, selection: Binding<PantrySavedLotRoute?>) -> some View {
        navigationDestination(item: selection) { route in
            PantrySavedLotDestination(model: model, lotID: route.lotID, opening: route.opening)
        }
    }
}

private struct PantrySavedLotDestination: View {
    @ObservedObject var model: PantryModel
    let lotID: UUID
    let opening: PantryDigestAccess
    @Environment(\.livePantryHousehold) private var household
    @Environment(\.pantryDigestAccess) private var access
    @Environment(\.scenePhase) private var scene
    @State private var verified = false
    @State private var unavailable = false

    private struct VerificationAccess: Equatable {
        let holdsRoute: Bool
        let authorized: Bool
    }

    private var authorized: Bool {
        opening.authorized() && access?.scope == opening.scope && access?.authorized() == true && model.snapshot?.state.workspaceID == opening.scope.origin
    }

    private var holdsRoute: Bool {
        authorized || (scene == .inactive && opening.retainsPresentation() && access?.scope == opening.scope) ||
            (scene == .active && model.busy && opening.awaitingSnapshot() &&
            model.snapshot?.state.workspaceID == opening.scope.origin && (access == nil || access?.scope == opening.scope))
    }

    var body: some View {
        ZStack {
            if !holdsRoute || unavailable {
                Text(pantryText("This saved batch is no longer available."))
            } else if verified {
                PantryLotEntryView(model: model, lotID: lotID, accessAllowed: holdsRoute,
                                   offersTonight: household != nil, household: household, originalShelf: opening.scope)
                    .opacity(authorized ? 1 : 0)
                    .accessibilityHidden(!authorized)
                    .allowsHitTesting(authorized)
                    .overlay { if !authorized { ProgressView(pantryText("Working…")) } }
            } else {
                ProgressView(pantryText("Working…"))
            }
        }
        .privacySensitive()
        // A permission prompt can keep this destination mounted before its first read.
        // Verify on authorization return even when the route stayed mounted throughout.
        .task(id: VerificationAccess(holdsRoute: holdsRoute, authorized: authorized)) {
            guard holdsRoute else { verified = false; unavailable = true; return }
            guard !verified, authorized else { return }
            unavailable = false
            guard let lot = model.snapshot?.lots.first(where: { $0.id == lotID }) else {
                unavailable = true
                return
            }
            do {
                try await model.verifyDigestLot(lot, origin: opening.scope.origin)
                guard !Task.isCancelled, authorized else { return }
                verified = true
            } catch {
                if !Task.isCancelled { unavailable = true }
            }
        }
    }
}

/// Shared manual acquisition entry. Pending recovery is shown before another
/// batch can be entered; the repository retains the exact original command.
struct PantryAddFoodEntryView: View {
    @ObservedObject var model: PantryModel
    let accessAllowed: Bool
    var reviewedFood: PantryReviewedFood? = nil
    let refreshContext: () async -> Void
    @State private var sheet: PantrySheet?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if accessAllowed, model.phase == .ready, model.pending == nil, !model.requiresFreshReview {
                PantryFoodEditor(model: model, lotID: nil, accessAllowed: accessAllowed, reviewedFood: reviewedFood)
            } else {
                WorkingForm {
                    Text(accessAllowed ? pantryPhase(model.phase)
                         : pantryText("Unlock the authorized private workspace to view pantry food."))
                    if accessAllowed {
                        if let notice = model.notice { Text(pantryNotice(notice)) }
                        if model.pending != nil {
                            Button(pantryText("Review pending save")) { sheet = .review }.frame(minHeight: 44)
                        }
                        if model.phase != .accessDenied {
                            Button(pantryText("Refresh pantry")) {
                                Task {
                                    if model.pending == nil { await refreshContext() }
                                    else { await model.load() }
                                }
                            }.frame(minHeight: 44).disabled(model.busy)
                        }
                        if model.busy { ProgressView(pantryText("Working…")) }
                    }
                }
            }
        }
        .navigationTitle(typeSize.isAccessibilitySize && accessAllowed && model.phase == .ready && model.pending == nil && !model.requiresFreshReview
                         ? "" : pantryText("Add food"))
        .privacySensitive()
        .navigationBarBackButtonHidden(model.busy || model.pending != nil)
        .interactiveDismissDisabled(model.busy || model.pending != nil)
        .modifier(PantryEntryPresentation(model: model, accessAllowed: accessAllowed, sheet: $sheet,
            handlesReview: sheet != nil || model.review.map { PantrySheet.add.ownsReview($0.command) } == true,
            didSave: { dismiss() }))
    }
}

/// One lifecycle keeps add/recount/review behavior and access-loss redaction the
/// same regardless of the reader that opened a lot.
struct PantryEntryPresentation: ViewModifier {
    @ObservedObject var model: PantryModel
    let accessAllowed: Bool
    @Binding var sheet: PantrySheet?
    var holdsLoadedReview: () -> Bool = { false }
    // A directory shares its already loaded shell model with the shelf.
    var loadsOnAppearance = true
    // The list owns its add and purchase sheets. A pushed lot owns its own actions.
    var handlesReview = true
    var availabilityNeedsReview = false
    var recipePreview: String? = nil
    var revealSavedLot: (UUID) -> Void = { _ in }
    var didSave: () -> Void = {}
    @State private var lotToReveal: UUID?
    @State private var editorReviewLotID: UUID?

    // SwiftUI clears the binding before dismissal finishes. Keep only the
    // editor route for that transition, never a review or inventory snapshot.
    private struct Presentation: Identifiable {
        let id: String
        let generation: UUID
        let editor: PantrySheet?
    }

    private var presentation: Binding<Presentation?> {
        Binding(get: {
            guard accessAllowed, model.phase != .accessDenied, let sheet else { return nil }
            return Presentation(id: sheet.id, generation: model.generation, editor: sheet.isFoodEditor ? sheet : nil)
        }, set: { value in
            guard value == nil else { return }
            if model.pending == nil, let review = model.review, sheet?.ownsReview(review.command) == true {
                model.cancelReview()
            }
            sheet = nil
        })
    }

    func body(content: Content) -> some View {
        content
        .task(id: accessAllowed && loadsOnAppearance) {
            if !accessAllowed { sheet = nil }
            if loadsOnAppearance { await model.loadOnAppearance(accessAllowed: accessAllowed, holdsLoadedReview: holdsLoadedReview()) }
        }
        .onChange(of: accessAllowed) { _, allowed in
            if !allowed { sheet = nil; model.accessLost() }
        }
        .onChange(of: model.review?.command.id) { _, id in
            guard let id, accessAllowed, handlesReview, let command = model.review?.command, command.id == id else { return }
            if let sheet {
                guard sheet.isFoodEditor, sheet.ownsReview(command) else { return }
                editorReviewLotID = command.lotID
            } else { sheet = .review }
        }
        .onChange(of: model.savedLotID) { _, id in
            guard let id, accessAllowed, handlesReview else { return }
            // A standalone review can also recover an interrupted save.
            if let sheet, sheet.id != "review" {
                guard sheet.isFoodEditor, editorReviewLotID == id else { return }
            }
            lotToReveal = id
            sheet = nil
            didSave()
        }
        .onChange(of: model.phase) { _, phase in
            if phase == .accessDenied { sheet = nil }
        }
        .sheet(item: presentation, onDismiss: {
            editorReviewLotID = nil
            if let id = lotToReveal, accessAllowed { revealSavedLot(id) }
            lotToReveal = nil
        }) { opened in
            if accessAllowed, model.phase != .accessDenied, opened.generation == model.generation,
               let route = sheet ?? (model.phase == .ready ? opened.editor : nil) {
                NavigationStack {
                    if #available(iOS 18, *) {
                        sheetContent(route).navigationDestination(isPresented: reviewingEntry) { entryReview }
                    } else if case .recount = route {
                        // A recount may already be two sheets deep in a recipe. Keep review in that editor.
                        sheetContent(route).navigationDestination(isPresented: reviewingEntry) { entryReview }
                    } else {
                        // On iOS 17 a push between the two observed forms can spin in layout.
                        // Present review separately to preserve the draft beneath it.
                        sheetContent(route).sheet(isPresented: reviewingEntry) { NavigationStack { entryReview } }
                    }
                }
                .allowsHitTesting(sheet != nil)
                .accessibilityHidden(sheet == nil)
            }
        }
    }

    // The scan can open a batch and record a use inside this editor.
    // Only a manual stock edit belongs on the editor's review screen.
    private var reviewingEntry: Binding<Bool> {
        Binding(get: {
            guard accessAllowed, model.phase != .accessDenied else { return false }
            // A successful save closes the entire editor. Avoid also popping
            // its review to the form underneath during the sheet animation.
            if #available(iOS 18, *), model.pending == nil, let editorReviewLotID,
               model.savedLotID == editorReviewLotID, sheet == nil || sheet?.isFoodEditor == true { return true }
            guard let sheet, sheet.isFoodEditor else { return false }
            if let pending = model.pending { return pending.consumption == nil && sheet.ownsReview(pending.command) }
            guard let review = model.review else { return false }
            return sheet.ownsReview(review.command)
        }, set: { shown in
            if !shown, let sheet, sheet.isFoodEditor, let review = model.review, sheet.ownsReview(review.command) {
                model.cancelReview()
            }
        })
    }

    private var entryReview: some View {
        PantryReviewView(model: model, accessAllowed: accessAllowed, availabilityNeedsReview: availabilityNeedsReview,
                         returnsToFoodEditor: true, recipePreview: recipePreview)
    }

    @ViewBuilder private func sheetContent(_ value: PantrySheet) -> some View {
        switch value {
        case .found(let shelf): PantryFoodEditor(model: model, lotID: nil, accessAllowed: accessAllowed, sourceShelf: shelf, finishScan: { _ in sheet = nil })
        case .add: PantryFoodEditor(model: model, lotID: nil, accessAllowed: accessAllowed, finishScan: finishProductScan)
        case .recount(let id): PantryFoodEditor(model: model, lotID: id, accessAllowed: accessAllowed)
        case .purchase(let row): PantryFoodEditor(model: model, lotID: row.id, accessAllowed: accessAllowed, purchase: row)
        case .products:
            if let state = model.snapshot?.state {
                PantryProductBatchView(model: model, workspaceID: state.workspaceID, didFinishWithLot: finishProductScan)
            }
        case .receipt: PantryReceiptEntry(model: model, didFinishWithLot: { lotToReveal = $0 })
        case .resumeReceipt(let route):
            ResumedReceiptEntry(model: model, route: route, didFinishWithLot: { lotToReveal = $0 })
        case .aliases: PantryReceiptAliasList(model: model)
        case .prices: PantryReceiptHistory(model: model)
        case .review: PantryReviewView(model: model, accessAllowed: accessAllowed,
                                       availabilityNeedsReview: availabilityNeedsReview, recipePreview: recipePreview)
        }
    }

    private func finishProductScan(_ lotID: UUID) {
        lotToReveal = lotID
        sheet = nil
    }
}

/// The shelf index keeps the current count with its food. Full history and batch identifiers stay in detail.
private struct PantryShelfLotLabel: View {
    let lot: InventoryLot
    let availability: InventoryLotAvailability?
    let distinguishesBatches: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let quantity = lot.count.quantity {
                let amount = Text(pantryBatchQuantity(quantity)).font(.body.weight(.medium))
                    .monospacedDigit().foregroundStyle(Theme.action)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        name.fixedSize()
                        Spacer(minLength: 0)
                        amount.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) { name; amount }
                }
            } else {
                name
                Text(verbatim: pantryCount(lot.count, estimate: lot.countWording))
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let availability, availability.issues.isEmpty, let held = availability.held, held.amount > .zero {
                Text(pantryFormat("%@ reserved · %@ available", pantryBatchQuantity(held), pantryBatchQuantity(availability.free)))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            } else if availability == nil || (availability?.issues.isEmpty == false && availability?.issues != [.countUnknown]) {
                Text(pantryText("Availability needs review. Unknown food is not counted as free."))
                    .font(.subheadline).foregroundStyle(Theme.warning)
            }
            if distinguishesBatches {
                Text(lot.packageBatchLabel).font(.caption).foregroundStyle(Theme.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var name: some View {
        Text(verbatim: lot.name).font(Theme.editorialFont(.headline)).foregroundStyle(Theme.ink)
    }

}

private func onlyNeedsRecount(_ lot: InventoryLot, _ availability: InventoryLotAvailability?) -> Bool {
    lot.countWording != nil && availability?.issues == [.countUnknown]
}

/// Identifies the physical batch when an editor or history screen has its own navigation title.
struct PantryBatchHeading: View {
    let lot: InventoryLot
    var showsBatchIdentifier = true
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let location = pantryPlacePath(lot.location, lot.namedPlace)
        HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize {
                PantrySectionIcon(lot.location.batchSymbol)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: lot.name).marketJournalTitle(.title2)
                Text(verbatim: showsBatchIdentifier ? location + " · " + lot.packageBatchLabel : location)
                    .font(.subheadline).monospacedDigit().foregroundStyle(Theme.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }
}

extension InventoryLocation {
    var batchSymbol: String {
        switch self {
        case .cupboard: "cabinet"
        case .fridge: "refrigerator"
        case .freezer: "snowflake"
        }
    }
}

struct PantryLotSummary: View {
    let lot: InventoryLot
    let availability: InventoryLotAvailability?
    var availabilityNeedsReview = false
    var addedAsOnePackage = false
    private var canRecountForMeals: Bool { !availabilityNeedsReview && onlyNeedsRecount(lot, availability) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: lot.name).font(Theme.editorialFont(.title2)).foregroundStyle(Theme.ink)
            if addedAsOnePackage {
                Text(pantryText("Added as 1 package")).font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary)
            }
            Text(addedAsOnePackage && lot.count == .unknown
                 ? pantryText("Usable amount unknown") : pantryBatchCount(lot.count, estimate: lot.countWording))
                .font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(Theme.action)
            if availabilityNeedsReview || availability == nil || availability?.issues.contains(where: { $0 != .countUnknown }) == true {
                Label(pantryText("Availability needs review. Unknown food is not counted as free."), systemImage: "questionmark.circle")
                    .font(.subheadline).foregroundStyle(Theme.warning)
            }
            if canRecountForMeals || availabilityNeedsReview || availability?.held?.amount != .zero {
                Divider().accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 24) { allocation }.fixedSize(horizontal: true, vertical: true)
                    VStack(alignment: .leading, spacing: 10) { allocation }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pantryPaper()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pantry.lotSummary")
    }

    @ViewBuilder private var allocation: some View {
        allocationFact("Reserved", value: pantryBatchQuantity(availability?.held))
        allocationFact("Available for other meals", value: canRecountForMeals
                       ? pantryText("Recount to check") : pantryBatchQuantity(availabilityNeedsReview ? nil : availability?.free))
    }

    private func allocationFact(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(pantryText(title)).font(.subheadline).foregroundStyle(Theme.secondary)
            Text(value).font(.headline).monospacedDigit()
        }
    }
}

private struct PantryLotView: View {
    @Environment(\.pantryDigestAccess) private var digestAccess
    @ObservedObject var model: PantryModel
    let lotID: UUID
    let accessAllowed: Bool
    var offersTonight = false
    var availabilityNeedsReview = false
    var household: HouseholdModel?
    var recoveredHistoryAccess: (@MainActor () -> Bool)?
    var originalShelf: PantryDigestScope? = nil
    let recount: () -> Void
    @FocusState private var reservationAmountFocused: Bool
    @AccessibilityFocusState private var resultFocused: Bool
    @State private var initialPlacement: PantryRepository.InitialPlacement?
    private var lot: InventoryLot? { accessAllowed ? model.snapshot?.lots.first { $0.id == lotID } : nil }

    private func observationTitle(_ lot: InventoryLot) -> String {
        if let initialPlacement, initialPlacement.observationID == lot.observationID {
            return pantryFormat("Added to %@", pantryPlacePath(initialPlacement.location, initialPlacement.namedPlace))
        }
        return pantryText(lot.count.quantity != nil ? "Last quantity confirmation" : "Last recorded observation")
    }

    private func observationDate(_ lot: InventoryLot) -> Date {
        if let initialPlacement, initialPlacement.observationID == lot.observationID { return initialPlacement.addedAt }
        return lot.confirmedAt
    }
    var body: some View {
        WorkingForm {
            if let lot {
                Section {
                    PantryLotSummary(lot: lot, availability: model.snapshot?.availability.lots.first { $0.id == lotID },
                                     availabilityNeedsReview: availabilityNeedsReview,
                                     addedAsOnePackage: model.snapshot?.singlePackageIntakes.contains(lot.id) == true)
                        .listRowInsets(EdgeInsets())
                    PantryStorageReadout(value: pantryPlacePath(lot.location, lot.namedPlace))
                        .accessibilityIdentifier("pantry.lotLocation." + lot.id.uuidString)
                    if let estimate = model.snapshot?.latestEstimates[lot.id], let wording = estimate.countWording {
                        DisclosureGroup(pantryText("Last reported estimate")) {
                            Text(verbatim: wording).font(.body.weight(.medium)).textSelection(.enabled)
                            Text(estimate.observedAt.formatted(date: .abbreviated, time: .shortened))
                        }
                        .accessibilityIdentifier("pantry.estimateEvidence")
                    }
                    LabeledContent {
                        Text(observationDate(lot).formatted(date: .abbreviated, time: .shortened))
                    } label: {
                        JournalSourceLabel(kind: .pantryCount, title: observationTitle(lot))
                    }
                    .accessibilityIdentifier("pantry.observationDate")
                    .task(id: model.snapshot?.state.revision) {
                        initialPlacement = nil
                        if lot.count == .unknown, let basis = model.snapshot?.state {
                            let placement = try? await model.initialPlacement(of: lot, basis: basis)
                            if !Task.isCancelled { initialPlacement = placement }
                        }
                    }
                    if let source = lot.spreadsheetRow { PantrySpreadsheetEvidenceView(evidence: source) }
                    if let opened = lot.openedAt {
                        LabeledContent(pantryText("Opened"), value: opened.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let access = digestAccess, access.scope.origin == model.snapshot?.state.workspaceID,
                       access.canPresent(), lot.count.quantity?.amount != .zero {
                        PantryCheckDayLink(model: model, access: access, lot: lot)
                    }
                }
                if let household, let origin = model.snapshot?.state.workspaceID {
                    Section {
                        NavigationLink {
                            PantryVoiceView(model: model, household: household, origin: origin, startingLot: lot)
                        } label: {
                            PantryRouteLabel(pantryText("Used some"), systemImage: "fork.knife")
                        }
                        .disabled(!model.canEdit || lot.count.quantity?.amount == .zero)
                        .accessibilityIdentifier("pantry.voiceUsedSome")
                        if let digestAccess, digestAccess.scope.origin == origin, digestAccess.authorized() {
                            PantryUsageHistoryView(model: model, lotID: lot.id, origin: origin,
                                                  authorized: digestAccess.authorized, showsLink: true)
                        }
                    }
                } else if let recoveredHistoryAccess, recoveredHistoryAccess(), let origin = model.snapshot?.state.workspaceID {
                    PantryUsageHistoryView(model: model, lotID: lot.id, origin: origin,
                                          authorized: recoveredHistoryAccess, showsLink: true)
                }
                Section {
                    Button(action: recount) {
                        let title = pantryText(lot.count.quantity == nil ? "Record how much is left" : "Recount food")
                        JournalActionLabel(title, systemImage: "list.bullet.clipboard")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("pantry.recount")
                    DisclosureGroup {
                        Text(pantryText("Have enough and Some left replace the old count with an unknown amount. Reservations stay protected and may need review."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                        action("Have enough", .haveEnough)
                        action("Some left", .someLeft)
                    } label: {
                        Text(pantryText("Update without a measurement")).fixedSize(horizontal: false, vertical: true)
                    }
                    .disclosureGroupStyle(LabeledFormDisclosureStyle(identifier: "pantry.unmeasuredCount"))
                } header: {
                    Text(pantryText("Check what is left")).marketJournalTitle(.title3)
                } footer: {
                    Text(pantryText("Checking the amount does not record a use."))
                }.disabled(!model.canEdit)
                if let access = digestAccess, access.scope.origin == model.snapshot?.state.workspaceID, access.canPresent() {
                    PantryPackageDateSection(model: model, lot: lot, access: access, store: PantryDigestStore.shared.packageDates)
                }
                if let access = digestAccess, access.authorized(), access.scope.origin == lot.source.originID,
                   let doc = try? PantryDigestStore.shared.document(access.scope),
                   let seen = doc.presence?.first(where: { $0.lotID == lot.id }) {
                    LabeledContent(pantryText("Last seen on shelf"), value: seen.date.formatted(date: .abbreviated, time: .shortened))
                }
                if let source = lot.splitFromLotID {
                    LabeledContent(pantryText("Split from batch"), value: String(source.uuidString.suffix(8)))
                    if let access = digestAccess, access.authorized(), access.scope.origin == lot.source.originID,
                       let date = try? PantryDigestStore.shared.packageDates.inherited(access.scope, lot: lot, among: model.snapshot?.lots ?? []) {
                        if let chosen = date.verifiedDay { LabeledContent(date.sourceLabel, value: dinnerDay(chosen)) }
                        if let original = date.originalPrintedWording {
                            LabeledContent(pantryText("Original printed wording"), value: original)
                        }
                    }
                    Text(pantryText("Review storage guidance for the new location."))
                }
                PantryLotFoodKeeperSection(model: model, lot: lot, accessAllowed: accessAllowed)
                if offersTonight, let originID = model.snapshot?.state.workspaceID {
                    NavigationLink {
                        TonightEntry(batch: .init(originID: originID, lotID: lot.id), pantryDiscovery: true)
                    } label: {
                        PantryRouteLabel(tonightText("Find meals that use this batch"), detail: lot.name, systemImage: "fork.knife")
                    }.accessibilityIdentifier("pantry.batch.meals")
                }
                PantryReservationSection(model: model, lot: lot, availabilityNeedsReview: availabilityNeedsReview,
                                        amountFocus: $reservationAmountFocused)
                    .id(lot.id)
                Section {
                    action("Opened now", .opened, symbol: "shippingbox").accessibilityIdentifier("pantry.opened")
                    if let origin = model.snapshot?.state.workspaceID {
                        NavigationLink {
                            PantryNamedPlacesView(model: model, origin: origin, initialLot: lot)
                        } label: {
                            PantryRouteLabel(pantryText("Change shelf or drawer"), detail: pantryPlacePath(lot.location, lot.namedPlace), systemImage: "cabinet")
                        }.accessibilityIdentifier("pantry.lot.place")
                    }
                    ForEach(InventoryLocation.allCases.filter { $0 != lot.location }, id: \.self) { location in
                        Button {
                            Task { await model.prepare(lotID: lotID, action: .move(location)) }
                        } label: {
                            Label(pantryFormat("Move to %@", pantryLocationName(location)), systemImage: location.batchSymbol)
                                .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("pantry.move." + location.rawValue)
                    }
                } header: {
                    Text(pantryText("Whole batch")).marketJournalTitle(.title3)
                } footer: {
                    Text(pantryText(lot.namedPlace == nil
                        ? "After moving food, check the storage guide again."
                        : "Moving to another storage type clears this shelf or drawer. Check the storage guide again."))
                }
                .disabled(!model.canEdit)
                Section {
                    PantryPortionControls(model: model, lot: lot, allowSplit: !availabilityNeedsReview)
                        // A saved adjustment starts a fresh draft. Cancelling review keeps its input.
                        .id(lot.revision)
                    action("Used up", .usedUp, symbol: "checkmark.circle").disabled(lot.count.quantity?.amount == .zero)
                } header: {
                    Text(pantryText("Batch action")).marketJournalTitle(.title3)
                }.disabled(!model.canEdit)
                DisclosureGroup(pantryText("Batch details")) {
                    LabeledContent(pantryText("Batch"), value: String(lot.id.uuidString.suffix(8)))
                    LabeledContent(observationTitle(lot),
                                   value: observationDate(lot).formatted(date: .abbreviated, time: .shortened))
                }
                if let notice = model.notice { Text(pantryNotice(notice)).accessibilityFocused($resultFocused) }
            } else if !accessAllowed || model.phase == .accessDenied,
                      let originalShelf, let digestAccess,
                      digestAccess.scope == originalShelf, digestAccess.authorized() {
                // A fresh read is available to this same adult and workspace. Keep the
                // expired item redacted and send the shopper back through the native shelf.
                Text(pantryText("Use Back to return to My Pantry and open the item again."))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("pantry.lot.returnGuidance")
            } else if !accessAllowed {
                Text(pantryText("Unlock the authorized private workspace to view pantry food."))
            } else if model.phase != .ready {
                Text(pantryPhase(model.phase))
                if model.busy { ProgressView(pantryText("Working…")) }
            } else { Text(pantryText("This food is unavailable. Return to My Pantry and refresh.")) }
        }
        .keyboardDoneAction(visible: reservationAmountFocused, title: pantryText("Done"), identifier: "pantry.reservationAmountDone") {
            reservationAmountFocused = false
        }
        .navigationTitle(lot?.name ?? pantryText("Pantry food"))
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: model.notice) { _, notice in if notice?.isSaved == true { resultFocused = true } }
        .privacySensitive()
    }
    private func action(_ title: String, _ action: PantryModel.Action, symbol: String? = nil) -> some View {
        Button {
            Task { await model.prepare(lotID: lotID, action: action) }
        } label: {
            if let symbol {
                Label(pantryText(title), systemImage: symbol).frame(minHeight: 44)
            } else {
                Text(pantryText(title)).frame(minHeight: 44)
            }
        }
        .accessibilityLabel(pantryText(title))
    }
}

private struct PantryStorageReadout: View {
    let value: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let title = pantryText("Storage location")
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline).foregroundStyle(Theme.secondary)
                Text(verbatim: value)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            LabeledContent(title, value: value)
        }
    }
}

private struct PantryFoodEditor: View {
    @ObservedObject var model: PantryModel
    let lotID: UUID?
    let accessAllowed: Bool
    var reviewedFood: PantryReviewedFood? = nil
    var purchase: PantryRecentPurchase? = nil
    var sourceShelf: PantryShelfCount? = nil
    @Environment(\.pantryDigestAccess) private var shelfAccess
    var finishScan: ((UUID) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    private struct ProductScan: Identifiable { let id: UUID }
    @State private var productScan: ProductScan?
    @State private var initialized = false
    @State private var existingFoodID: UUID?
    @State private var name = ""
    @State private var amount = ""
    @State private var chosenUnit: UnitOfMeasure?
    @State private var chosenPlace: PantryPlace?
    @State private var acceptedBatchDetails: PantryRepeatBatchDetails?
    private var unit: UnitOfMeasure { chosenUnit ?? acceptedBatchDetails?.unit ?? .count }
    private var place: PantryPlace? { chosenPlace ?? acceptedBatchDetails?.place }
    @State private var checkedAmount = false
    private enum Field { case name, amount }
    @FocusState private var editing: Field?
    @Environment(\.scenePhase) private var scenePhase
    @State private var keyboardVisible = false
    @State private var pendingPlace: UUID?
    @State private var choosingPlace = false
    @AccessibilityFocusState private var amountErrorFocused: Bool
    @AccessibilityFocusState private var placeFocused: Bool
    @State private var choosingUnit = false
    @State private var returningFromReview = false
    @AccessibilityFocusState private var amountFocused: Bool

    private var lot: InventoryLot? { lotID.flatMap { id in model.snapshot?.lots.first { $0.id == id } } }
    private var lots: [InventoryLot] { model.snapshot?.lots ?? [] }
    private var canChooseFood: Bool { lotID == nil && reviewedFood == nil }
    private var canChoosePlace: Bool { lotID == nil || purchase != nil }
    private var placeAvailable: Bool {
        accessAllowed && model.phase == .ready && canChoosePlace && productScan == nil && !choosingUnit
    }

    private func openPlacePicker() {
        guard placeAvailable, pendingPlace == nil, !choosingPlace else { return }
        if keyboardVisible {
            pendingPlace = UUID()
            editing = nil
        } else {
            editing = nil
            choosingPlace = true
        }
    }

    private func finishKeyboardDismissal(_ request: UUID) {
        guard pendingPlace == request else { return }
        pendingPlace = nil
        guard placeAvailable, scenePhase == .active, editing == nil else { return }
        choosingPlace = true
    }

    // Recent purchases can change physical zone only. Returning to the original
    // zone preserves the remembered place, just as the inventory revision does.
    private var placeSelection: Binding<PantryPlace?> {
        Binding(get: { place }, set: { choice in
            guard placeAvailable else { return }
            if purchase != nil, let lot, choice?.location == lot.location {
                chosenPlace = PantryPlace(location: lot.location, namedPlace: lot.namedPlace)
            } else {
                chosenPlace = choice
            }
        })
    }
    private var isRecount: Bool { lotID != nil && purchase == nil }
    private var isBlank: Bool { amount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var invalidAmount: Bool {
        amount.utf8.count > 64 || (!isBlank && (try? DinnerEntry.quantity(amount, unit: unit)) == nil)
    }
    private var hasFood: Bool {
        if lotID != nil { return lot != nil }
        if reviewedFood != nil { return true }
        if let existingFoodID { return lots.contains { $0.foodID == existingFoodID } }
        return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var needsPlace: Bool { canChoosePlace && place == nil }
    private var placePrompt: String { pantryTodayText("Choose a storage place to continue.") }
    private var canReview: Bool {
        accessAllowed && model.canEdit && hasFood && pendingPlace == nil && !choosingPlace
            && !needsPlace && (!isRecount || !isBlank)
    }

    // A nested scan can close a pristine add sheet, but must never discard a manual draft.
    private var finishScanFromEmptyEditor: ((UUID) -> Void)? {
        guard name.isEmpty, amount.isEmpty, existingFoodID == nil, unit == .count,
              place == sourceShelf?.defaultPlace else { return nil }
        return finishScan
    }

    private var editorTitle: String {
        pantryText(purchase != nil ? "Review recent purchase" : isRecount ? "Recount food" : "Add food")
    }

    private var compactEditorTitle: String {
        purchase == nil && !isRecount ? pantryTodayText("Add food") : editorTitle
    }

    private func selectExistingFood(_ foodID: UUID?) {
        if foodID != existingFoodID { acceptedBatchDetails = nil }
        existingFoodID = foodID
    }

    private var repeatBatchOffer: PantryRepeatBatchDetails? {
        guard let existingFoodID, sourceShelf == nil, name.isEmpty, amount.isEmpty,
              chosenUnit == nil, chosenPlace == nil, acceptedBatchDetails == nil,
              model.canEdit, let snapshot = model.snapshot else { return nil }
        return PantryRepeatBatchDetails(foodID: existingFoodID, lots: snapshot.lots, receiptAcquiredLots: snapshot.receiptAcquiredLots)
    }

    private var batchChoice: some View {
        NavigationLink {
            PantryBatchFoodChoices(model: model, selection: Binding(get: { existingFoodID }, set: selectExistingFood))
        } label: {
            if let existingFoodID {
                PantryRouteLabel(lots.first { $0.foodID == existingFoodID }?.name ?? pantryText("Food unavailable"),
                                  detail: pantryText("New batch"), systemImage: "square.stack")
            } else {
                PantryRouteLabel(pantryText("Add another batch"), detail: pantryText("Choose a food already in My Pantry"),
                                  systemImage: "square.stack")
            }
        }
        .accessibilityIdentifier("pantry.chooseExistingFood")
    }

    @ViewBuilder private var identity: some View {
        if let purchase {
            Text(verbatim: purchase.reviewedFood.name).marketJournalTitle(.title2)
            LabeledContent(pantryText("Received quantity"), value: pantryQuantity(purchase.received))
        } else if let lot {
            PantryBatchHeading(lot: lot)
            LabeledContent(pantryText("Previously recorded"), value: pantryBatchCount(lot.count, estimate: lot.countWording))
        } else if let reviewedFood {
            WorkingRecordHeading(reviewedFood.name, detail: pantryText("New batch"), systemImage: "shippingbox")
        } else if existingFoodID != nil {
            batchChoice
            if let details = repeatBatchOffer {
                Button {
                    guard repeatBatchOffer == details else { return }
                    acceptedBatchDetails = details
                } label: {
                    JournalActionLabel(pantryFormat("Use previous unit and place: %1$@ · %2$@", pantryEntryUnit(details.unit),
                                                    details.place.path), systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("pantry.usePreviousUnitAndPlace")
            }
        } else {
            WorkingField(pantryText("Food name")) {
                TextField("", text: $name, prompt: Text(pantryText(typeSize.isAccessibilitySize ? "Apples" : "For example, apples"))
                    .foregroundStyle(Theme.secondary))
                    .font(Theme.editorialFont(.title3, weight: .medium))
                    .textFieldStyle(WorkingInputStyle())
                    .focused($editing, equals: .name)
                    .submitLabel(.done)
                    .onSubmit { editing = nil }
                    .accessibilityIdentifier("pantry.foodName")
            }
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { editing = .name })
        }
        if needsPlace {
            Text(verbatim: placePrompt)
                .font(.subheadline).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("pantry.place.required")
        }
    }

    // Keep typed fractions, decimals and other measures wholly under the shopper’s control.
    private var wholeCount: Int? {
        guard unit == .count else { return nil }
        if amount.isEmpty { return 0 }
        guard let count = Int(amount), count >= 0, String(count) == amount else { return nil }
        return count
    }

    private func countButton(_ count: Int, increment: Bool) -> some View {
        let enabled = increment ? count < Int.max : count > 0
        return Button {
            guard enabled else { return }
            amount = String(increment ? count + 1 : count - 1)
        } label: {
            Image(systemName: increment ? "plus" : "minus")
                .font(.system(size: 19, weight: .semibold))
                .frame(width: 44, height: 44)
                .foregroundStyle(enabled ? Theme.onSelection : Theme.secondary)
                .background(enabled ? Theme.selection : Theme.surface, in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(pantryText(increment ? "Add one" : "Subtract one"))
        .accessibilityValue(isBlank ? pantryText("Amount unknown") : pantryBatchQuantity(try? DinnerEntry.quantity(amount, unit: unit)))
        .accessibilityIdentifier(increment ? "pantry.addOne" : "pantry.subtractOne")
    }

    private var amountField: some View {
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                          : AnyLayout(HStackLayout(alignment: .bottom, spacing: 10))
        return layout {
            WorkingField(pantryText(isRecount || purchase != nil ? "Amount remaining" : "Amount, if known")) {
                TextField("", text: $amount, prompt: Text(pantryText(unit == .count ? "e.g. 2" : "For example, 1/2"))
                    .foregroundStyle(Theme.secondary))
                    .font(.body.monospacedDigit())
                    .textFieldStyle(WorkingInputStyle())
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($editing, equals: .amount)
                    .submitLabel(.done)
                    .onSubmit { editing = nil }
                    .accessibilityIdentifier("pantry.amount")
                    .accessibilityFocused($amountFocused)
            }
            // iOS 17 includes the caption in the editable row's accessibility frame.
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { editing = .amount })
            if let wholeCount {
                HStack(spacing: 8) {
                    countButton(wholeCount, increment: false)
                    countButton(wholeCount, increment: true)
                }
                .padding(.vertical, 3)
            }
        }
        .id(Field.amount)
    }

    @ViewBuilder private var amountHelp: some View {
        if checkedAmount && invalidAmount {
            Text(pantryAmountHelp(amount, allowBlank: !isRecount))
                .foregroundStyle(Theme.error)
                .accessibilityIdentifier("pantry.amountError")
                .accessibilityFocused($amountErrorFocused)
        } else {
            Text(pantryText(isRecount ? "Enter the total left in this batch. Enter 0 if none is left." :
                                "Leave blank if unsure. Enter 0 if none is left."))
        }
    }

    private var entryFields: some View {
        Section {
            // At accessibility sizes the two fields need independent scrolling and focus.
            if canChooseFood && existingFoodID == nil && !typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    identity
                    amountField
                }
                .pantryPaper()
                .listRowInsets(EdgeInsets())
            } else {
                identity
                amountField.pantryPaper().listRowInsets(EdgeInsets())
            }
        } footer: {
            amountHelp.fixedSize(horizontal: false, vertical: true)
        }
    }

    private var unitAndPlace: some View {
        Section {
            if purchase != nil {
                LabeledContent(pantryText("Unit"), value: pantryEntryUnit(unit))
            } else {
                PantryUnitPicker(selection: unit, id: "pantry.foodUnit") {
                    // Resign the field before navigation so the keyboard stays down on return.
                    editing = nil
                    choosingUnit = true
                }
            }
            if canChoosePlace && editing == nil {
                PantryPlaceButton(selection: place, id: "pantry.foodLocation", action: openPlacePicker)
                    .accessibilityFocused($placeFocused)
            }
        } footer: {
            if purchase == nil && unit != .count {
                Text(pantryFormat("For example, %@. Changing the unit keeps the number you typed.", pantryUnitExample(unit)))
            }
        }
    }

    @ViewBuilder private var alternatives: some View {
        if canChooseFood, let origin = model.snapshot?.state.workspaceID {
            if existingFoodID != nil {
                Button(pantryText("Enter a new food")) { selectExistingFood(nil) }
                    .frame(minHeight: 44).accessibilityIdentifier("pantry.newFood")
            } else if !lots.isEmpty {
                batchChoice
            }
            if #available(iOS 18, *) {
                NavigationLink {
                    PantryProductBatchView(model: model, workspaceID: origin, sourceShelf: sourceShelf, didFinishWithLot: finishScanFromEmptyEditor)
                } label: { scanLabel }
            } else {
                // Present independently of the editor's form on iOS 17.
                Button { productScan = ProductScan(id: origin) } label: { scanLabel }
            }
        }
    }

    private var scanLabel: some View {
        PantryRouteLabel(pantryText("Scan products"), systemImage: "barcode.viewfinder")
            .accessibilityLabel(pantryText("Scan products"))
    }

    private func prepare() {
        checkedAmount = true
        guard !invalidAmount else {
            editing = .amount
            amountErrorFocused = true
            return
        }
        guard canReview else { return }
        editing = nil
        Task {
            if let purchase, let place {
                await model.prepareRecentPurchase(purchase, amount: amount, location: place.location)
            } else if let lotID {
                await model.prepare(lotID: lotID, action: .recount(amount, unit))
            } else if let place {
                await model.prepareNewFood(name: name, existingFoodID: existingFoodID, reviewedFood: reviewedFood,
                                           location: place.location, amount: amount, unit: unit, namedPlace: place.namedPlace)
            }
            returningFromReview = model.review != nil
        }
    }

    private func seed() {
        guard !initialized else { return }
        initialized = true
        if let lot {
            amount = lot.count.quantity.map { pantryBatchAmount($0.amount) } ?? ""
            chosenUnit = lot.unit
            chosenPlace = PantryPlace(location: lot.location, namedPlace: lot.namedPlace)
        } else if let sourceShelf, sourceShelf.isActive(in: .shared, access: shelfAccess, workspace: model.snapshot?.state.workspaceID) {
            chosenPlace = sourceShelf.defaultPlace
        }
    }

    private var editorForm: some View {
        WorkingForm {
            if accessAllowed && model.phase == .ready {
                if typeSize.isAccessibilitySize {
                    Text(verbatim: editorTitle).marketJournalTitle(.title2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("pantry.foodEditorHeading")
                }
                entryFields
                unitAndPlace
                if let notice = model.notice, !notice.isSaved {
                    PantryNoticeLabel(notice: notice, identifier: "pantry.entryNotice")
                        .foregroundStyle(Theme.warning)
                }
                if canChooseFood {
                    Section { alternatives }
                }
            } else { Text(pantryText("Unlock the authorized private workspace to view pantry food.")) }
        }
    }

    var body: some View {
        ScrollViewReader { scroll in
            editorForm.task {
                guard returningFromReview, accessAllowed, model.phase == .ready else { return }
                returningFromReview = false
                guard typeSize.isAccessibilitySize || UIAccessibility.isVoiceOverRunning else { return }
                // At large type a complete unit and storage choice can fill the screen.
                // Bring the original quantity back into view without opening the keyboard.
                await Task.yield()
                guard !Task.isCancelled, model.review == nil, model.pending == nil else { return }
                scroll.scrollTo(Field.amount, anchor: .center)
                if UIAccessibility.isVoiceOverRunning { amountFocused = true }
            }
        }
        .modifier(PantryUnitPresentation(choosing: $choosingUnit, allowed: accessAllowed && model.phase == .ready,
                                         selection: Binding(get: { unit }, set: { chosenUnit = $0 })))
        .navigationTitle(typeSize.isAccessibilitySize ? "" : compactEditorTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(pantryText("Cancel")) { dismiss() }.disabled(model.busy)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(pantryText("Review"), action: prepare)
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.action)
                    .disabled(!canReview)
                    .accessibilityHint(hasFood && needsPlace ? placePrompt : "")
                    .accessibilityIdentifier("pantry.review")
            }
        }
        .onAppear(perform: seed)
        .onChange(of: editing) { old, new in
            if old == .amount && new != .amount { checkedAmount = true }
            if new != nil { pendingPlace = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            if editing != nil { keyboardVisible = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            keyboardVisible = false
            if let request = pendingPlace { finishKeyboardDismissal(request) }
        }
        .task(id: pendingPlace) {
            // Interactive dismissal can interrupt the hide notification.
            guard let request = pendingPlace else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !Task.isCancelled, request == pendingPlace else { return }
            keyboardVisible = false
            finishKeyboardDismissal(request)
        }
        .onChange(of: placeAvailable) { _, available in
            if !available { pendingPlace = nil; choosingPlace = false }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { pendingPlace = nil }
        }
        .onDisappear { pendingPlace = nil }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if accessAllowed && model.phase == .ready && editing != nil {
                HStack(spacing: 12) {
                    if canChoosePlace {
                        PantryPlaceButton(selection: place, id: "pantry.keyboardPlace", compact: true, action: openPlacePicker)
                    }
                    Spacer(minLength: 0)
                    Button(pantryText("Done")) { editing = nil }
                        .font(.body.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
                        .accessibilityIdentifier("pantry.editorDone")
                }
                .padding(.horizontal).background(.bar)
            }
        }
        // Focus changes swap the two Place buttons.
        // Keep the presenter on the editor so it stays mounted until dismissal.
        .sheet(isPresented: $choosingPlace, onDismiss: {
            if placeAvailable && editing == nil { placeFocused = true }
        }) {
            if placeAvailable {
                PantryPlaceSheet(selection: placeSelection, lots: lots, physicalOnly: purchase != nil,
                                 shortTitle: true)
            }
        }
        .sheet(item: $productScan) { scan in
            NavigationStack { PantryProductBatchView(model: model, workspaceID: scan.id, sourceShelf: sourceShelf, didFinishWithLot: finishScanFromEmptyEditor) }
        }
        .interactiveDismissDisabled(model.busy)
        .privacySensitive()
    }
}

/// Same iOS 17 form transition as the review. The editor keeps its draft during a unit change.
private struct PantryUnitPresentation: ViewModifier {
    @Binding var choosing: Bool
    let allowed: Bool
    @Binding var selection: UnitOfMeasure

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.navigationDestination(isPresented: $choosing) {
                if allowed { PantryUnitChoices(selection: $selection) }
            }
        } else {
            content.sheet(isPresented: $choosing) {
                NavigationStack {
                    if allowed {
                        PantryUnitChoices(selection: $selection)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button(pantryText("Cancel")) { choosing = false }
                                }
                            }
                    }
                }
            }
        }
    }
}

private struct PantryBatchFoodChoices: View {
    @ObservedObject var model: PantryModel
    @Binding var selection: UUID?

    var body: some View {
        // Keep the query in the child so typing only filters the prepared choices.
        PantryBatchFoodSearch(selection: $selection, options: model.phase == .ready
            ? PantryBatchFoodChoice.choices(in: model.snapshot?.lots ?? []) : nil)
    }
}

struct PantryBatchFoodChoice: Identifiable {
    let food: InventoryLot
    let distinguishesBatches: Bool
    var id: UUID { food.foodID }

    var detail: String {
        let day = food.confirmedAt.formatted(date: .abbreviated, time: .omitted)
        let text = pantryPlacePath(food.location, food.namedPlace) + " · " + pantryFormat("Last checked %@", day)
        return distinguishesBatches ? text + " · " + food.packageBatchLabel : text
    }

    static func choices(in lots: [InventoryLot]) -> [Self] {
        let grouped = Dictionary(grouping: lots, by: \.foodID)
        let foods = grouped.values.compactMap { batches in
            batches.max { lhs, rhs in
                lhs.confirmedAt == rhs.confirmedAt ? lhs.id.uuidString < rhs.id.uuidString : lhs.confirmedAt < rhs.confirmedAt
            }
        }
        let names = Dictionary(grouping: foods) { $0.name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current) }
        return names.values.flatMap { matches in
            matches.map { Self(food: $0, distinguishesBatches: matches.count > 1) }
        }.sorted { lhs, rhs in
            let order = lhs.food.name.localizedStandardCompare(rhs.food.name)
            return order == .orderedSame ? lhs.id.uuidString < rhs.id.uuidString : order == .orderedAscending
        }
    }
}

private struct PantryBatchFoodSearch: View {
    @Binding var selection: UUID?
    let options: [PantryBatchFoodChoice]?
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        JournalList {
            if let options {
                let matches = search.isEmpty ? options : options.filter { $0.food.name.localizedStandardContains(search) }
                Section {
                    ForEach(matches) { choice in
                        Button {
                            selection = choice.id
                            dismiss()
                        } label: {
                            HStack(spacing: 8) {
                                PantryRouteLabel(choice.food.name, detail: choice.detail, systemImage: choice.food.location.batchSymbol)
                                if choice.id == selection {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.action)
                                        .accessibilityHidden(true)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(choice.id == selection ? .isSelected : [])
                        .accessibilityIdentifier("pantry.existingFood." + choice.id.uuidString)
                    }
                    if matches.isEmpty {
                        Label(pantryText("No matching foods"), systemImage: "magnifyingglass")
                            .foregroundStyle(Theme.secondary)
                    }
                } header: {
                    Text(pantryText("Choose a food to add a separate batch."))
                        .font(.subheadline).textCase(nil).foregroundStyle(Theme.secondary)
                }
                Button(pantryText("Enter a new food")) {
                    selection = nil
                    dismiss()
                }
                .frame(minHeight: 44).accessibilityIdentifier("pantry.newFood")
            }
        }
        .navigationTitle(pantryText("Add another batch"))
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(pantryText("Food name")))
        .privacySensitive()
    }
}

private struct PantryReviewView: View {
    @ObservedObject var model: PantryModel
    let accessAllowed: Bool
    var availabilityNeedsReview = false
    var returnsToFoodEditor = false
    var recipePreview: String? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass
    @State private var acknowledged = false
    @State private var confirming = false
    private var saving: Bool { confirming || (model.busy && model.pending != nil) }

    private var creating: Bool {
        guard let review = model.review, case .create = review.command.change else { return false }
        return true
    }
    private var showsTitleInForm: Bool { (creating || typeSize >= .xLarge) && accessAllowed && model.review != nil && !saving }

    private var editButton: some View {
        Button {
            model.cancelReview()
            if !returnsToFoodEditor { dismiss() }
        } label: {
            let title = pantryText(returnsToFoodEditor ? "Edit entry" : "Cancel")
            if creating {
                Text(title).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
            } else {
                Text(title)
            }
        }
        .disabled(model.busy || model.pending != nil)
        .accessibilityIdentifier("pantry.cancelReview")
    }

    private var confirmButton: some View {
        Button(pantryText(creating ? "Confirm and add" : "Confirm")) {
            confirming = true
            Task {
                defer { confirming = false }
                await model.confirmReview(acknowledgingReservations: acknowledged)
            }
        }
        .disabled(!accessAllowed || confirming || model.busy || model.pending != nil || model.review == nil ||
                  (!acknowledged && model.review?.affectedReservations.isEmpty == false))
        .accessibilityIdentifier("pantry.confirm")
    }

    private var canShowActions: Bool {
        accessAllowed && model.review != nil && !saving && model.pending == nil
    }

    // In landscape and at accessibility sizes the action area would cover the review.
    private var scrollsWithReview: Bool { typeSize.isAccessibilitySize || heightClass == .compact }

    private var reviewActions: some View {
        VStack(spacing: 6) {
            confirmButton.buttonStyle(PrimaryAction())
            if creating {
                editButton.font(.headline).buttonStyle(.borderless)
            }
        }
    }

    private func fact(_ title: String, _ value: String, compactTitle: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(typeSize.isAccessibilitySize ? (compactTitle ?? title) : title)
                .font(.subheadline).foregroundStyle(Theme.secondary)
                .accessibilityLabel(Text(title))
            Text(verbatim: value).font(.headline).monospacedDigit().foregroundStyle(Theme.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func newBatchSummary(_ lot: InventoryLot, repeated: Bool) -> some View {
        let amount = lot.count.quantity.map { quantity in
            quantity.originalLiteral + " " + pantryUnit(quantity.unit, singular: quantity.amount > .zero && quantity.amount <= .one)
        } ?? pantryText("Amount unknown") + " · " + pantryEntryUnit(lot.unit)
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(pantryText("Food")).font(.subheadline).foregroundStyle(Theme.secondary)
                Text(verbatim: lot.name).marketJournalTitle(.title2)
            }
            .accessibilityElement(children: .combine)
            Divider().accessibilityHidden(true)
            fact(pantryText("Amount"), amount)
                .accessibilityIdentifier("pantry.lotSummary")
            fact(pantryText("Storage place"), pantryPlacePath(lot.location, lot.namedPlace), compactTitle: pantryText("Place"))
                .accessibilityIdentifier("pantry.reviewLocation")
            Divider().accessibilityHidden(true)
            Label(repeated ? pantryFormat("Separate batch of %@", lot.name) : pantryText("New batch"),
                  systemImage: repeated ? "square.stack" : "shippingbox")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
        }
        .fixedSize(horizontal: false, vertical: true)
        .pantryPaper()
        .listRowInsets(EdgeInsets())
    }

    var body: some View {
        WorkingForm {
            if accessAllowed && saving {
                ProgressView(pantryText("Saving your change…"))
                    .accessibilityIdentifier("pantry.saveProgress")
            } else if accessAllowed, let review = model.review {
                if let recipePreview {
                    Section(pantryMealText("For this recipe if you save")) {
                        Text(verbatim: recipePreview).accessibilityIdentifier("pantryMeals.recountPreview")
                    }
                }
                Section {
                    let lot = review.proposedLot
                    let availability = review.proposedAvailability.lots.first { $0.id == lot.id }
                    if creating {
                        newBatchSummary(lot, repeated: review.before.lots.contains { $0.foodID == lot.foodID })
                        if availabilityNeedsReview || availability == nil || availability?.issues.contains(where: { $0 != .countUnknown }) == true {
                            Label(pantryText("Availability needs review. Unknown food is not counted as free."), systemImage: "questionmark.circle")
                                .foregroundStyle(Theme.warning)
                        }
                    } else {
                        PantryLotSummary(lot: lot, availability: availability, availabilityNeedsReview: availabilityNeedsReview)
                            .listRowInsets(EdgeInsets())
                        PantryStorageReadout(value: pantryPlacePath(lot.location, lot.namedPlace))
                            .accessibilityIdentifier("pantry.reviewLocation")
                    }
                    if let opened = review.proposedLot.openedAt {
                        LabeledContent(pantryText("Opened"), value: opened.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let before = review.before.lots.first(where: { $0.id == review.command.lotID }) {
                        if let previous = before.openedAt, previous != lot.openedAt {
                            LabeledContent(pantryText("Previously recorded"),
                                           value: previous.formatted(date: .abbreviated, time: .shortened))
                        }
                        if before.count != lot.count || before.countWording != lot.countWording {
                            LabeledContent(pantryText("Previously recorded"),
                                           value: pantryBatchCount(before.count, estimate: before.countWording))
                        }
                        if before.location != lot.location || before.namedPlace != lot.namedPlace {
                            LabeledContent(pantryText("Previous location"), value: pantryPlacePath(before.location, before.namedPlace))
                        }
                        if case let .revise(edit) = review.command.change, edit.usage?.last?.kind == .all {
                            Label(pantryText("Used all of the selected batch"), systemImage: "checkmark.circle")
                        }
                    }
                } header: {
                    if showsTitleInForm {
                        Text(pantryText("Review food"))
                            .marketJournalTitle(.title2).textCase(nil)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("pantry.reviewHeading")
                    } else {
                        Text(pantryText("Proposed food record")).marketJournalTitle(.title3)
                    }
                }
                if case let .revise(edit) = review.command.change, let portion = edit.portion {
                    Section(pantryText("Batch action")) {
                        PantryPortionSummary(action: portion)
                        if let child = review.splitLot {
                            LabeledContent(pantryLocationName(child.location), value: pantryCount(child.count))
                        }
                    }
                }
                if case let .reservation(edit) = review.command.change {
                    Section(pantryText("Reservation change")) {
                        PantryReservationSummary(edit: edit, claim: review.before.reservations.first { $0.id == edit.id })
                        LabeledContent(pantryText("Previously available"), value: pantryBatchQuantity(review.before.availability.lots.first {
                            $0.id == review.command.lotID
                        }?.free))
                    }
                }
                if !review.affectedReservations.isEmpty {
                    Section(pantryText("Affected reservations")) {
                        ForEach(review.affectedReservations) { coverage in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(review.before.reservations.first { $0.id == coverage.id }?.name ?? pantryText("Reservation")).font(.headline)
                                LabeledContent(pantryText("Reserved need"), value: pantryQuantity(coverage.requested))
                                LabeledContent(pantryText("Covered before"), value: pantryQuantity(review.before.availability.reservations.first { $0.id == coverage.id }?.backed))
                                LabeledContent(pantryText("Covered after"), value: pantryQuantity(coverage.backed))
                                LabeledContent(pantryText("Still missing"), value: pantryQuantity(coverage.shortfall))
                                if coverage.unresolved {
                                    Text(pantryText("This reservation needs review. Its promise is not released."))
                                        .font(.subheadline).foregroundStyle(Theme.warning)
                                }
                            }.accessibilityElement(children: .combine)
                        }
                        Toggle(pantryText("I reviewed the affected reservations."), isOn: $acknowledged)
                            .toggleStyle(LabeledRowToggleStyle())
                            .accessibilityIdentifier("pantry.acknowledgeReservations")
                    }
                }
                if let notice = model.notice {
                    Text(model.pendingWasCommitted ? pantryText("Your change is saved. Retry to finish recovery.") : pantryNotice(notice))
                        .accessibilityIdentifier("pantry.reviewStatus")
                }
                if scrollsWithReview && canShowActions {
                    Section {
                        reviewActions.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    }
                }
            } else if accessAllowed, let pending = model.pending {
                Section(pantryText("Review pending save")) {
                    PantryPendingSummary(entry: pending)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .pantryPaper().listRowInsets(EdgeInsets())
                    Text(pantryText("A saved change is waiting for recovery. Retry it or review its saved status."))
                    if let notice = model.notice {
                        Text(model.pendingWasCommitted ? pantryText("Your change is saved. Retry to finish recovery.") : pantryNotice(notice))
                    }
                }
            } else if accessAllowed, let notice = model.notice, notice.isSaved {
                Text(pantryNotice(notice))
            } else { Text(pantryText("This review is unavailable. Return to My Pantry.")) }
            if accessAllowed && !saving {
                if model.pending != nil {
                    Section {
                        if model.requiresFreshReview {
                            Button(pantryText("Discard stale review and refresh")) {
                                Task { await model.discardStaleReview(); if model.pending == nil { dismiss() } }
                            }.frame(minHeight: 44).disabled(model.busy)
                        } else {
                            Button(pantryText("Retry exact save")) { Task { await model.retryPending() } }
                                .buttonStyle(PrimaryAction()).disabled(model.busy).accessibilityIdentifier("pantry.retrySave")
                            Text(pantryText(model.pendingWasCommitted || model.pending?.acknowledgment != nil
                                ? "Your change is saved. Retry to finish recovery."
                                : "The save result is uncertain. Retry the same reviewed change before starting another."))
                        }
                    }
                }
            }

        }
        .navigationTitle(showsTitleInForm ? "" : pantryText("Review food")).navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(returnsToFoodEditor && (!creating || model.pending != nil || saving))
        .toolbar {
            if !creating {
                ToolbarItem(placement: .cancellationAction) { editButton }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !scrollsWithReview && canShowActions {
                reviewActions
                    .padding(.horizontal).padding(.vertical, 8)
                    .background(.bar)
            }
        }
        .interactiveDismissDisabled(model.busy || model.pending != nil)
        .privacySensitive()
    }
}

/// Original intent only. No old before/after reservation preview is reconstructed
/// from today's inventory when an editor reopens after process death.
private struct PantryPendingSummary: View {
    let entry: PantryPendingStore.Entry
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let intent = entry.consumption {
                ForEach(Array(intent.selections.enumerated()), id: \.offset) { _, selection in
                    Text(pantryFormat("Batch %@", String(selection.lotID.uuidString.suffix(8))))
                    switch selection.use {
                    case .amount(let amount): LabeledContent(pantryText("Amount used"), value: pantryQuantity(amount))
                    case .all: Text(pantryText("Used all of the selected batch"))
                    case .low(let wording): Text(pantryFormat("Remaining estimate: %@", wording))
                    case .unknown: Text(pantryText("Amount unknown"))
                    case .empty: Text(pantryText("The selected batch is empty"))
                    case .usedSome(let wording):
                        Text(pantryText("Used some"))
                        if let wording { Text(pantryFormat("Remaining estimate: %@", wording)) }
                    }
                }
            } else {
                Text(pantryFormat("Batch %@", String(entry.command.lotID.uuidString.suffix(8))))
                changeSummary
            }
            Text(entry.command.occurredAt.formatted(date: .abbreviated, time: .shortened))
        }.accessibilityElement(children: .combine)
    }

    @ViewBuilder private var changeSummary: some View {
        switch entry.command.change {
        case .create(let seed, _):
            Text(pantryText("Add food")).font(.headline)
            Text(seed.name)
            Text(pantryCount(seed.count))
            Text(pantryPlacePath(seed.location, seed.namedPlace))
        case .count(let count, _):
            Text(pantryText("Recount food")).font(.headline)
            Text(pantryCount(count))
        case .opened(let date):
            LabeledContent(pantryText("Opened"), value: date.formatted(date: .abbreviated, time: .shortened))
        case .move(let location): Text(pantryFormat("Move to %@", pantryLocationName(location)))
        case .usedUp: Text(pantryText("Used up"))
        case .revise(let edit):
            if let action = edit.portion { PantryPortionSummary(action: action) }
            else { Text(pantryText("Review pantry change")) }
        case .reservation(let edit): PantryReservationSummary(edit: edit, claim: nil)
        }
    }
}
