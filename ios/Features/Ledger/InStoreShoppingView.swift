import SwiftUI
import CoreDomain

func shoppingText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "ShoppingLists")
}

func shoppingFormat(_ key: String, _ values: CVarArg...) -> String {
    String(format: shoppingText(key), locale: Locale.current, arguments: values)
}

func pickedSubtotalText(_ subtotal: PickedCartSubtotal) -> String {
    if subtotal.picked == 0 { return shoppingFormat("%@ · No items picked", moneyText(subtotal.total)) }
    if subtotal.priced == 0 { return shelfText("Picked subtotal unknown") }
    if subtotal.picked == 1 { return shopFormat("%@ · 1 price included", moneyText(subtotal.total)) }
    return shopFormat("%@ · %lld of %lld prices included", moneyText(subtotal.total),
                      Int64(subtotal.priced), Int64(subtotal.picked))
}

func pickedPriceLabels(_ price: PickedLinePrice) -> [String] {
    var parts = [price.total.map { shoppingFormat("Saved price · %@", moneyText($0)) } ?? shoppingText("Price unknown")]
    if let discount = price.discount {
        parts.append(shelfFormat("Line discount · %@", moneyText(discount)))
        if let net = price.includedTotal { parts.append(shelfFormat("Picked line total · %@", moneyText(net))) }
    }
    if price.membership { parts.append(shoppingText("Member price")) }
    if price.weighted { parts.append(shoppingText("Sold by weight")) }
    if price.includedTotal == nil { parts.append(shoppingText("Excluded from subtotal")) }
    return parts
}

private struct ShoppingListAuthorizationKey: EnvironmentKey {
    static let defaultValue: @MainActor () -> Bool = { false }
}

extension EnvironmentValues {
    var shoppingListAuthorization: @MainActor () -> Bool {
        get { self[ShoppingListAuthorizationKey.self] }
        set { self[ShoppingListAuthorizationKey.self] = newValue }
    }
}

struct PrivateShoppingSheet<Content: View>: View {
    @ObservedObject var model: LedgerModel
    @ViewBuilder let content: () -> Content
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.pantryVoicePrompt) private var pantryPrompt
    @State private var identity: CapturePrivateIdentity?
    @State private var workspaceID: UUID?

    var body: some View {
        let active = authorized()
        let retained = scenePhase != .background && pantryPrompt?.holdsPresentation() == true && currentOwner()
        Group {
            if active || retained {
                NavigationStack { content() }
                    .opacity(active ? 1 : 0).allowsHitTesting(active).accessibilityHidden(!active)
                    .environment(\.shoppingListAuthorization, authorized)
            } else { Text(captureText("Unlock your private workspace to review this source.")) }
        }.onAppear {
            if workspaceID == nil {
                workspaceID = model.sourceWorkspaceID
                identity = CapturePrivateIdentity.current(access: access, household: household)
            }
        }
    }

    private func authorized() -> Bool {
        scenePhase == .active && UIApplication.shared.applicationState == .active && currentOwner()
    }

    private func currentOwner() -> Bool {
        UIApplication.shared.isProtectedDataAvailable && model.ready && !model.hasPendingLedgerDeletion && workspaceID != nil && workspaceID == model.sourceWorkspaceID &&
            identity != nil && identity == CapturePrivateIdentity.current(access: access, household: household) &&
            household.projection?.grantId == nil && child?.presented != true
    }
}

/// Feedback belongs to the confirmed item. Its dated schedule ends after 120 ms
/// and cannot replay when the row is reused or the app returns to the foreground.
struct GroceryCheckCue {
    let lineID: UUID
    let began = Date()
}

struct GroceryCheckInset: View {
    let cue: GroceryCheckCue?
    let lineID: UUID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    var body: some View {
        if let cue, cue.lineID == lineID, !reduceMotion, scene == .active, Date().timeIntervalSince(cue.began) < 0.12 {
            let frames = (0...8).map { cue.began.addingTimeInterval(Double($0) * 0.015) }
            TimelineView(.explicit(frames)) { frame in
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Theme.action, lineWidth: 2)
                    .opacity(max(0, min(1, 1 - frame.date.timeIntervalSince(cue.began) / 0.12)))
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

private enum InStoreFocus: Hashable { case line(UUID), picked(UUID), subtotal }

struct InStoreShoppingView: View {
    @Environment(\.stapleProducts) private var staples
    private var dinnerPantry = ShoppingDinnerPantry()
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    let openSelectedList: (UUID) -> Void
    @Environment(\.shoppingListAuthorization) private var authorize
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass
    // Keep a usable aisle in landscape and at accessibility sizes. The totals
    // scroll with the groceries in these layouts, but Undo stays within reach.
    private var inlineSubtotal: Bool { typeSize.isAccessibilitySize || heightClass == .compact }
    @State private var cue: GroceryCheckCue?
    @State private var pickCount = 0
    @State private var feedbackVisit = UUID()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    @EnvironmentObject private var surfaces: DeviceSurfacesComposition
    @EnvironmentObject private var photoAccess: WorkspaceAccess
    @EnvironmentObject private var photoHousehold: HouseholdModel
    @State private var packagePhotos: [UUID: PackageRowPhoto] = [:]
    @State private var loadedPhotoScope: PhotoScope?
    @State private var photoRefresh = UUID()
    private struct PhotoScope: Equatable {
        let owner: PackageRowPhoto.Owner
        let workspace: UUID
        let shop: UUID
        let generation: UUID
    }
    private struct PhotoRequest: Equatable {
        let scope: PhotoScope?
        let refresh: UUID
    }
    private var photoScope: PhotoScope? {
        guard scene == .active, authorize(), model.shop?.id == shopID, let workspace = model.sourceWorkspaceID,
              let identity = CapturePrivateIdentity.current(access: photoAccess, household: photoHousehold) else { return nil }
        return PhotoScope(owner: .init(identity), workspace: workspace, shop: shopID, generation: photoAccess.generation)
    }

    private struct PlaceSession: Equatable {
        let scope: InStorePlaceScope
        let accessGeneration, householdGeneration: UUID
    }
    private struct PlaceLoad: Equatable {
        let session: PlaceSession?
        let revision: UUID?
        let refresh: UUID
        let photoRequest: PhotoRequest
        let photoReady: Bool
    }
    @State private var placeSlot: InStorePlaceSlot?
    @State private var loadedPlaceSession: PlaceSession?
    @State private var placeRefresh = UUID()
    @State private var placeWrite: UUID?
    @State private var placeFailed = false
    @State private var unavailablePlace = false

    private var placeSession: PlaceSession? {
        guard let photoScope, let shop = model.shop, shop.id == shopID,
              let identity = CapturePrivateIdentity.current(access: photoAccess, household: photoHousehold) else { return nil }
        guard identity.subject == nil || photoHousehold.shoppingPlaceDeviceID != nil else { return nil }
        return PlaceSession(scope: InStorePlaceScope(identity: identity, workspace: photoScope.workspace, shop: shop,
                                                    enrollment: identity.subject == nil ? nil : photoHousehold.shoppingPlaceDeviceID),
                            accessGeneration: photoAccess.generation, householdGeneration: photoHousehold.generation)
    }

    private var placeLoad: PlaceLoad {
        PlaceLoad(session: placeSession, revision: model.shop?.revisionID, refresh: placeRefresh,
                  photoRequest: PhotoRequest(scope: photoScope, refresh: photoRefresh),
                  photoReady: loadedPhotoScope != nil && loadedPhotoScope == photoScope)
    }

    @State private var displayOwner = UUID()
    @State private var editingPrice: ShoppingLine?
    private struct NewList {
        let name: String
        let currency: Currency
        let workspace: UUID
    }
    @State private var newList: NewList?
    private typealias Focus = InStoreFocus
    private enum Destination: Hashable, Identifiable {
        case details(UUID), partial(UUID, UUID), savedDetails(UUID, UUID), options, find, nextStore, checklist
        case searchEntry(StoreSearchAddIntent, String)
        case cartBudget
        var id: Self { self }
    }
    @State private var destination: Destination?
    @State private var choosingList = false
    @State private var searching = false
    @State private var query = ""
    @State private var dinnerFilterID: UUID?
    @State private var searchReturnTargets: [Focus] = []
    private struct AislePosition {
        let row: Focus
        let anchor: UnitPoint
    }
    @State private var centerPosition: AislePosition?
    @State private var searchPosition: AislePosition?
    @State private var returnPosition: AislePosition?
    @State private var aisleHeight: CGFloat = 0
    @State private var aisleTop: CGFloat = 0
    @State private var subtotalTop: CGFloat = 0
    @State private var pickedRowInView: UUID?
    @State private var viewportAnchor: Focus?
    @FocusState private var editingSearch: Bool
    @State private var separateGrocery = false
    @State private var recoveryReturn: StoreSearchAddIntent?
    @AccessibilityFocusState private var recoveryFocus: StoreSearchAddIntent?
    @SceneStorage("inStoreScrollRow") private var previousSavedRow = ""
    @SceneStorage private var savedRow: String
    @State private var trackingAisle = false
    @State private var completedDetailRow: UUID?
    @State private var scrollToReturn = false
    @AccessibilityFocusState private var focus: Focus?
    @State private var pendingFocus: Focus?

    init(model: LedgerModel, shopID: UUID, openSelectedList: @escaping (UUID) -> Void) {
        self.model = model
        self.shopID = shopID
        self.openSelectedList = openSelectedList
        _savedRow = SceneStorage(wrappedValue: "", "inStoreScrollRow-\(shopID)")
    }

    var body: some View {
        currentShopContent
            .discardReminders(model: model, shopID: shopID)
            .shoppingSaveProgress(model.saving && model.error == nil)
            .onChange(of: scene) { _, phase in
                if phase != .active { retirePickFeedback() }
            }
            .onChange(of: reduceMotion) { _, reduced in
                if reduced { cue = nil }
            }
            .onDisappear(perform: retirePickFeedback)
            .sensoryFeedback(.selection, trigger: cue?.began) { _, date in
                date != nil && scene == .active && destination == nil
            }
            .navigationTitle(typeSize.isAccessibilitySize ? shoppingText("In store") : shoppingText("Shop in store"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.shop?.id == shopID && authorize() {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        if searching {
                            Button(ledgerText("Cancel"), action: endSearch)
                                .accessibilityIdentifier("inStoreEndSearch")
                        } else {
                            Button { destination = .options } label: {
                                Label(ledgerText("List options"), systemImage: "ellipsis.circle")
                            }
                            .accessibilityIdentifier("inStoreTripOptions")
                            Button { destination = .find } label: {
                                Label(quickGroceryText("Add a grocery"), systemImage: "plus")
                            }
                            .accessibilityHint(shopText("Choose whether you still need it or already picked it."))
                            .accessibilityIdentifier("tripAddFind")
                            .disabled(model.saving || model.hasPendingSave)
                            Button(action: beginSearch) {
                                Label(shelfText("Search this stop"), systemImage: "magnifyingglass")
                            }
                            .accessibilityIdentifier("inStoreSearch")
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    TripFinishButton(model: model, shopID: shopID, inspect: { destination = .details($0) }, finish: {
                        surfaces.shoppingCount.stop()
                        dismiss()
                    })
                        .accessibilityHint(shopText("Done closes store mode. It doesn’t record a purchase."))
                }
            }
            .task(id: PhotoRequest(scope: photoScope, refresh: photoRefresh)) {
                let scope = photoScope
                packagePhotos = [:]; loadedPhotoScope = nil
                guard let scope else { return }
                let target = CaptureTarget(workspaceID: scope.workspace, containerID: scope.shop, objectID: scope.shop,
                                           revision: 0, kind: .packageReference)
                guard let photos = try? await CaptureMediaStore.shared.packagePhotos(target: target, owner: scope.owner,
                    authorize: { photoScope == scope }), !Task.isCancelled, photoScope == scope else { return }
                packagePhotos = Dictionary(photos.map { ($0.target.objectID, $0) }, uniquingKeysWith: { first, _ in first })
                loadedPhotoScope = scope
            }
            .onReceive(NotificationCenter.default.publisher(for: PackageRowPhoto.changed)) { _ in
                packagePhotos = [:]; loadedPhotoScope = nil; photoRefresh = UUID()
            }
            .alert(savedPlaceText("This saved place is no longer available."), isPresented: $unavailablePlace) {
                Button(ledgerText("Done"), role: .cancel) {}
            }
            .task(id: placeLoad) { await loadPlace(placeLoad) }
            .task(id: placeSlot?.revision) {
                guard let place = placeSlot?.place else { return }
                let remaining = place.saved.addingTimeInterval(InStoreSavedPlace.lifetime).timeIntervalSinceNow
                if remaining > 0 {
                    do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                }
                placeRefresh = UUID()
            }
            .onReceive(NotificationCenter.default.publisher(for: CaptureMediaStore.savedPlaceChanged)) { notice in
                if notice.object as? UUID == model.sourceWorkspaceID { placeRefresh = UUID() }
            }
            .modifier(InStoreDisplayPreference(trip: shopID, owner: displayOwner, available: model.shop?.id == shopID && authorize()))
    }

    private var currentShopContent: some View {
        Group {
            if let shop = model.shop, shop.id == shopID {
                VStack(spacing: 0) {
                    if searching {
                        shoppingList(in: shop, filtering: true)
                    } else {
                        shoppingList(in: shop, filtering: false)
                    }
                }
                    .sheet(item: $editingPrice, onDismiss: createReviewedList) { line in
                        NavigationStack {
                            InStorePriceEditor(model: model, shop: shop, line: line) { name, currency in
                                guard authorize(), model.shop?.id == shopID, let workspace = model.sourceWorkspaceID else { return }
                                newList = NewList(name: name, currency: currency, workspace: workspace)
                                editingPrice = nil
                            }
                        }
                    }
                    .sheet(item: $destination, onDismiss: {
                        if let completedDetailRow {
                            returnToRow(completedDetailRow)
                            self.completedDetailRow = nil
                        } else if let recoveryReturn, searching {
                            recoveryFocus = recoveryReturn
                        }
                        recoveryReturn = nil
                    }) { value in
                        NavigationStack {
                            destinationContent(value, in: shop)
                        }
                    }
            }
        }
    }

    // Selecting a new trip removes the original in-store screen. Finish dismissing its price
    // sheet first so UIKit can return touch and accessibility focus to the destination list.
    private func createReviewedList() {
        guard let request = newList else { return }
        newList = nil
        Task {
            _ = await model.startShop(title: request.name, currency: request.currency, authorize: {
                authorize() && model.sourceWorkspaceID == request.workspace && model.shop?.id == shopID
            }, onSelected: { id in
                if authorize(), model.sourceWorkspaceID == request.workspace, model.shop?.id == id {
                    openSelectedList(id)
                }
            })
        }
    }

    private func shoppingList(in shop: ShoppingLedger, filtering: Bool) -> some View {
        let dinner = dinnerPantry.status(in: shop, ledger: model)
        let groups = model.workspace.listLayout.groups(shop: shop, excluding: dinner.excludedFromBuying)
        let matches = filtering ? searchMatches(in: shop) : nil
        let dinnerChoices = filtering ? AisleDinner.choices(in: shop) : []
        let selectedDinner = dinnerChoices.first { $0.id == dinnerFilterID }
        let combinedAmounts = selectedDinner?.combinedAmounts(in: shop) ?? [:]
        func included(_ line: ShoppingLine) -> Bool {
            guard filtering else { return true }
            if dinnerFilterID != nil && selectedDinner?.lineIDs.contains(line.id) != true { return false }
            return line.eligibleForStop(named: shop.currentStop.name) && (matches == nil || matches?[line.id] != nil)
        }
        let pendingMatches = Set(dinner.pending.flatMap(\.lines).filter(included).map(\.id))
        let active = groups.flatMap(\.lines)
        let aisleRows = groups.map { group in
            (aisle: group.aisle, lines: group.lines.filter { included($0) && available($0, shop: shop) })
        }.filter { !$0.lines.isEmpty }
        let visible = aisleRows.flatMap(\.lines)
        let outstanding = active.filter { included($0) && shop.outcomeAtCurrentStop($0) != nil }
        let basket = shop.inStorePickedLines
        // Money is always list-wide. Price and undo must both address a
        // grocery in the active results, even when a dinner is selected.
        let picked = filtering ? basket.filter(included) : basket
        let exclusions = shop.listExclusions
        let packages = shop.itemPackages
        return ScrollViewReader { reader in
            JournalList(sectionSpacing: 10) {
                if model.needsListSaveRecovery { LedgerSaveStatus(model: model) }
                if !filtering {
                    listAndStop(shop, remaining: visible.count, elsewhere: active.count - visible.count - outstanding.count,
                                finished: active.isEmpty && pendingMatches.isEmpty && !basket.isEmpty)
                    savedPlaceEntry(in: shop)
                }
                if filtering && (!dinnerChoices.isEmpty || dinnerFilterID != nil) {
                    Section {
                        Picker(currentStopSourceText("Show groceries for"), selection: $dinnerFilterID) {
                            Text(currentStopSourceText("All dinners and groceries")).tag(UUID?.none)
                            if let dinnerFilterID, selectedDinner == nil {
                                Text(currentStopSourceText("Dinner no longer available")).tag(Optional(dinnerFilterID))
                            }
                            ForEach(dinnerChoices) { dinner in
                                Text(verbatim: dinner.title).tag(Optional(dinner.id))
                            }
                        }.accessibilityIdentifier("inStore.dinnerFilter")
                        if dinnerFilterID != nil {
                            Text(currentStopSourceText("Amounts and subtotal are for your shopping list."))
                                .font(.footnote).foregroundStyle(Theme.secondary)
                        }
                    }
                }
                DinnerPantryReviewSection(shopID: shop.id,
                    reviews: filtering && dinnerFilterID != nil ? dinner.pending.filter { $0.id == dinnerFilterID } : dinner.pending,
                    matching: filtering ? pendingMatches : nil)
                if !filtering { TripDepartureSection(model: model, shop: shop) }
                ForEach(aisleRows, id: \.aisle) { group in
                    Section {
                        ForEach(group.lines) { line in
                            outstandingRow(line, shop: shop, visible: visible, exclusions: exclusions[line.id],
                                packages: packages[line.id] ?? [], hit: matches?[line.id], dinnerAmounts: combinedAmounts[line.id])
                        }
                    } header: {
                        aisleHeading(group.aisle.isEmpty ? shoppingText("To pick") : group.aisle, count: group.lines.count,
                                     explainsPicking: group.aisle == aisleRows.first?.aisle &&
                                        group.lines.contains { !$0.hasPartialTripPick })
                    }
                }
                if filtering && dinnerFilterID != nil && visible.isEmpty && outstanding.isEmpty && picked.isEmpty && pendingMatches.isEmpty {
                    Button(currentStopSourceText("No matching groceries. Show all dinners and groceries.")) { dinnerFilterID = nil }
                } else if let matches, visible.isEmpty && outstanding.isEmpty && picked.isEmpty && pendingMatches.isEmpty {
                    emptySearch(in: shop, matches: matches, covered: dinner.covered)
                } else if matches == nil && visible.isEmpty && pendingMatches.isEmpty {
                    Text(active.isEmpty ? shoppingText("No items left to pick.") : tripText("Nothing else to pick at this stop."))
                        .font(.headline).foregroundStyle(Theme.ink)
                }
                if !outstanding.isEmpty {
                    Section {
                        ForEach(outstanding) { line in
                            stillNeededRow(line, in: shop, filtering: filtering, packages: packages[line.id] ?? [], hit: matches?[line.id])
                        }
                    } header: {
                        aisleHeading(tripText("Still needed"), count: outstanding.count, symbol: "clock")
                    }
                }
                if !picked.isEmpty {
                    Section {
                        ForEach(picked) { line in
                            pickedRow(line, in: shop, filtering: filtering, packages: packages[line.id] ?? [], hit: matches?[line.id])
                                .background {
                                    if !inlineSubtotal, line.id == picked.first?.id {
                                        pickedVisibility(for: line.id)
                                    }
                                }
                        }
                    } header: {
                        aisleHeading(filtering ? shelfText("In your basket") : shoppingText("Picked items"),
                                     count: picked.count, symbol: "basket")
                    }
                }
                if inlineSubtotal && (!filtering || !picked.isEmpty) {
                    Section { subtotalSummary(shop, picks: picked, reader: reader).id(Focus.subtotal) }
                }
                if !filtering {
                    Section {
                        Button { destination = .nextStore } label: {
                            ShopActionLabel(tripText("Next store"), systemImage: "storefront")
                        }
                        .accessibilityIdentifier("tripNextStore")
                        WalkInReceiptComparisonLink(ledger: model, shop: shop, requests: receiptRequests)
                    } footer: {
                        Text(shopText("Done closes store mode. It doesn’t record a purchase."))
                            .font(.footnote).foregroundStyle(Theme.secondary).textCase(nil)
                    }.frame(minHeight: 44)
                }
            }
            .listStyle(.plain)
            .accessibilityIdentifier(filtering ? "inStoreSearchResults" : "inStoreAisle")
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
                aisleTop = frame.minY
                if !filtering { aisleHeight = frame.height }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if filtering {
                    searchField
                } else if shop.lines.lazy.filter({ !$0.isTrashed && !$0.isHandled }).prefix(6).count == 6 {
                    // Base visibility on the list, so checking a grocery cannot shift the aisle.
                    aisleIndex(groups: aisleRows, outstanding: outstanding, picked: picked) { target in
                        reader.scrollTo(target, anchor: .center)
                        if UIAccessibility.isVoiceOverRunning { focus = target }
                    }
                }
            }
            .coordinateSpace(name: "shoppingAisles")
            .onAppear {
                if !filtering, let position = returnPosition {
                    reader.scrollTo(position.row, anchor: position.anchor)
                    if UIAccessibility.isVoiceOverRunning { focus = position.row }
                    returnPosition = nil
                } else if !filtering, let id = restoredRow(), id != visible.first?.id {
                    if visible.contains(where: { $0.id == id }) || outstanding.contains(where: { $0.id == id }) {
                        reader.scrollTo(Focus.line(id), anchor: .top)
                    } else if basket.contains(where: { $0.id == id }) {
                        reader.scrollTo(Focus.picked(id), anchor: .top)
                    }
                }
                Task { @MainActor in await Task.yield(); trackingAisle = true }
            }
            .onPreferenceChange(TripVisibleRows.self) { rows in
                guard trackingAisle, !searching, scene == .active, authorize(),
                      let top = rows.filter({ $0.value.maxY > 0 }).min(by: { $0.value.minY < $1.value.minY })
                else { return }
                viewportAnchor = top.key
                if let center = rows.filter({ $0.key != .subtotal && $0.value.maxY > 0 && $0.value.minY < aisleHeight })
                    .min(by: { abs($0.value.midY - aisleHeight / 2) < abs($1.value.midY - aisleHeight / 2) }) {
                    let span = aisleHeight - center.value.height
                    let fraction = span > 0 ? min(1, max(0, center.value.minY / span)) : 0
                    centerPosition = AislePosition(row: center.key, anchor: UnitPoint(x: 0.5, y: fraction))
                }
                switch top.key {
                case .line(let id), .picked(let id): remember(id)
                case .subtotal: break
                }
            }
            .disabled(model.saving)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !filtering || !editingSearch {
                    if inlineSubtotal {
                        if let last = picked.first, last.canUndoInStore {
                            reachableUndo(last, in: shop)
                        }
                    } else {
                        subtotalSummary(shop, picks: picked, reader: reader)
                            .padding(.horizontal).padding(.vertical, 7).background(Theme.surface)
                            .overlay(alignment: .top) { Divider() }
                            .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minY }) { top in
                                subtotalTop = top
                            }
                    }
                }
            }
            .onChange(of: pendingFocus) { _, target in
                guard let target, filtering == searching, scene == .active, authorize(),
                      model.shop?.id == shopID else { return }
                if UIAccessibility.isVoiceOverRunning || scrollToReturn {
                    switch target {
                    case .line, .picked:
                        // At large type the pinned aisle heading can cover a checkbox that List considers visible.
                        let centerRow = UIAccessibility.isVoiceOverRunning || (typeSize.isAccessibilitySize && scrollToReturn)
                        let anchor: UnitPoint? = centerRow ? .center : nil
                        reader.scrollTo(target, anchor: anchor)
                    case .subtotal:
                        if inlineSubtotal { reader.scrollTo(Focus.subtotal, anchor: .top) }
                    }
                }
                Task { @MainActor in
                    await Task.yield()
                    guard pendingFocus == target else { return }
                    if scene == .active && authorize() && model.shop?.id == shopID && filtering == searching {
                        focus = target
                    }
                    scrollToReturn = false
                    pendingFocus = nil
                }
            }
        }
    }

    private func aisleHeading(_ title: String, count: Int, symbol: String? = nil, explainsPicking: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let symbol, !typeSize.isAccessibilitySize {
                Image(systemName: symbol).foregroundStyle(Theme.action).accessibilityHidden(true)
            }
            Text(verbatim: title).font(.headline).foregroundStyle(Theme.ink)
                .lineLimit(2).truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
            if !explainsPicking { Spacer(minLength: 4) }
            Text(count, format: .number).font(.subheadline.weight(.semibold)).monospacedDigit()
                .foregroundStyle(Theme.secondary).fixedSize()
            if explainsPicking && !typeSize.isAccessibilitySize {
                Spacer(minLength: 0)
                ViewThatFits(in: .horizontal) {
                    Text(shopText("Tap a row to pick")).font(.footnote).fixedSize()
                    EmptyView()
                }
                .foregroundStyle(Theme.secondary).accessibilityHidden(true)
            }
        }
        .textCase(nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func aisleIndex(groups: [(aisle: String, lines: [ShoppingLine])], outstanding: [ShoppingLine],
                           picked: [ShoppingLine], jump: @escaping (Focus) -> Void) -> some View {
        Menu {
            ForEach(groups, id: \.aisle) { group in
                if let first = group.lines.first {
                    let title = group.aisle.isEmpty ? shoppingText("To pick") : group.aisle
                    Button(shoppingFormat("%@ (%lld)", title, Int64(group.lines.count))) { jump(.line(first.id)) }
                }
            }
            if let last = groups.last?.lines.last, groups.last?.lines.count ?? 0 > 1 {
                Button(shoppingFormat("Last to pick: %@", last.name)) { jump(.line(last.id)) }
            }
            if let first = outstanding.first {
                Button(shoppingFormat("%@ (%lld)", tripText("Still needed"), Int64(outstanding.count))) { jump(.line(first.id)) }
            }
            if let first = picked.first {
                Button(shoppingFormat("%@ (%lld)", shoppingText("Picked items"), Int64(picked.count))) { jump(.picked(first.id)) }
            }
            Divider()
            Button { destination = .checklist } label: {
                Label(shoppingText("Checklist in list order"), systemImage: "checklist")
            }
        } label: {
            HStack(spacing: 6) {
                if typeSize.isAccessibilitySize {
                    // Leave the pinned row's full width for the localized title.
                    Text(shoppingText("Jump to section"))
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Label(shoppingText("Jump to section"), systemImage: "list.bullet.indent")
                }
            }
            .foregroundStyle(Theme.action)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .disabled(groups.isEmpty && outstanding.isEmpty && picked.isEmpty)
        .accessibilityIdentifier("inStoreSectionIndex")
        .padding(.horizontal)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func currentPhoto(for id: UUID) -> PackageRowPhoto? {
        guard loadedPhotoScope != nil, loadedPhotoScope == photoScope, let photo = packagePhotos[id],
              photo.matchesCurrentGroceries(in: model.workspace) else { return nil }
        return photo
    }

    private func searchMatches(in shop: ShoppingLedger) -> [UUID: CurrentStopSearchHit]? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard searching, !term.isEmpty else { return nil }
        let lines = shop.searchResults(term, department: { model.workspace.listLayout.department(for: $0, in: shop) })
        var matches = Dictionary(uniqueKeysWithValues: lines.map { ($0.line.id, CurrentStopSearchHit(fields: $0.evidence, spansFields: $0.spansFields)) })
        for (id, photo) in packagePhotos where photo.cue.localizedStandardContains(term) {
            if currentPhoto(for: id) != nil {
                matches[id, default: CurrentStopSearchHit()].photoCue = true
            }
        }
        return matches
    }

    @ViewBuilder private func emptySearch(in shop: ShoppingLedger, matches: [UUID: CurrentStopSearchHit],
                                           covered: Set<UUID>) -> some View {
        let existing = shop.lines.filter { !$0.isTrashed && matches[$0.id] != nil }
        if existing.isEmpty {
            Section {
                recoveryActions
                StoreSearchScope(shop: shop)
            } header: {
                Text(shelfText("No matching groceries at this stop.")).textCase(nil)
            }
        } else {
            Section {
                Text(shelfText("No matching groceries at this stop."))
                StoreSearchScope(shop: shop)
            }
            Section(tripText("Already on this list")) {
                ForEach(existing) { line in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: line.name).font(.headline)
                        if line.isChecked { Text(shelfText("In your basket")) }
                        else if covered.contains(line.id) { Text(tripText("Covered at home")) }
                        else if line.isHandled { Text(tripText("Handled on this list")) }
                        if let stores = line.preferredStores, !stores.isEmpty {
                            Text(verbatim: stores.formatted(.list(type: .or)))
                        }
                        searchDetails(line, in: shop, hit: matches[line.id], showAisle: true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("inStoreSearchExisting-" + line.id.uuidString)
                }
            }
            let addSeparate = tripText("Add a separate grocery")
            DisclosureGroup(addSeparate, isExpanded: $separateGrocery) {
                recoveryActions
            }
            .disclosureGroupStyle(LabeledFormDisclosureStyle(label: addSeparate, identifier: "inStoreSearch.addSeparate"))
        }
    }

    @ViewBuilder private var recoveryActions: some View {
        ForEach(StoreSearchAddIntent.allCases, id: \.self) { intent in
            Button {
                guard authorize(), model.shop?.id == shopID else { return }
                editingSearch = false
                recoveryReturn = intent
                destination = .searchEntry(intent, query)
            } label: {
                Label(intent.title, systemImage: intent == .needed ? "checklist" : "basket")
                    .frame(minHeight: 44, alignment: .leading)
            }
            .accessibilityFocused($recoveryFocus, equals: intent)
            .accessibilityIdentifier("inStoreSearch." + intent.rawValue)
            .disabled(model.saving || model.hasPendingSave)
        }
    }

    @ViewBuilder private var searchField: some View {
        if searching {
            HStack {
                TextField(shelfText("Search this stop"), text: $query)
                    .textFieldStyle(WorkingInputStyle()).focused($editingSearch).submitLabel(.search)
                    .onSubmit { editingSearch = false }
                    .accessibilityIdentifier("inStoreSearchQuery")
                    .onAppear { editingSearch = true }
                    .onChange(of: query) { previous, current in
                        separateGrocery = false
                        if !previous.isEmpty && current.isEmpty && searching { endSearch() }
                    }
                if editingSearch {
                    Button { editingSearch = false } label: {
                        Image(systemName: "keyboard.chevron.compact.down").frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(quickGroceryText("Dismiss keyboard"))
                    .accessibilityIdentifier("inStoreSearch.dismissKeyboard")
                }
                if !query.isEmpty {
                    Button(action: endSearch) {
                        Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(shelfText("Clear search and return to aisle"))
                    .accessibilityIdentifier("inStoreClearSearch")
                }
            }
            .padding(.horizontal).padding(.vertical, 4).background(.bar)
        }
    }

    private func aisleFocusOrder(in shop: ShoppingLedger) -> [Focus] {
        let covered = dinnerPantry.status(in: shop, ledger: model).excludedFromBuying
        let rows = model.workspace.listLayout.groups(shop: shop, excluding: covered).flatMap(\.lines)
        return rows.filter { available($0, shop: shop) }.map { .line($0.id) } +
            rows.filter { shop.outcomeAtCurrentStop($0) != nil }.map { .line($0.id) } +
            shop.inStorePickedLines.map { .picked($0.id) } + [.subtotal]
    }

    private func beginSearch() {
        guard let shop = model.shop, shop.id == shopID else { return }
        let order = aisleFocusOrder(in: shop)
        let position: AislePosition?
        if UIAccessibility.isVoiceOverRunning, let focus {
            position = AislePosition(row: focus, anchor: .center)
        } else {
            position = centerPosition ?? viewportAnchor.map { AislePosition(row: $0, anchor: .top) }
        }
        searchPosition = position
        if let anchor = position?.row, let index = order.firstIndex(of: anchor) {
            // The saved grocery may be picked or removed while searching.
            let following = order[index...].filter { $0 != .subtotal }
            let preceding = order.prefix(index).reversed()
            searchReturnTargets = anchor == .subtotal ? [.subtotal] : following + preceding + [.subtotal]
        } else {
            searchReturnTargets = []
        }
        searching = true
    }

    private func endSearch() {
        editingSearch = false
        if let shop = model.shop, shop.id == shopID {
            let remaining = Set(aisleFocusOrder(in: shop))
            if let target = searchReturnTargets.first(where: remaining.contains) {
                let alignment = target == searchPosition?.row ? (searchPosition?.anchor ?? .center) : .center
                returnPosition = AislePosition(row: target, anchor: alignment)
            }
        }
        pendingFocus = nil
        searchReturnTargets = []
        searchPosition = nil
        searching = false
        dinnerFilterID = nil
        query = ""
    }

    @ViewBuilder private func destinationContent(_ value: Destination, in shop: ShoppingLedger) -> some View {
        switch value {
        case let .details(id):
            itemDetails(id)
        case let .partial(id, revision):
            itemDetails(id, partialRevision: revision)
        case let .savedDetails(id, revision):
            if let slot = placeSlot, slot.revision == revision, let place = slot.place, place.line == id,
               resolvedPlace(place) != nil {
                itemDetails(id)
            } else {
                Text(savedPlaceText("This saved place is no longer available."))
                    .toolbar { closeSheet }
            }
        case let .searchEntry(intent, wording):
            TripFindEntry(model: model, shop: shop, searchIntent: intent, prefill: wording) { id in
                if let line = model.shop?.lines.first(where: { $0.id == id }) { query = line.name }
                completedDetailRow = id
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ledgerText("Cancel")) { destination = nil }
                        .accessibilityIdentifier("inStoreSearch.cancelEntry")
                }
            }
        case .find:
            TripFindEntry(model: model, shop: shop, onSaved: { completedDetailRow = $0 })
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(ledgerText("Cancel")) { destination = nil }
                            .accessibilityIdentifier("tripFind.cancel")
                    }
                }
        case .nextStore:
            TripNextStoreEntry(model: model, shopID: shopID).toolbar { closeSheet }
        case .checklist:
            checklist.toolbar { closeSheet }
        case .cartBudget:
            CartBudgetReview(model: model, shopID: shopID) { destination = nil }
                .toolbar { closeSheet }
        case .options:
            JournalList {
                if !model.isRecoveredCopy {
                    ShoppingCountControl(activity: surfaces.shoppingCount, shop: shopID)
                }
                Section(tripText("Basket tools")) {
                    NavigationLink { checklist } label: {
                        ShopActionLabel(shoppingText("Checklist in list order"), systemImage: "checklist")
                    }
                    .accessibilityIdentifier("inStoreOpenChecklist")
                    NavigationLink { NewComparisonDestination() } label: {
                        ShopActionLabel(tr("Compare pack prices"), systemImage: "arrow.left.arrow.right")
                    }.accessibilityIdentifier("inStoreComparePacks")
                    NavigationLink { ShopPackLookupEntry(ledger: model, shopID: shopID) } label: {
                        ShopActionLabel(pantryText("Buy this pack again"), systemImage: "barcode.viewfinder")
                    }
                    PantryShelfPhotoLink()
                    if !model.isRecoveredCopy {
                        NavigationLink {
                            CartBudgetReview(model: model, shopID: shopID) { destination = nil }
                        } label: {
                            ShopActionLabel(shelfText("Trim the cart"), detail: shelfText("Household · Find the fewest changes to fit your limit."),
                                            systemImage: "cart.badge.minus")
                        }.accessibilityIdentifier("cartBudget.open")
                    }
                }
                Section(tripText("List and sharing")) {
                    NavigationLink {
                        LedgerLayoutEditor(model: model, shop: shop)
                    } label: {
                        ShopActionLabel(ledgerText("List order and aisles"), systemImage: "list.bullet.indent")
                    }
                    NavigationLink { TripHandoffEntry(model: model, shopID: shopID) } label: {
                        ShopActionLabel(tripText("Share selected items"), systemImage: "square.and.arrow.up")
                    }.accessibilityIdentifier("tripShare.previewCopy")
                    FamilyPermissionGuideLink(title: GuardianCopy.text("Child permissions")) { destination = nil }
                }
                InStoreDisplayToggle(owner: displayOwner)
            }.navigationTitle(ledgerText("List options")).toolbar { closeSheet }
        }
    }

    private var checklist: some View {
        StoreOrderChecklist(model: model, shopID: shopID) { line, shop in
            if line.isChecked && line.tripUndo?.action == .pick {
                undo(line, in: shop, updateAisleFocus: false)
            } else {
                changePick(line, in: shop, checked: !line.isChecked, next: line.id, updateAisleFocus: false)
            }
        }
    }

    private func itemDetails(_ id: UUID, partialRevision: UUID? = nil) -> some View {
        TripItemDetail(model: model, shopID: shopID, lineID: id, onSaved: { completedDetailRow = $0 },
                       placeActions: placeActions(for: id), partialRevision: partialRevision) { shop, line in
            if authorize() {
                let hit = searching ? searchMatches(in: shop)?[line.id] : nil
                nameSource(hit)
                searchDetails(line, in: shop, hit: hit, showAisle: searching, fullText: true)
                NavigationLink {
                    NewComparisonDestination(item: line.name, currency: shop.basis.currency)
                } label: {
                    ShopActionLabel(tr("Compare pack prices"), systemImage: "arrow.left.arrow.right")
                }
                .accessibilityIdentifier("inStoreCompareThisGrocery")
                if !model.isRecoveredCopy {
                    HomeItemCheckLink(item: line.name)
                    StapleProductLink(name: line.name)
                }
            }
        }
        .onAppear { if authorize() { completedDetailRow = id } }
        .toolbar { closeSheet }
    }

    private func reviewedPlace(_ id: UUID, in session: PlaceSession) -> InStoreSavedPlace? {
        guard placeSession == session, loadedPhotoScope != nil, loadedPhotoScope == photoScope,
              let shop = model.shop, !dinnerPantry.status(in: shop, ledger: model).excludedFromBuying.contains(id) else { return nil }
        return InStoreSavedPlace.make(scope: session.scope, lineID: id, workspace: model.workspace, photo: currentPhoto(for: id))
    }

    private func resolvedPlace(_ place: InStoreSavedPlace) -> ShoppingLine? {
        guard let session = placeSession, loadedPlaceSession == session, place.isLive(at: .now),
              place.matches(reviewedPlace(place.line, in: session)) else { return nil }
        return model.shop?.lines.first { $0.id == place.line }
    }

    @ViewBuilder private func savedPlaceEntry(in shop: ShoppingLedger) -> some View {
        if let slot = placeSlot, let place = slot.place, let line = resolvedPlace(place), let session = placeSession {
            Button {
                Task { @MainActor in
                    do {
                        guard let owner = photoScope?.owner else { return }
                        let current = try await CaptureMediaStore.shared.savedPlace(in: session.scope, photoOwner: owner,
                            authorize: { placeSession == session && resolvedPlace(place) != nil })
                        guard current?.revision == slot.revision, resolvedPlace(place) != nil,
                              destination == nil, !searching else {
                            if placeSession == session { unavailablePlace = true }
                            placeRefresh = UUID()
                            return
                        }
                        completedDetailRow = line.id
                        destination = .savedDetails(line.id, slot.revision)
                    } catch {
                        if placeSession == session { unavailablePlace = true }
                        placeRefresh = UUID()
                    }
                }
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: String(format: savedPlaceText("Return to %@"), locale: .current, line.name))
                            .font(.body.weight(.medium))
                        let measure = TripMeasure(shop, line: line, packages: shop.itemPackages[line.id] ?? [])
                        if let amount = shop.tripAmountLabel(line, measure: measure) { Text(verbatim: amount) }
                        if let pack = measure?.packNote { Text(verbatim: pack) }
                        if !line.notes.isEmpty { Text(verbatim: CurrentStopSourceCaption.note.rowLiteral(line.notes)) }
                        if let cue = currentPhoto(for: line.id)?.cue, !cue.isEmpty { Text(verbatim: cue) }
                        if let outcome = shop.outcomeAtCurrentStop(line) {
                            Text(tripText(outcome == .unavailable ? "Couldn’t find it at this stop" : "Left for next time"))
                        }
                    }.font(.subheadline)
                } icon: {
                    Image(systemName: "bookmark").foregroundStyle(Theme.action).accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }.accessibilityIdentifier("inStorePlace.return")
        }
    }

    private func placeActions(for id: UUID) -> InStorePlaceActions? {
        guard let session = placeSession, loadedPlaceSession == session,
              let candidate = reviewedPlace(id, in: session) else { return nil }
        let slot = placeSlot
        let marked = slot?.place?.line == id && slot?.place?.matches(candidate) == true
        return InStorePlaceActions(marked: marked, replacing: !marked && slot?.place != nil,
                                   busy: placeWrite != nil || model.saving || model.hasPendingSave, failed: placeFailed,
                                   save: { changePlace(to: candidate.atSaveTime(), expected: slot?.revision, in: session) },
                                   clear: { changePlace(to: nil, expected: slot?.revision, in: session) })
    }

    @MainActor private func changePlace(to value: InStoreSavedPlace?, expected: UUID?, in session: PlaceSession) {
        guard placeWrite == nil, loadedPlaceSession == session, placeSession == session, placeSlot?.revision == expected,
              !model.saving, !model.hasPendingSave else { return }
        let operation = UUID()
        placeWrite = operation
        placeFailed = false
        Task { @MainActor in
            defer { if placeWrite == operation { placeWrite = nil } }
            do {
                try await CaptureMediaStore.shared.updateSavedPlace(in: session.scope, expected: expected, place: value) {
                    guard placeSession == session, !model.saving, !model.hasPendingSave else { return false }
                    guard let value else { return true }
                    return value.matches(reviewedPlace(value.line, in: session))
                }
                if value == nil, case .savedDetails = destination { destination = nil }
            } catch { if placeSession == session { placeFailed = true } }
            placeRefresh = UUID()
        }
    }

    @MainActor private func loadPlace(_ request: PlaceLoad) async {
        if loadedPlaceSession != request.session { placeSlot = nil; loadedPlaceSession = nil; placeFailed = false }
        guard let session = request.session, request.photoReady else { return }
        do {
            let slot = try await CaptureMediaStore.shared.savedPlace(in: session.scope, authorize: { placeSession == session })
            guard !Task.isCancelled, placeLoad == request else { return }
            if let slot, let place = slot.place,
               !place.isLive(at: .now) || !place.matches(reviewedPlace(place.line, in: session)) {
                placeSlot = nil
                try await CaptureMediaStore.shared.updateSavedPlace(in: session.scope, expected: slot.revision, place: nil,
                                                                  authorize: { placeLoad == request })
                return
            }
            placeSlot = slot
            loadedPlaceSession = session
        } catch {
            if !Task.isCancelled && placeLoad == request { loadedPlaceSession = nil; placeSlot = nil }
        }
    }

    private func listAndStop(_ shop: ShoppingLedger, remaining: Int, elsewhere: Int, finished: Bool) -> some View {
        Section {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    listPicker(shop)
                    Label {
                        Text(verbatim: shop.currentStop.name.isEmpty ? tripText("No store named") : shop.currentStop.name)
                    } icon: {
                        Image(systemName: "storefront").accessibilityHidden(true)
                    }
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                    Text(tripFormat("To pick at this stop · %lld", Int64(remaining)))
                        .font(.subheadline.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(Theme.ink)
                        .accessibilityIdentifier("inStore.remainingAtStop")
                    if elsewhere > 0 {
                        Text(shopFormat("At other stores · %lld", Int64(elsewhere)))
                            .font(.subheadline).monospacedDigit().foregroundStyle(Theme.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                if !inlineSubtotal {
                    ShopPear(pose: finished ? .checked : .basket, size: 66, acknowledgement: pickCount)
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder private func listPicker(_ shop: ShoppingLedger) -> some View {
        let others = model.workspace.shops.filter { $0.id != shop.id }
        let title = privateListLabel(shop, among: model.workspace.shops)
        let listLabel = tripFormat("Shopping list · %@", title)
        if others.isEmpty {
            Text(verbatim: title).marketJournalTitle(.title2)
                .accessibilityLabel(listLabel)
        } else {
            Button { choosingList = true } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: title).marketJournalTitle(.title2)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .multilineTextAlignment(.leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(listLabel)
            .accessibilityHint(tripText("Open another shopping list"))
            .accessibilityIdentifier("inStoreListPicker")
            .disabled(model.saving || model.hasPendingSave)
            .confirmationDialog(tripText("Open another shopping list"), isPresented: $choosingList, titleVisibility: .visible) {
                ForEach(others, id: \.id) { item in
                    Button(privateListLabel(item, among: model.workspace.shops)) {
                        Task {
                            await model.selectShop(item.id, authorize: {
                                authorize() && model.shop?.id == shopID &&
                                    model.workspace.shops.contains { $0.id == item.id }
                            }, onSelected: { id in
                                if authorize() { openSelectedList(id) }
                            })
                        }
                    }
                }
                Button(ledgerText("Cancel"), role: .cancel) {}
            }
        }
    }

    private var closeSheet: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(ledgerText("Done")) { destination = nil }
        }
    }

    private func available(_ line: ShoppingLine, shop: ShoppingLedger) -> Bool {
        shop.outcomeAtCurrentStop(line) == nil && line.eligibleForStop(named: shop.currentStop.name)
    }

    private func stillNeededRow(_ line: ShoppingLine, in shop: ShoppingLedger, filtering: Bool, packages: [BasketPackage], hit: CurrentStopSearchHit?) -> some View {
        let measure = TripMeasure(shop, line: line, packages: packages)
        return VStack(alignment: .leading, spacing: 4) {
            Button { destination = .details(line.id) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        nameSource(hit)
                        Text(verbatim: line.name).font(.headline).foregroundStyle(Theme.ink)
                        if let quantity = shop.tripAmountLabel(line, measure: measure) {
                            Text(verbatim: quantity).monospacedDigit().foregroundStyle(Theme.secondary)
                        }
                        if filtering { searchDetails(line, in: shop, hit: hit) }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "info.circle").font(.title3).accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .multilineTextAlignment(.leading).contentShape(Rectangle())
            }
            .accessibilityHint(tripText("Opens item details."))
            .accessibilityFocused($focus, equals: .line(line.id))
            Text(tripText(shop.isLeftForNextTrip(line) ? "Left for next time" : "Couldn’t find it at this stop"))
                .font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary)
            if line.tripUndo != nil {
                Button { undo(line, in: shop) } label: {
                    Label(tripFormat("Undo for %@", line.name), systemImage: "arrow.uturn.backward")
                        .multilineTextAlignment(.leading).frame(minHeight: 44)
                }.disabled(model.saving || model.hasPendingSave)
            }
        }.buttonStyle(.borderless).id(Focus.line(line.id))
            .background(TripRowPosition(row: .line(line.id)))
    }

    private func outstandingRow(_ line: ShoppingLine, shop: ShoppingLedger, visible: [ShoppingLine], exclusions: String?,
                                packages: [BasketPackage], hit: CurrentStopSearchHit?, dinnerAmounts: [String]?) -> some View {
        let measure = TripMeasure(shop, line: line, packages: packages)
        let amount = shop.tripAmountLabel(line, measure: measure)
        let rowAmount = shop.groceryRowAmount(line, measure: measure)
        let quickPart = rowAmount != nil && canPickPart(of: line, in: shop, measure: measure)
        let dinnerCaption = dinnerAmounts.map { currentStopSourceText("From this dinner") + " · " + $0.formatted(.list(type: .and)) }
        let spokenAmount = [amount, dinnerCaption].compactMap { $0 }.joined(separator: ", ")
        let department = model.workspace.listLayout.department(for: line, in: shop)
        let showDepartment = !department.isEmpty && model.workspace.listLayout.layout(for: shop).mode != .aisle
        let photo = currentPhoto(for: line.id)
        let noteCaption: CurrentStopSourceCaption = hit?.noteCaption ?? .note
        let source = rowSourceValue(line, department: showDepartment ? department : "",
                                    amount: spokenAmount.isEmpty ? nil : spokenAmount, exclusions: exclusions, photo: photo, hit: hit)
        let layout = typeSize.isAccessibilitySize && quickPart
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 6))
        return layout {
            Button {
                let next: UUID? = visible.firstIndex(where: { $0.id == line.id }).flatMap { index in
                    if index + 1 < visible.count { return visible[index + 1].id }
                    return index > 0 ? visible[index - 1].id : nil
                }
                changePick(line, in: shop, checked: true, next: next)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: line.hasPartialTripPick ? "circle.lefthalf.filled" : "circle")
                        .font(.title3).foregroundStyle(line.hasPartialTripPick ? Theme.action : Theme.controlEdge)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        nameSource(hit)
                        GroceryNameAndAmount(name: line.name, amount: quickPart ? nil : rowAmount)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel([line.name, amount].compactMap { $0 }.joined(separator: ", "))
                        if let dinnerCaption {
                            Text(verbatim: dinnerCaption).font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                        if hit?.contains(.department) == true {
                            CurrentStopSourceText(caption: hit?.departmentCaption ?? .department, literal: department)
                        } else if showDepartment {
                            Text(verbatim: department).font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                        if !model.isRecoveredCopy, let pin = staples[line.name] { StapleProductLabel(pin: pin) }
                        if let coupon = line.pinnedCoupon { InStoreCouponPickLabel(coupon: coupon, line: line) }
                        if !line.notes.isEmpty {
                            CurrentStopSourceText(caption: noteCaption, literal: line.notes)
                        }
                        originalSources(hit)
                        if let exclusions { Text(exclusions) }
                        TripRequestSummary(shop: shop, line: line)
                        receiptRequestLabel(line)
                        if let photo {
                            Text(verbatim: CurrentStopSourceCaption.photoCue(for: photo, matched: hit?.photoCue == true).title).font(.caption).foregroundStyle(Theme.secondary)
                            PackagePhotoRowLabel(photo: photo)
                        }
                    }.foregroundStyle(Theme.ink)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(shop.pickReviewLabel(for: line) ?? ledgerFormat("Check %@", line.name))
            .accessibilityValue(source)
            .accessibilityFocused($focus, equals: .line(line.id))
            .accessibilityIdentifier("inStoreCheck-\(line.id)")
            HStack(spacing: 6) {
                if quickPart, let rowAmount {
                    partButton(line: line, amount: rowAmount, spoken: amount, revision: shop.revisionID)
                }
                Button { destination = .details(line.id) } label: {
                    Image(systemName: "info.circle").font(.title3)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(ledgerFormat("Details for %@", line.name))
                .accessibilityValue(source)
                .accessibilityHint(tripText("Shows dinner, pick part and store options."))
                .accessibilityIdentifier("tripDetails-\(line.id)")
            }
        }.buttonStyle(.borderless).disabled(model.saving || model.hasPendingSave)
        .discardReminder(for: line)
        .background(TripRowPosition(row: .line(line.id)))
        .id(Focus.line(line.id))
    }


    private func canPickPart(of line: ShoppingLine, in shop: ShoppingLedger, measure: TripMeasure?) -> Bool {
        guard !line.hasPartialTripPick, shop.outcomeAtCurrentStop(line) == nil else { return false }
        if let measure {
            if let size = measure.perPack { return measure.need.amount > size }
            return measure.need.unit != .count || measure.need.amount > .one
        }
        return (GroceryPackageCount(reviewedSources: shop.contributions(forLineID: line.id))?.count ?? 0) > 1
    }

    private func partButton(line: ShoppingLine, amount: String, spoken: String?, revision: UUID) -> some View {
        Button { destination = .partial(line.id, revision) } label: {
            HStack(spacing: 6) {
                Text(verbatim: amount).monospacedDigit()
                Image(systemName: "circle.lefthalf.filled").accessibilityHidden(true)
            }
            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(Theme.action.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .frame(minWidth: 48, minHeight: 48)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(shopFormat("Pick part of %@", line.name))
        .accessibilityValue(spoken ?? amount)
        .accessibilityIdentifier("tripPartShortcut-\(line.id)")
    }

    private func remember(_ id: UUID) {
        guard let workspace = model.sourceWorkspaceID else { return }
        let scoped = [workspace, shopID, id].map(\.uuidString).joined(separator: "/")
        if savedRow != scoped { savedRow = scoped }
    }

    private func restoredRow() -> UUID? {
        let parts = (savedRow.isEmpty ? previousSavedRow : savedRow).split(separator: "/").map(String.init)
        guard authorize(), parts.count == 3, parts[0] == model.sourceWorkspaceID?.uuidString,
              parts[1] == shopID.uuidString else { return nil }
        return UUID(uuidString: parts[2])
    }

    private func returnToRow(_ id: UUID) {
        guard let shop = model.shop else { return }
        scrollToReturn = true
        guard let line = shop.lines.first(where: { $0.id == id && !$0.isTrashed && !$0.isHandled }),
              line.isChecked || shop.outcomeAtCurrentStop(line) != nil || available(line, shop: shop) else {
            let next = model.workspace.listLayout.groups(shop: shop).flatMap(\.lines).first { available($0, shop: shop) }
            pendingFocus = next.map { .line($0.id) } ?? .subtotal
            return
        }
        remember(id)
        pendingFocus = line.isChecked ? .picked(id) : .line(id)
    }

    private var receiptRequests: Binding<ReceiptRequests> {
        let scope = model.requestScope(shopID: shopID, access: photoAccess, household: photoHousehold)
        return Binding(get: {
            guard authorize() else { return ReceiptRequests() }
            return model.receiptRequests(in: scope, access: photoAccess, household: photoHousehold)
        }, set: { value in
            guard authorize() else { return }
            model.setReceiptRequests(value, in: scope, access: photoAccess, household: photoHousehold)
        })
    }

    private func receiptRequestCaption(_ line: ShoppingLine) -> String? {
        guard model.hasReceiptRequests else { return nil }
        let names = receiptRequests.wrappedValue.names(for: line.id)
        return names.isEmpty ? nil : receiptSplitFormat("Requested by %@", names.formatted(.list(type: .and)))
    }

    @ViewBuilder private func receiptRequestLabel(_ line: ShoppingLine) -> some View {
        if let caption = receiptRequestCaption(line) {
            Label(caption, systemImage: "person.2").font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.action).privacySensitive()
        }
    }

    private func rowSourceValue(_ line: ShoppingLine, department: String, amount: String? = nil,
                                exclusions: String? = nil, photo: PackageRowPhoto?, hit: CurrentStopSearchHit?) -> String {
        let note: CurrentStopSourceCaption = hit?.noteCaption ?? .note
        var words = [amount, receiptRequestCaption(line)]
        if !model.isRecoveredCopy { words.append(staples[line.name]?.spoken) }
        if hit?.spansFields == true {
            words.append(currentStopSourceText("Search words span saved fields."))
        } else if hit?.contains(.name) == true {
            words.append(CurrentStopSourceCaption.name.title)
        }
        if let field = hit?.fields.first(where: { $0.field == .department }) {
            words.append((hit?.departmentCaption ?? .department).spoken(field.text))
        } else if !department.isEmpty {
            words.append(department)
        }
        if !line.notes.isEmpty { words.append(note.spoken(line.notes)) }
        let originals = hit?.originalFields ?? []
        for field in originals.prefix(CurrentStopSearchHit.rowEntryLimit) {
            let caption: CurrentStopSourceCaption = field.field == .originalEntry ? .entry : .entryNote
            words.append(caption.spoken(field.text))
        }
        if originals.count > CurrentStopSearchHit.rowEntryLimit { words.append(currentStopSourceText("More matching entries in Item details.")) }
        words.append(exclusions)
        if let photo { words.append(CurrentStopSourceCaption.photoCue(for: photo, matched: hit?.photoCue == true).spoken(photo.cue)) }
        return words.compactMap { $0 }.joined(separator: ", ")
    }

    @ViewBuilder private func nameSource(_ hit: CurrentStopSearchHit?) -> some View {
        if hit?.spansFields == true {
            Text(verbatim: currentStopSourceText("Search words span saved fields.")).font(.caption).foregroundStyle(Theme.secondary)
        } else if hit?.contains(.name) == true {
            Text(verbatim: CurrentStopSourceCaption.name.title).font(.caption).foregroundStyle(Theme.secondary)
        }
    }

    @ViewBuilder private func originalSources(_ hit: CurrentStopSearchHit?, fullText: Bool = false) -> some View {
        if let hit {
            let originals = hit.originalFields
            let count = fullText ? originals.count : CurrentStopSearchHit.rowEntryLimit
            ForEach(originals.prefix(count), id: \.self) { source in
                CurrentStopSourceText(caption: source.field == .originalEntry ? .entry : .entryNote,
                                      literal: source.text, fullText: fullText)
            }
            if originals.count > count {
                Text(verbatim: currentStopSourceText("More matching entries in Item details."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
        }
    }

    @ViewBuilder private func searchDetails(_ line: ShoppingLine, in shop: ShoppingLedger, hit: CurrentStopSearchHit?, showAisle: Bool = true, fullText: Bool = false) -> some View {
        let aisle = model.workspace.listLayout.department(for: line, in: shop)
        if showAisle && !aisle.isEmpty {
            if hit?.contains(.department) == true {
                CurrentStopSourceText(caption: hit?.departmentCaption ?? .department, literal: aisle, fullText: fullText)
            } else {
                Text(verbatim: aisle).foregroundStyle(Theme.secondary)
            }
        }
        if !line.notes.isEmpty {
            CurrentStopSourceText(caption: hit?.noteCaption ?? .note, literal: line.notes, fullText: fullText)
        }
        originalSources(hit, fullText: fullText)
        if let photo = currentPhoto(for: line.id) {
            CurrentStopSourceText(caption: .photoCue(for: photo, matched: hit?.photoCue == true), literal: photo.cue, fullText: fullText)
        }
    }

    private func pickedRow(_ line: ShoppingLine, in shop: ShoppingLedger, filtering: Bool, packages: [BasketPackage], hit: CurrentStopSearchHit?) -> some View {
        let amount = line.packagePick?.packages.shoppingLabel ?? (try? shop.pickedQuantity(forLineID: line.id)).map { picked in
            let measure = TripMeasure(shop, line: line, packages: packages)
            return measure.flatMap { measure in
                (try? picked.converted(to: measure.need.unit)).map { measure.display($0) }
            } ?? ledgerQuantity(picked)
        }
        let saved = shop.priceForCurrentPick(lineID: line.id)
        let price = saved.map { pickedPriceLabels($0).joined(separator: " · ") }
            ?? shoppingText("Price unknown · enter total")
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top, spacing: 6) {
                Button {
                    if line.tripUndo?.action == .pick { undo(line, in: shop) }
                    else { changePick(line, in: shop, checked: false, next: line.id) }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: line.hasPartialTripPick ? "circle.lefthalf.filled" : "checkmark.circle.fill")
                            .font(.title3).foregroundStyle(Theme.action).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            nameSource(hit)
                            Text(verbatim: line.name).font(.headline).foregroundStyle(Theme.ink)
                            if let amount {
                                Text(shelfFormat("Picked · %@", amount))
                                    .font(.subheadline.weight(.medium)).monospacedDigit().foregroundStyle(Theme.secondary)
                            }
                            if filtering {
                                searchDetails(line, in: shop, hit: hit)
                            } else if !line.notes.isEmpty {
                                Text(verbatim: CurrentStopSourceCaption.note.rowLiteral(line.notes))
                                    .font(.subheadline).foregroundStyle(Theme.secondary)
                            }
                            TripRequestSummary(shop: shop, line: line)
                            receiptRequestLabel(line)
                            if let coupon = line.pinnedCoupon { InStoreCouponPickLabel(coupon: coupon, line: line) }
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(shoppingFormat("Uncheck %@", line.name))
                .accessibilityValue(rowSourceValue(line, department: "", amount: amount, photo: currentPhoto(for: line.id), hit: hit))
                .accessibilityIdentifier("inStoreUncheck-\(line.id)")
                .accessibilityFocused($focus, equals: .picked(line.id))
                .accessibilityAddTraits(.isSelected)
                .disabled(model.saving || model.hasPendingSave)

                Button { destination = .details(line.id) } label: {
                    Image(systemName: "info.circle").font(.title3)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(ledgerFormat("Details for %@", line.name))
                .accessibilityValue(pickedValue(line, amount: amount, price: price))
                .accessibilityIdentifier("tripDetails-\(line.id)")
            }
            Button { editingPrice = line } label: {
                Label(price, systemImage: "tag").font(.subheadline.weight(.medium)).monospacedDigit()
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .accessibilityLabel(saved?.total == nil ? shoppingFormat("Enter price for %@", line.name) : shopFormat("Edit price for %@", line.name))
            .accessibilityValue(pickedValue(line, amount: amount, price: price))
            .accessibilityHint(shoppingText("Edit the price for the entire picked amount."))
            .accessibilityIdentifier("inStorePrice-\(line.id)")
            .accessibilityActions {
                if line.canUndoInStore { Button(undoActionTitle(for: line)) { undo(line, in: shop) } }
            }
        }
        .background(TripRowPosition(row: .picked(line.id)))
        .id(Focus.picked(line.id))
        .buttonStyle(.borderless)
    }

    /// List rows and safe-area insets can live in separate hosting views.
    /// Watch only the jump target and publish changes when it crosses an edge.
    private func pickedVisibility(for id: UUID) -> some View {
        let top = aisleTop + 44
        let bottom = subtotalTop
        return Color.clear
            .allowsHitTesting(false)
            .accessibilityRepresentation { EmptyView() }
            .onGeometryChange(for: Bool.self) { geometry in
                let bounds = geometry.frame(in: .global)
                return !bounds.isEmpty && bounds.minY >= top && bounds.maxY <= bottom
            } action: { visible in
                if visible {
                    pickedRowInView = id
                } else if pickedRowInView == id {
                    pickedRowInView = nil
                }
            }
            .onDisappear { if pickedRowInView == id { pickedRowInView = nil } }
    }

    private func pickedValue(_ line: ShoppingLine, amount: String? = nil, price: String) -> String {
        let note = line.notes.isEmpty ? nil : CurrentStopSourceCaption.note.spoken(line.notes)
        return [note, amount, price].compactMap { $0 }.joined(separator: ", ")
    }

    private func subtotalSummary(_ shop: ShoppingLedger, picks: [ShoppingLine], reader: ScrollViewProxy) -> some View {
        let subtotal = shop.pickedCartSubtotal
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    if subtotal.picked > 0 {
                        Text(shopText("Estimated subtotal · All stops"))
                            .font(.caption.weight(.semibold)).foregroundStyle(Theme.secondary)
                    }
                    Text(pickedSubtotalText(subtotal))
                        .font(.headline).monospacedDigit().foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityFocused($focus, equals: .subtotal)
                        .accessibilityIdentifier("inStoreSubtotal")
                }
                if let last = picks.first, !inlineSubtotal, pickedRowInView != last.id {
                    Spacer(minLength: 0)
                    Button {
                        let target = Focus.picked(last.id)
                        reader.scrollTo(target, anchor: .center)
                        if UIAccessibility.isVoiceOverRunning { focus = target }
                    } label: {
                        HStack(spacing: 3) {
                            Text(shopText("Jump to picked"))
                                .font(.caption.weight(.semibold)).multilineTextAlignment(.trailing)
                                .fixedSize(horizontal: false, vertical: true)
                            Image(systemName: "arrow.down.to.line").font(.footnote.weight(.semibold))
                        }
                        .foregroundStyle(Theme.action)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(shopText("Jump to picked items"))
                    .accessibilityIdentifier("inStore.jumpToBasket")
                }
            }
            InStoreBudgetSummary(shop: shop, subtotal: subtotal)
            if !model.isRecoveredCopy, let gap = CartBudget.savedOverage(in: shop, subtotal: subtotal) {
                Button { destination = .cartBudget } label: {
                    Label(shelfFormat("%@ over · Trim the cart", moneyText(gap)), systemImage: "cart.badge.minus")
                        .font(.subheadline.weight(.semibold)).monospacedDigit()
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44, alignment: .leading)
                }
                .accessibilityIdentifier("cartBudget.overage")
            }
            if let last = picks.first {
                HStack(spacing: 10) {
                    priceShortcut(last, shop: shop)
                    if last.canUndoInStore && !inlineSubtotal {
                        lastPickUndo(last, shop: shop)
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .buttonStyle(.borderless)
            .disabled(model.saving || model.hasPendingSave)
    }

    private func priceShortcut(_ line: ShoppingLine, shop: ShoppingLedger) -> some View {
        let saved = shop.priceForCurrentPick(lineID: line.id)
        let action = saved?.total == nil ? shoppingText("Enter price") : shopText("Edit price")
        let price = saved.map { pickedPriceLabels($0).joined(separator: ", ") } ?? shoppingText("Price unknown")
        return Button { editingPrice = line } label: {
            HStack(spacing: 10) {
                if !typeSize.isAccessibilitySize {
                    Image(systemName: "tag").font(.body.weight(.medium)).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 1) {
                    shortcutTitle(line).font(.subheadline.weight(.semibold))
                    Text(action).font(.footnote.weight(.medium))
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .foregroundStyle(Theme.onSelection)
            .background(Theme.selection, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .accessibilityLabel(saved?.total == nil ? shoppingFormat("Enter price for %@", line.name) : shopFormat("Edit price for %@", line.name))
        .accessibilityValue(pickedValue(line, price: price))
        .accessibilityHint(shoppingText("Edit the price for the entire picked amount."))
        .accessibilityIdentifier("inStoreLastPrice")
        .overlay { GroceryCheckInset(cue: cue, lineID: line.id) }
    }

    @ViewBuilder private func shortcutTitle(_ line: ShoppingLine) -> some View {
        let title = Text(verbatim: line.name).lineLimit(inlineSubtotal ? nil : 2).truncationMode(.middle)
        // Short notes can distinguish two rows with the same name. Never cut
        // a qualifying note in half to fit the pinned action.
        if !line.notes.isEmpty, line.notes.count <= 195, !line.notes.contains(where: \.isNewline),
           !line.name.contains(where: \.isNewline) {
            ViewThatFits(in: .horizontal) {
                Text(verbatim: line.name + " · " + line.notes).fixedSize()
                title
            }
        } else {
            title
        }
    }

    private func reachableUndo(_ last: ShoppingLine, in shop: ShoppingLedger) -> some View {
        Button { undo(last, in: shop) } label: {
            HStack(spacing: 10) {
                Image(systemName: "arrow.uturn.backward").accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    Text(undoActionTitle(for: last)).fixedSize()
                    // Keep the grocery and its distinguishing suffix together
                    // when a translated sentence would truncate the name.
                    VStack(alignment: .leading, spacing: 0) {
                        Text(last.tripUndo?.action == .addFind ? shopText("Undo add") : quickGroceryText("Undo"))
                            .font(.footnote.weight(.semibold))
                        Text(verbatim: last.name).lineLimit(2).truncationMode(.middle)
                    }
                }
            }
            .foregroundStyle(Theme.action)
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.leading)
            .padding(.horizontal)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(undoActionTitle(for: last))
        .accessibilityValue(undoConsequence(for: last))
        .accessibilityIdentifier("inStoreReachableUndo")
        .disabled(model.saving || model.hasPendingSave)
        .background(.bar)
        .overlay { GroceryCheckInset(cue: cue, lineID: last.id) }
    }

    private func undoLabel(for line: ShoppingLine) -> String {
        line.tripUndo?.action == .pick || line.tripUndo == nil
            ? shoppingFormat("Undo pick of %@", line.name) : tripFormat("Undo for %@", line.name)
    }

    private func lastPickUndo(_ line: ShoppingLine, shop: ShoppingLedger) -> some View {
        Button { undo(line, in: shop) } label: {
            Label(line.tripUndo?.action == .addFind ? shopText("Undo add") : quickGroceryText("Undo"),
                  systemImage: "arrow.uturn.backward")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.action)
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(undoLabel(for: line))
        .accessibilityValue(undoConsequence(for: line))
        .accessibilityIdentifier("inStoreUndo")
    }

    private func undoActionTitle(for line: ShoppingLine) -> String {
        line.tripUndo?.action == .addFind ? quickGroceryFormat("Undo adding %@", line.name) : undoLabel(for: line)
    }

    private func undoConsequence(for line: ShoppingLine) -> String {
        line.tripUndo?.action == .addFind ? shopText("Moves this added grocery to Trash.") : ""
    }

    private func retirePickFeedback() {
        feedbackVisit = UUID()
        cue = nil
        pendingFocus = nil
        scrollToReturn = false
    }

    private func undo(_ line: ShoppingLine, in shop: ShoppingLedger, updateAisleFocus: Bool = true) {
        Task {
            guard !model.hasPendingSave,
                  await model.editShop(key: "undo-trip-\(line.id)", shopID: shop.id, authorize: authorize, { current in
                    guard model.workspace.selectedShopID == shopID, current.revisionID == shop.revisionID else { throw LedgerError.stalePreview }
                    try current.undoInStore(lineID: line.id, expectedRevision: shop.revisionID)
                  }) else { return }
            cue = nil
            if updateAisleFocus { returnToRow(line.id) }
        }
    }

    private func changePick(_ line: ShoppingLine, in shop: ShoppingLedger, checked: Bool, next: UUID?, updateAisleFocus: Bool = true) {
        if checked, shop.pickReviewLabel(for: line) != nil {
            destination = .details(line.id)
            return
        }
        let originQuery = searching ? query : nil
        let visit = feedbackVisit
        Task {
            guard !checked || !dinnerPantry.status(in: shop, ledger: model).excludedFromBuying.contains(line.id) else { return }
            guard shop.id == shopID, !model.hasPendingSave,
                  await model.changeGroceryCheck(line, in: shop, checked: checked, origin: .inStore, authorize: authorize)
            else { return }
            guard visit == feedbackVisit, scene == .active, authorize(), model.shop?.id == shopID else { return }
            cue = checked && !reduceMotion ? GroceryCheckCue(lineID: line.id) : nil
            if cue != nil { pickCount += 1 }
            guard updateAisleFocus, originQuery == (searching ? query : nil) else { return }
            pendingFocus = next.map(Focus.line) ?? (searching && checked ? .picked(line.id) : .subtotal)
        }
    }
}


private struct StoreOrderChecklist: View {
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    let toggle: (ShoppingLine, ShoppingLedger) -> Void
    private var dinnerPantry = ShoppingDinnerPantry()

    init(model: LedgerModel, shopID: UUID, toggle: @escaping (ShoppingLine, ShoppingLedger) -> Void) {
        self.model = model
        self.shopID = shopID
        self.toggle = toggle
    }

    var body: some View {
        JournalList {
            if let shop = model.shop, shop.id == shopID {
                let covered = dinnerPantry.status(in: shop, ledger: model).excludedFromBuying
                let lines = shop.lines.filter {
                    !$0.isTrashed && !$0.isHandled && !covered.contains($0.id) &&
                        ($0.isChecked || (shop.outcomeAtCurrentStop($0) == nil && $0.eligibleForStop(named: shop.currentStop.name)))
                }.sorted { $0.originalOrder < $1.originalOrder }
                if model.needsListSaveRecovery { LedgerSaveStatus(model: model) }
                if lines.isEmpty {
                    Text(shoppingText("No items left to pick."))
                } else {
                    let packages = shop.itemPackages
                    ForEach(lines) { line in
                        let measure = TripMeasure(shop, line: line, packages: packages[line.id] ?? [])
                        Button { toggle(line, shop) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Image(systemName: line.hasPartialTripPick ? "pencil.circle" : (line.isChecked ? "checkmark.circle.fill" : "circle"))
                                    .font(.title3).foregroundStyle(line.isChecked ? Theme.action : Theme.controlEdge)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    GroceryNameAndAmount(name: line.name, amount: shop.groceryRowAmount(line, measure: measure))
                                    if !line.notes.isEmpty {
                                        Text(verbatim: line.notes).font(.subheadline).foregroundStyle(Theme.secondary)
                                    }
                                }
                            }
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(shop.pickReviewLabel(for: line) ?? (line.isChecked ? shoppingFormat("Uncheck %@", line.name) : ledgerFormat("Check %@", line.name)))
                        .accessibilityValue([shop.tripAmountLabel(line, measure: measure), line.notes.isEmpty ? nil : line.notes]
                            .compactMap { $0 }.joined(separator: ", "))
                        .accessibilityAddTraits(line.isChecked ? .isSelected : [])
                        .accessibilityIdentifier("inStoreChecklist-" + line.id.uuidString)
                        .disabled(model.saving || model.hasPendingSave)
                    }
                }
            }
        }
        .listStyle(.plain)
        .shoppingSaveProgress(model.saving && model.error == nil)
        .navigationTitle(shoppingText("Checklist in list order"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct TripVisibleRows: PreferenceKey {
    static let defaultValue: [InStoreFocus: CGRect] = [:]
    static func reduce(value: inout [InStoreFocus: CGRect], nextValue: () -> [InStoreFocus: CGRect]) {
        value.merge(nextValue()) { _, next in next }
    }
}

private struct TripRowPosition: View {
    let row: InStoreFocus
    var body: some View {
        GeometryReader { geometry in
            Color.clear.preference(key: TripVisibleRows.self, value: [row: geometry.frame(in: .named("shoppingAisles"))])
        }.accessibilityHidden(true).allowsHitTesting(false)
    }
}
