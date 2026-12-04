import CoreDomain
import SwiftUI

/// A chapter heading for the pantry index and its first visit.
struct PantryJournalHeading: View {
    let title: String
    var isEmpty = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(verbatim: title)
                .marketJournalTitle(.largeTitle)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !typeSize.isAccessibilitySize {
                Image(decorative: "MarketGroceries").resizable().scaledToFit()
                    .frame(width: isEmpty ? 105 : 64, height: isEmpty ? 82 : 48).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
    }
}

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
    @State private var selectedLocation: InventoryLocation?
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
    @State private var openToolsScope: ToolsScope?
    @State private var toolResult: UUID?
    @State private var choosingLocation = false
    @State private var selectedDigest: DigestSelection?
    private struct DigestSelection {
        let model: PantryModel
        let access: PantryDigestAccess
        var selectedLotID: UUID?
        var selectedCheckDay: String?
        var location: InventoryLocation?
    }
    @AccessibilityFocusState private var checkFocused: Bool
    @AccessibilityFocusState private var focusedLot: UUID?

    private func shelf(checks: [PantryDigestDocument.HomeCheck]) -> some View {
        ScrollViewReader { reader in
            pantryList(checks: checks).modifier(PantryEntryPresentation(model: model, accessAllowed: accessAllowed, sheet: $sheet,
                holdsLoadedReview: holdsLoadedReview, handlesReview: sheet != nil, revealSavedLot: { id in
                    revealLot(id, reader: reader)
                }))
                .onAppear {
                    if let id = toolResult {
                        toolResult = nil
                        revealLot(id, reader: reader)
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
            if showsActionBar {
                HStack(alignment: .center, spacing: 14) {
                    addFood
                    ReceiptAddButton(model: model, identifier: "pantry.receipt") { sheet = .receipt }
                        .buttonStyle(.plain)
                        .lineLimit(2)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(Theme.canvas)
            }
        }
    }

    private func revealLot(_ id: UUID, reader: ScrollViewProxy) {
        guard accessAllowed, model.phase == .ready, model.snapshot?.lots.contains(where: { $0.id == id }) == true else { return }
        selectedLocation = nil
        Task { @MainActor in
            await Task.yield()
            guard accessAllowed, model.phase == .ready, model.snapshot?.lots.contains(where: { $0.id == id }) == true else { return }
            reader.scrollTo(id, anchor: .center)
            focusedLot = id
        }
    }

    var body: some View {
        let checks = homeChecks
        let showsMealShortcut = offersTonight && !checks.isEmpty && !typeSize.isAccessibilitySize
        return shelf(checks: checks)
            .navigationDestination(isPresented: $openMealIdeas) {
                TonightEntry(pantryDiscovery: true)
            }
            .onChange(of: toolsScope) { _, scope in
                openMealIdeas = false
                if openToolsScope != scope { openToolsScope = nil }
                toolResult = nil
                selectedLocation = nil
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
                if destination != nil { model.dismissConsumptionReceipt() }
            }
            .navigationTitle(pantryText("My Pantry"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if accessAllowed && model.phase == .ready && openToolsScope == nil {
                    if showsMealShortcut {
                        ToolbarItem(placement: .topBarLeading) {
                            Button { openMealIdeas = true } label: {
                                Text(pantryText("Meal ideas"))
                            }
                            .accessibilityLabel(pantryText("What can I make?"))
                            .accessibilityIdentifier("pantry.discoverMeals")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            openToolsScope = toolsScope
                        } label: {
                            if typeSize.isAccessibilitySize || widthClass == .compact {
                                Image(systemName: "slider.horizontal.3")
                            } else {
                                Text(pantryText("Pantry tools"))
                            }
                        }
                        .accessibilityLabel(pantryText("Pantry tools"))
                        .accessibilityIdentifier("pantry.moreTools")
                    }
                }
            }
            .toolbarBackground(Theme.canvas, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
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
                                    selectedCheckDay: selectedDigest.selectedCheckDay, location: selectedDigest.location)
                }
            }
            .privacySensitive()
    }

    @ViewBuilder private var locationFilter: some View {
        let title = pantryText("Filter by location")
        let allLocations = pantryText("All locations")
        if typeSize.isAccessibilitySize {
            let value = selectedLocation.map(pantryLocationName) ?? allLocations
            Button { choosingLocation = true } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.subheadline).foregroundStyle(Theme.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(value)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.up.chevron.down").imageScale(.small).accessibilityHidden(true)
                    }
                    .foregroundStyle(Theme.action)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(title).accessibilityValue(value).accessibilityIdentifier("pantry.locationFilter")
            .sheet(isPresented: $choosingLocation) {
                NavigationStack {
                    JournalList {
                        locationChoice(nil)
                        ForEach(InventoryLocation.allCases, id: \.self) { location in
                            locationChoice(location)
                        }
                    }
                    .navigationTitle(title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(pantryText("Cancel")) { choosingLocation = false }
                                .accessibilityLabel(pantryText("Cancel"))
                                .accessibilityIdentifier("pantry.cancelLocationFilter")
                        }
                    }
                }
            }
        } else {
            Picker(selection: $selectedLocation) {
                Text(allLocations).tag(nil as InventoryLocation?)
                ForEach(InventoryLocation.allCases, id: \.self) { location in
                    Text(pantryLocationName(location)).tag(Optional(location))
                }
            } label: {
                Text(pantryText("Your food")).font(.system(.title3, design: .serif, weight: .semibold))
                    .foregroundStyle(Theme.ink)
            }
            .accessibilityLabel(title)
            .accessibilityIdentifier("pantry.locationFilter")
        }
    }

    private func locationChoice(_ location: InventoryLocation?) -> some View {
        let name = location.map(pantryLocationName) ?? pantryText("All locations")
        let selected = selectedLocation == location
        return Button {
            selectedLocation = location
            choosingLocation = false
        } label: {
            HStack {
                Text(name)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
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
                Text(item.checkTitle(now: clock, zone: .current))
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
                guard access.authorized() else { return }
                selectedDigest = DigestSelection(model: model, access: access, selectedCheckDay: item.rule.day.iso8601, location: selectedLocation)
            }
            .buttonStyle(PrimaryAction())
            .accessibilityValue(Text(verbatim: count))
            .accessibilityFocused($checkFocused)
            .accessibilityIdentifier("pantry.digest")
        } else {
            Button {
                guard access.authorized() else { return }
                selectedDigest = DigestSelection(model: model, access: access, selectedLotID: item.lot.id, location: selectedLocation)
            } label: {
                HStack(spacing: 12) {
                    Capsule().fill(Theme.action).frame(width: 4).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(pantryText("Use soon")).marketJournalTitle(.headline)
                        Text(verbatim: item.lot.name).marketJournalTitle(.title2)
                        Text(verbatim: [pantryCount(item.lot.count, estimate: item.lot.countWording), item.location].joined(separator: " · "))
                            .font(.subheadline)
                        Text(verbatim: item.caption).font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 12)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.action).accessibilityHidden(true)
                }
                .padding(.trailing, 12)
                .background(Theme.selection.opacity(0.20), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityFocused($checkFocused)
            .accessibilityIdentifier("pantry.digest")
            .listRowInsets(EdgeInsets())
            .listRowBackground(Theme.canvas)
        }
    }

    private var homeChecks: [PantryDigestDocument.HomeCheck] {
        guard let basis = digestBasis, let digest, digest.basis == basis, let lots = model.snapshot?.lots else { return [] }
        return digest.document.earliestHomeChecks(lots: lots, now: clock, zone: .current, location: selectedLocation)
    }

    private func pantryList(checks: [PantryDigestDocument.HomeCheck]) -> some View {
        Group {
            if accessAllowed {
                JournalList {
                    if let notice = model.notice {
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
                    if model.phase == .ready, let snapshot = model.snapshot {
                        Section {
                            VStack(alignment: .leading, spacing: 10) {
                                PantryJournalHeading(title: pantryText("Food at home"), isEmpty: snapshot.lots.isEmpty)
                                BrandScopeLabel(recoveredHistoryAccess == nil ? pantryText("Private · On this iPhone") : recordsText("Recovered workspace"), systemImage: recoveredHistoryAccess == nil ? "lock" : "archivebox")
                                if snapshot.lots.isEmpty {
                                    Text(pantryText("No food recorded here.")).foregroundStyle(Theme.secondary)
                                }
                                if !showsActionBar { addFood }
                                else { Rectangle().fill(Theme.action.opacity(0.65)).frame(height: 1).accessibilityHidden(true) }
                                receiptEntry
                            }
                            .padding(.vertical, 4)
                            .listRowBackground(Theme.canvas)
                        }
                        if let digestAccess, let first = checks.first {
                            Section { checkCard(first, checks: checks, access: digestAccess) }
                        }
                        if offersTonight, checks.isEmpty || typeSize.isAccessibilitySize {
                            Section {
                                Button { openMealIdeas = true } label: {
                                    HStack {
                                        if let mealPreview { mealPreview } else { PantryDinnerLabel() }
                                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                                            .foregroundStyle(Theme.secondary).accessibilityHidden(true)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityIdentifier("pantry.discoverMeals")
                            }
                        }
                        Section {
                            if !snapshot.lots.isEmpty, let household {
                                NavigationLink {
                                    PantryVoiceView(model: model, household: household, origin: snapshot.state.workspaceID)
                                } label: {
                                    Label(pantryText("Record food I used"), systemImage: "waveform")
                                }
                                .disabled(!model.canEdit)
                                .accessibilityIdentifier("pantry.recordFoodUse")
                            }
                            locationFilter
                        }
                        ForEach(InventoryLocation.allCases, id: \.self) { location in
                            let lots = snapshot.lots.filter { $0.location == location }.sorted {
                                $0.name == $1.name ? $0.id.uuidString < $1.id.uuidString : $0.name.localizedStandardCompare($1.name) == .orderedAscending
                            }
                            let names = Dictionary(grouping: lots, by: { $0.name.lowercased() })
                            if (selectedLocation == location || selectedLocation == nil && !lots.isEmpty) && !snapshot.lots.isEmpty {
                                Section {
                                    if lots.isEmpty { Text(pantryText("No food recorded here.")).foregroundStyle(Theme.secondary) }
                                    ForEach(lots) { lot in
                                        let label = PantryShelfLotLabel(lot: lot, availability: snapshot.availability.lots.first { $0.id == lot.id },
                                                                        distinguishesBatches: (names[lot.name.lowercased()]?.count ?? 0) > 1)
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
                                        .accessibilityIdentifier("pantry.lot.\(lot.id)")
                                        .accessibilityFocused($focusedLot, equals: lot.id)
                                        .id(lot.id)
                                    }
                                } header: {
                                    Label(pantryLocationName(location), systemImage: location == .fridge ? "refrigerator" : location == .freezer ? "snowflake" : "cabinet")
                                }
                            }
                        }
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
            } else { Text(pantryText("Unlock the authorized private workspace to view pantry food.")) }
        }
    }
}

/// Tool navigation retains the shelf and its selection. Only a successful "show saved batch"
/// returns to a different shelf position, identified by the saved lot in this same workspace.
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
                JournalList {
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
                                WorkingRouteLabel(tonightText("Tonight"), systemImage: "fork.knife")
                            }.accessibilityIdentifier("pantry.tonight")
                            if let household { HouseholdTonightLink(household: household) }
                        }
                    }
                    Section {
                        Button { Task { await model.load() } } label: {
                            WorkingRouteLabel(pantryText("Refresh pantry"), systemImage: "arrow.clockwise")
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
            if let household {
                NavigationLink {
                    PantryVoiceView(model: model, household: household, origin: origin)
                } label: {
                    WorkingRouteLabel(pantryText("Record food I used"), detail: pantryText("Talk or type about pantry food"), systemImage: "waveform")
                }.disabled(!model.canEdit).accessibilityIdentifier("pantry.voiceEntry")
            }
            NavigationLink {
                PantryPackFind(model: model, origin: origin, allowsPackageReview: allowsPackageReview, recoveredAccess: recoveredAccess)
            } label: {
                WorkingRouteLabel(pantryText("Find a package I already have"), detail: pantryText("Look up food by barcode or name."), systemImage: "magnifyingglass")
            }.accessibilityIdentifier("pantry.findPack")
            Button { sheet = .products } label: {
                WorkingRouteLabel(pantryText("Scan products to add"), detail: pantryText("Review the packages before adding food."), systemImage: "barcode.viewfinder")
            }.disabled(!model.canEdit).accessibilityIdentifier("pantry.productBatch")
            NavigationLink {
                PantryCSVImportView(model: model, origin: origin)
            } label: {
                WorkingRouteLabel(pantryText("Import from a spreadsheet"), detail: pantryText("Review food from a CSV file."), systemImage: "tablecells")
            }.disabled(!model.canEdit).accessibilityIdentifier("pantry.importCSV")
        }
    }

    private var stock: some View {
        Section(pantryText("Shelves and stock checks")) {
            if let digestAccess, digestAccess.scope.origin == origin, digestAccess.authorized() {
                Button {
                    countingShelf = digestAccess
                } label: {
                    WorkingRouteLabel(pantryText("Count one shelf"), systemImage: "checklist")
                }.accessibilityIdentifier("pantry.shelfCount")
                Button {
                    checkingDates = digestAccess
                } label: {
                    WorkingRouteLabel(pantryText("My check dates"), systemImage: "calendar")
                }.accessibilityIdentifier("pantry.allCheckDates")
                NavigationLink {
                    PantryStandingChecksView(scope: digestAccess.scope)
                } label: {
                    WorkingRouteLabel(pantryText("Schedule a stock check"), systemImage: "repeat")
                }.accessibilityIdentifier("pantry.standingChecks")
                NavigationLink {
                    PantryMinimumsView(model: model, scope: digestAccess.scope)
                } label: {
                    WorkingRouteLabel(pantryText("Staple minimums"), systemImage: "slider.horizontal.3")
                }
            }
            if offersStaplePrompts && model.supportsReceiptAliases {
                NavigationLink { PantryStaplesView(model: model) } label: {
                    WorkingRouteLabel(pantryText("Running-low staples"), systemImage: "basket")
                }.accessibilityIdentifier("pantry.staples")
            }
            NavigationLink { PantryNamedPlacesView(model: model, origin: origin) } label: {
                WorkingRouteLabel(pantryText("Named pantry places"), systemImage: "cabinet")
            }.accessibilityIdentifier("pantry.namedPlaces")
            if recoveredAccess == nil {
                PantryShelfPhotoLink(expectedOrigin: origin, detail: pantryText("Keep a private photo for reference."))
            }
        }
    }

    private var purchases: some View {
        Section(pantryText("Receipts and purchases")) {
            Button { sheet = .prices } label: {
                WorkingRouteLabel(pantryText("Receipt history"), systemImage: pantryReceiptSymbol)
            }.disabled(!model.canEdit).accessibilityIdentifier("pantry.receiptHistory")
            if model.supportsReceiptAliases {
                Button { sheet = .aliases } label: {
                    WorkingRouteLabel(pantryText("Saved receipt spellings"), systemImage: "textformat")
                }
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
                    WorkingRouteLabel(pantryText("Choose a recent purchase"), detail: pantryText("Review how much of a purchased batch is left."), systemImage: "bag")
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
                        .frame(minHeight: 44).buttonStyle(.borderedProminent)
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
        .modifier(PantryEntryPresentation(model: model, accessAllowed: accessAllowed, sheet: $sheet, didSave: { dismiss() }))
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

    func body(content: Content) -> some View {
        content
        .task(id: accessAllowed) {
            if !accessAllowed { sheet = nil }
            if loadsOnAppearance { await model.loadOnAppearance(accessAllowed: accessAllowed, holdsLoadedReview: holdsLoadedReview()) }
        }
        .onChange(of: accessAllowed) { _, allowed in
            if !allowed { sheet = nil; model.accessLost() }
        }
        .onChange(of: model.review?.command.id) { _, id in
            if id != nil && accessAllowed && handlesReview && sheet?.isFoodEditor != true { sheet = .review }
        }
        .onChange(of: model.savedLotID) { _, id in
            if let id, handlesReview {
                lotToReveal = id
                sheet = nil
                didSave()
            }
        }
        .onChange(of: model.phase) { _, phase in
            if phase == .accessDenied { sheet = nil }
        }
        .sheet(isPresented: Binding(get: { accessAllowed && model.phase != .accessDenied && sheet != nil }, set: { shown in
            if !shown {
                if model.pending == nil && (sheet?.id == "review" || sheet?.isFoodEditor == true) { model.cancelReview() }
                sheet = nil
            }
        }), onDismiss: {
            if let id = lotToReveal, accessAllowed { revealSavedLot(id) }
            lotToReveal = nil
        }) {
            NavigationStack {
                Group {
                    if let value = sheet {
                        sheetContent(value)
                    }
                }
                // The scan can open a batch and record a use inside this editor.
                // Only a manual stock edit belongs on the editor's review screen.
                .navigationDestination(isPresented: Binding(get: {
                    guard accessAllowed, sheet?.isFoodEditor == true else { return false }
                    if let pending = model.pending { return pending.consumption == nil }
                    return model.review != nil
                }, set: { shown in
                    if !shown && sheet?.isFoodEditor == true { model.cancelReview() }
                })) {
                    PantryReviewView(model: model, accessAllowed: accessAllowed, availabilityNeedsReview: availabilityNeedsReview,
                                     returnsToFoodEditor: true, recipePreview: recipePreview)
                }
            }
        }
    }

    @ViewBuilder private func sheetContent(_ value: PantrySheet) -> some View {
        switch value {
        case .found(let shelf): PantryFoodEditor(model: model, lotID: nil, accessAllowed: accessAllowed, initialLocation: shelf.location, sourceShelf: shelf, finishScan: { _ in sheet = nil })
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
                let amount = Text(pantryQuantity(quantity)).monospacedDigit().foregroundStyle(Theme.ink)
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
            if let place = lot.namedPlace {
                Text(verbatim: pantryPlacePath(lot.location, place)).font(.caption).foregroundStyle(Theme.secondary)
            }
            if let availability, availability.issues.isEmpty, let held = availability.held, held.amount > .zero {
                Text(pantryFormat("%@ reserved · %@ available", pantryQuantity(held), pantryQuantity(availability.free)))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            } else if availability == nil || (availability?.issues.isEmpty == false && availability?.issues != [.countUnknown]) {
                Text(pantryText("Availability needs review. Unknown food is not counted as free."))
                    .font(.subheadline).foregroundStyle(Theme.warning)
            }
            if distinguishesBatches {
                Text(lot.packageBatchLabel).font(.caption).foregroundStyle(Theme.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var name: some View {
        Text(verbatim: lot.name).font(.system(.headline, design: .serif, weight: .semibold)).foregroundStyle(Theme.ink)
    }

}

private func onlyNeedsRecount(_ lot: InventoryLot, _ availability: InventoryLotAvailability?) -> Bool {
    lot.countWording != nil && availability?.issues == [.countUnknown]
}

/// Identifies the physical batch when an editor or history screen has its own navigation title.
struct PantryBatchHeading: View {
    let lot: InventoryLot
    var showsBatchIdentifier = true

    var body: some View {
        let location = pantryPlacePath(lot.location, lot.namedPlace)
        let detail = showsBatchIdentifier ? location + " · " + lot.packageBatchLabel : location
        WorkingRecordHeading(lot.name, detail: detail, systemImage: "shippingbox")
    }
}

struct PantryLotSummary: View {
    let lot: InventoryLot
    let availability: InventoryLotAvailability?
    var availabilityNeedsReview = false
    var addedAsOnePackage = false
    private var canRecountForMeals: Bool { !availabilityNeedsReview && onlyNeedsRecount(lot, availability) }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(lot.name).font(.subheadline.weight(.semibold))
                if addedAsOnePackage {
                    Text(pantryText("Added as 1 package")).font(.headline)
                }
                Text(addedAsOnePackage && lot.count == .unknown
                     ? pantryText("Usable amount unknown") : pantryCount(lot.count, estimate: lot.countWording))
                    .font(.title2.weight(.semibold)).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Theme.onSelection)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Theme.selection, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            if availabilityNeedsReview || availability == nil || availability?.issues.contains(where: { $0 != .countUnknown }) == true {
                Label(pantryText("Availability needs review. Unknown food is not counted as free."), systemImage: "questionmark.circle")
                    .foregroundStyle(Theme.warning)
            }
            if canRecountForMeals || availabilityNeedsReview || availability?.held?.amount != .zero {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 24) { allocation }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 10) { allocation }
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pantry.lotSummary")
    }

    @ViewBuilder private var allocation: some View {
        allocationFact("Reserved", value: pantryQuantity(availability?.held))
        allocationFact("Available for other meals", value: canRecountForMeals
                       ? pantryText("Recount to check") : pantryQuantity(availabilityNeedsReview ? nil : availability?.free))
    }

    private func allocationFact(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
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
            return pantryFormat("Added to %@", pantryLocationName(initialPlacement.location))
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
                    PantryStorageReadout(value: pantryPlacePath(lot.location, lot.namedPlace))
                        .accessibilityIdentifier("pantry.lotLocation." + lot.id.uuidString)
                    if let source = lot.spreadsheetRow { PantrySpreadsheetEvidenceView(evidence: source) }
                    if let opened = lot.openedAt {
                        LabeledContent(pantryText("Opened"), value: opened.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                if let household, let origin = model.snapshot?.state.workspaceID {
                    Section {
                        NavigationLink(pantryText("Used some")) {
                            PantryVoiceView(model: model, household: household, origin: origin, startingLot: lot)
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
                if let access = digestAccess, access.scope.origin == model.snapshot?.state.workspaceID, access.canPresent() {
                    PantryPackageDateSection(model: model, lot: lot, access: access, store: PantryDigestStore.shared.packageDates)
                    if lot.count.quantity?.amount != .zero {
                        PantryCheckDayLink(model: model, access: access, lot: lot)
                    }
                }
                Section {
                    Button(pantryText(lot.count.quantity == nil ? "Record how much is left" : "Recount food"), action: recount)
                        .frame(minHeight: 44).accessibilityIdentifier("pantry.recount")
                    DisclosureGroup(pantryText("Update without a measurement")) {
                        action("Have enough", .haveEnough)
                        action("Some left", .someLeft)
                        Text(pantryText("Have enough and Some left replace the old count with an unknown amount. Reservations stay protected and may need review."))
                            .font(.subheadline)
                    }.accessibilityIdentifier("pantry.unmeasuredCount")
                } header: {
                    Text(pantryText("Check what is left"))
                } footer: {
                    Text(pantryText("Checking the amount does not record a use."))
                }.disabled(!model.canEdit)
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
                    NavigationLink(tonightText("Find meals that use this batch")) {
                        TonightEntry(batch: .init(originID: originID, lotID: lot.id))
                    }.accessibilityIdentifier("pantry.batch.meals")
                }
                PantryReservationSection(model: model, lot: lot, availabilityNeedsReview: availabilityNeedsReview,
                                        amountFocus: $reservationAmountFocused)
                    .id(lot.id)
                Section {
                    action("Opened now", .opened).accessibilityIdentifier("pantry.opened")
                    ForEach(InventoryLocation.allCases.filter { $0 != lot.location }, id: \.self) { location in
                        Button(pantryFormat("Move to %@", pantryLocationName(location))) {
                            Task { await model.prepare(lotID: lotID, action: .move(location)) }
                        }.frame(minHeight: 44).accessibilityIdentifier("pantry.move." + location.rawValue)
                    }
                    PantryPortionControls(model: model, lot: lot, allowSplit: !availabilityNeedsReview)
                    action("Used up", .usedUp).disabled(lot.count.quantity?.amount == .zero)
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
        .onChange(of: model.notice) { _, notice in if notice?.isSaved == true { resultFocused = true } }
        .privacySensitive()
    }
    private func action(_ title: String, _ action: PantryModel.Action) -> some View {
        Button(pantryText(title)) { Task { await model.prepare(lotID: lotID, action: action) } }
            .frame(minHeight: 44)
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
    var initialLocation: InventoryLocation? = nil
    var sourceShelf: PantryShelfCount? = nil
    var finishScan: ((UUID) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    private struct ProductScan: Identifiable { let id: UUID }
    @State private var productScan: ProductScan?
    @State private var initialized = false
    @State private var existingFoodID: UUID?
    @State private var name = ""
    @State private var amount = ""
    @State private var unit = UnitOfMeasure.count
    @State private var location = InventoryLocation.cupboard
    private enum Field { case name, amount }
    @FocusState private var editing: Field?
    @Environment(\.dynamicTypeSize) private var typeSize
    private var lot: InventoryLot? { lotID.flatMap { id in model.snapshot?.lots.first { $0.id == id } } }
    private var foods: [InventoryLot] {
        var seen = Set<UUID>()
        return (model.snapshot?.lots ?? []).sorted { $0.id.uuidString < $1.id.uuidString }.filter { seen.insert($0.foodID).inserted }
    }
    // Return to an unfinished manual entry even when a separate scan succeeds.
    private var finishScanFromEmptyEditor: ((UUID) -> Void)? {
        guard name.isEmpty, amount.isEmpty, existingFoodID == nil, unit == .count,
              location == (initialLocation ?? .cupboard) else { return nil }
        return finishScan
    }
    private var scanProductsLabel: some View {
        Label(pantryText("Scan products"), systemImage: "barcode.viewfinder")
    }

    @ViewBuilder private var storagePicker: some View {
        let title = pantryText("Storage location")
        let picker = Picker(title, selection: $location) {
            ForEach(InventoryLocation.allCases, id: \.self) { Text(pantryLocationName($0)).tag($0) }
        }
        if typeSize.isAccessibilitySize {
            journalStackedMenu(title, value: pantryLocationName(location), id: "pantry.foodLocation") {
                picker.pickerStyle(.inline)
            }
        } else {
            picker.accessibilityIdentifier("pantry.foodLocation")
        }
    }

    private var editorTitle: String {
        pantryText(purchase != nil ? "Review recent purchase" : lotID == nil ? "Add food" : "Recount food")
    }

    var body: some View {
        WorkingForm {
            if accessAllowed && model.phase == .ready {
                if typeSize.isAccessibilitySize {
                    Text(verbatim: editorTitle).marketJournalTitle(.title2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("pantry.foodEditorHeading")
                }
                if lotID == nil {
                    if reviewedFood == nil, let origin = model.snapshot?.state.workspaceID {
                        if #available(iOS 18, *) {
                            NavigationLink {
                                PantryProductBatchView(model: model, workspaceID: origin, sourceShelf: sourceShelf, didFinishWithLot: finishScanFromEmptyEditor)
                            } label: { scanProductsLabel }
                        } else {
                            // Present independently of the editor’s form on iOS 17.
                            Button { productScan = ProductScan(id: origin) } label: { scanProductsLabel }
                        }
                    }
                    Section {
                        if let reviewedFood {
                            LabeledContent(pantryText("Food identity"), value: reviewedFood.name)
                        } else {
                            if !foods.isEmpty {
                                Picker(pantryText("Food"), selection: $existingFoodID) {
                                    Text(pantryText("New food")).tag(nil as UUID?)
                                    ForEach(foods) { food in
                                        Text(food.name + " · " + food.foodID.uuidString.suffix(8)).tag(Optional(food.foodID))
                                    }
                                }
                            }
                            if existingFoodID == nil {
                                WorkingField(pantryText("Food name")) {
                                    TextField("", text: $name)
                                        .textFieldStyle(WorkingInputStyle())
                                        .focused($editing, equals: .name)
                                        .accessibilityIdentifier("pantry.foodName")
                                }
                                .contentShape(Rectangle())
                                .simultaneousGesture(TapGesture().onEnded { editing = .name })
                            }
                        }
                        storagePicker
                    } footer: {
                        if !foods.isEmpty && reviewedFood == nil {
                            Text(pantryText("Choose the same food to add another batch of it."))
                        }
                    }
                }
                if let lot, purchase == nil {
                    Section {
                        PantryBatchHeading(lot: lot)
                        LabeledContent(pantryText("Previously recorded"), value: pantryCount(lot.count, estimate: lot.countWording))
                    }
                }
                if let purchase {
                    Section {
                        Text(purchase.reviewedFood.name).font(.headline)
                        LabeledContent(pantryText("Received quantity"), value: pantryQuantity(purchase.received))
                        storagePicker
                    }
                }
                Section {
                    WorkingField(pantryText(purchase == nil ? "Amount, if known" : "Amount remaining")) {
                        TextField("", text: $amount)
                            .textFieldStyle(WorkingInputStyle())
                            .focused($editing, equals: .amount)
                            .accessibilityIdentifier("pantry.amount")
                    }
                    // iOS 17 includes the caption in the editable row’s accessibility frame.
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { editing = .amount })
                    if purchase != nil {
                        LabeledContent(pantryText("Unit"), value: pantryUnit(unit))
                    } else {
                        Picker(pantryText("Unit"), selection: $unit) {
                            ForEach(UnitOfMeasure.allCases, id: \.self) { Text(pantryUnit($0)).tag($0) }
                        }.accessibilityIdentifier("pantry.foodUnit")
                    }
                } footer: {
                    Text(pantryText("Leave blank if unknown. Enter 0 only for confirmed none. Count means individual units, not an assumed package size."))
                }
                if let notice = model.notice { Text(pantryNotice(notice)) }
            } else { Text(pantryText("Unlock the authorized private workspace to view pantry food.")) }
        }
        .navigationTitle(typeSize.isAccessibilitySize ? "" : editorTitle)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(pantryText("Cancel")) { dismiss() }.disabled(model.busy)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(pantryText("Review")) {
                    editing = nil
                    Task {
                        if let purchase { await model.prepareRecentPurchase(purchase, amount: amount, location: location) }
                        else if let lotID { await model.prepare(lotID: lotID, action: .recount(amount, unit)) }
                        else { await model.prepareNewFood(name: name, existingFoodID: existingFoodID, reviewedFood: reviewedFood, location: location, amount: amount, unit: unit) }
                    }
                }.disabled(!accessAllowed || !model.canEdit || (lotID == nil && reviewedFood == nil && existingFoodID == nil && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                    .accessibilityIdentifier("pantry.review")
            }
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            if let lot {
                amount = lot.count.quantity?.amount.description ?? ""
                unit = lot.unit
                location = lot.location
            } else if let initialLocation {
                location = initialLocation
            }
        }
        .sheet(item: $productScan) { scan in
            NavigationStack { PantryProductBatchView(model: model, workspaceID: scan.id, sourceShelf: sourceShelf, didFinishWithLot: finishScanFromEmptyEditor) }
        }
        .interactiveDismissDisabled(model.busy)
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
    @State private var acknowledged = false
    @State private var confirming = false
    private var saving: Bool { confirming || (model.busy && model.pending != nil) }

    private var showsTitleInForm: Bool { typeSize >= .xLarge && accessAllowed && model.review != nil && !saving }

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
                    PantryLotSummary(lot: review.proposedLot,
                        availability: review.proposedAvailability.lots.first { $0.id == review.command.lotID },
                        availabilityNeedsReview: availabilityNeedsReview)
                    PantryStorageReadout(value: pantryLocationName(review.proposedLot.location))
                        .accessibilityIdentifier("pantry.reviewLocation")
                    if let opened = review.proposedLot.openedAt {
                        LabeledContent(pantryText("Opened"), value: opened.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let before = review.before.lots.first(where: { $0.id == review.command.lotID }) {
                        LabeledContent(pantryText("Previously recorded"), value: pantryCount(before.count))
                        LabeledContent(pantryText("Previous location"), value: pantryLocationName(before.location))
                    }
                } header: {
                    if showsTitleInForm {
                        Text(pantryText("Review food"))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("pantry.reviewHeading")
                    } else {
                        Text(pantryText("Proposed food record"))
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
                        LabeledContent(pantryText("Previously available"), value: pantryQuantity(review.before.availability.lots.first {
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
                                if coverage.unresolved { Text(pantryText("This reservation needs review. Its promise is not released.")) }
                            }.accessibilityElement(children: .combine)
                        }
                        Toggle(pantryText("I reviewed the affected reservations."), isOn: $acknowledged)
                            .accessibilityIdentifier("pantry.acknowledgeReservations")
                    }
                }
                if let notice = model.notice {
                    Text(model.pendingWasCommitted ? pantryText("Your change is saved. Retry to finish recovery.") : pantryNotice(notice))
                        .accessibilityIdentifier("pantry.reviewStatus")
                }
            } else if accessAllowed, let pending = model.pending {
                Section(pantryText("Review pending save")) {
                    PantryPendingSummary(entry: pending)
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
                                .frame(minHeight: 44).disabled(model.busy).accessibilityIdentifier("pantry.retrySave")
                            Text(pantryText(model.pendingWasCommitted || model.pending?.acknowledgment != nil
                                ? "Your change is saved. Retry to finish recovery."
                                : "The save result is uncertain. Retry the same reviewed change before starting another."))
                        }
                    }
                }
            }

        }
        .navigationTitle(showsTitleInForm ? "" : pantryText("Review food")).navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(returnsToFoodEditor)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(pantryText(returnsToFoodEditor ? "Edit entry" : "Cancel")) {
                    model.cancelReview()
                    if !returnsToFoodEditor { dismiss() }
                }
                .disabled(model.busy || model.pending != nil)
                .accessibilityIdentifier("pantry.cancelReview")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(pantryText("Confirm")) {
                    confirming = true
                    Task {
                        defer { confirming = false }
                        await model.confirmReview(acknowledgingReservations: acknowledged)
                    }
                }
                    .disabled(!accessAllowed || confirming || model.busy || model.pending != nil || model.review == nil || (!acknowledged && model.review?.affectedReservations.isEmpty == false))
                    .accessibilityIdentifier("pantry.confirm")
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
            Text(pantryLocationName(seed.location))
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
