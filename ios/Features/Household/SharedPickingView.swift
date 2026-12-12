import SwiftUI
import HouseholdClient
import CoreDomain

struct SharedPickingLink: View {
    @ObservedObject var household: HouseholdModel
    var body: some View {
        if let shop = household.projection?.shopId.flatMap(UUID.init(uuidString:)),
           household.adultRequestScope(shop: shop, capability: "shared_picking") != nil {
            NavigationLink {
                PrivateAdultRequestSurface(household: household, shopID: shop, capability: "shared_picking") { scope in
                    SharedPickingView(household: household, scope: scope)
                }
            } label: {
                ShopActionLabel(householdTripText("Live shared list"),
                                detail: ht("Pick selected groceries together. The assigned shopper checks out."),
                                systemImage: "person.2")
            }.accessibilityIdentifier("household.sharedPicking")
        }
    }
}

/// A draft only includes an adult and groceries the shopper actually selected.
/// A refresh can remove choices, but must never add them back on its own.
struct SharedPickingSelection: Equatable {
    var recipient: UUID?
    var rowIDs = Set<UUID>()

    func available(on page: SharedPickingPage) -> Self {
        guard page.managed else { return Self() }
        return Self(recipient: page.members.contains(where: { $0.id == recipient }) ? recipient : nil,
                    rowIDs: rowIDs.intersection(page.availableRows.map(\.id)))
    }

    func canShare(on page: SharedPickingPage, until expiry: Date, now: Date = Date()) -> Bool {
        guard recipient != nil, !rowIDs.isEmpty, self == available(on: page),
              page.expiry.map({ $0 > now }) ?? true else { return false }
        return expiry > now && expiry.timeIntervalSince(now) <= 86_400
    }
}

private struct SharedPickingView: View {
    @ObservedObject var household: HouseholdModel
    let shopID: UUID
    @StateObject private var model: SharedPickingModel
    @State private var editing = false
    @State private var choice = SharedPickingSelection()
    @State private var expiry = Date()
    @State private var confirmEnd = false
    @State private var selectionChanged = false
    @State private var department: SharedPickingDepartments.Selection?
    init(household: HouseholdModel, scope: AdultRequestViewScope) {
        self.household = household
        self.shopID = scope.shop
        _model = StateObject(wrappedValue: SharedPickingModel(household: household, scope: scope))
    }
    var body: some View {
        WorkingForm {
            if let notice = model.notice {
                Text(notice).font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("household.picking.notice")
            }
            if let page = model.page, page.expiry.map({ $0 > Date() }) ?? true {
                if page.managed {
                    Section {
                        if editing { editor(page) }
                        else {
                            if page.permissionId == nil {
                                ShopHeading(householdTripText("Share household rows"),
                                    detail: ht("Choose groceries from this household shop and an adult to pick them with you. Your private list stays on this iPhone."),
                                    pose: .share)
                            }
                            if let id = page.recipientId, let person = page.members.first(where: { $0.id == id }) {
                                LabeledContent(householdTripText("Picking with"), value: person.label)
                                    .font(.headline)
                            }
                            Button {
                                selectionChanged = false
                                choice = SharedPickingSelection(recipient: page.recipientId, rowIDs: Set(page.rows.map(\.id)))
                                    .available(on: page)
                                expiry = page.expiry ?? Date().addingTimeInterval(4 * 3600)
                                editing = true
                            } label: {
                                ShopActionLabel(householdTripText("Choose adult and rows"), systemImage: "person.2")
                            }
                            if page.permissionId != nil { Button(householdTripText("End sharing"), role: .destructive) { confirmEnd = true } }
                        }
                    } header: {
                        pickupName
                    }
                }
                if let until = page.expiry {
                    let pendingIDs = Set(model.pending.filter { $0.intent.operation.permissionId == page.permissionId }.map { $0.intent.operation.rowId })
                    Section {
                        SharedPickingProgress(rows: page.rows, pendingCount: pendingIDs.count)
                        LabeledContent(householdTripText("Shared until"), value: until.formatted(date: .abbreviated, time: .shortened))
                            .font(.subheadline).monospacedDigit()
                    } header: {
                        if !page.managed { pickupName }
                        else if editing { Text(householdTripText("Live shared list")) }
                    } footer: {
                        Text(householdTripText("Both adults can mark the shared items as picked. The assigned shopper handles checkout."))
                    }
                    let projection = SharedPickingDepartments(page: page, selection: department, pending: pendingIDs)
                    if projection.options.count > 1, let permissionID = page.permissionId {
                        Section {
                            Picker(householdTripText("Show department"), selection: Binding(get: { projection.selected }, set: { choice in
                                department = .init(permissionID: permissionID, choice: choice)
                            })) {
                                ForEach(projection.options, id: \.self) { choice in Text(choice.title).tag(choice) }
                            }.accessibilityIdentifier("household.picking.department")
                        }
                    }
                    ForEach(projection.rows) { row in
                        SharedPickingRowView(row: row, permissionID: page.permissionId, model: model, household: household, managed: page.managed)
                    }
                    if !projection.otherChanges.isEmpty {
                        Section { Text(householdTripText("Changes in other departments")).font(.headline) }
                        ForEach(projection.otherChanges) { row in
                            SharedPickingRowView(row: row, permissionID: page.permissionId, model: model, household: household, managed: page.managed)
                        }
                    }
                }
            }
            Button { Task { await model.refresh() } } label: {
                ShopActionLabel(householdTripText("Refresh shared rows"), systemImage: "arrow.clockwise")
            }
            if model.busy { ProgressView(ht("Checking service…")) }
            #if DEBUG && targetEnvironment(simulator)
            HouseholdTripOfflineControl()
            #endif
        }
        .disabled(model.busy)
        .navigationTitle(householdTripText("Live shared list"))
        .confirmationDialog(householdTripText("End sharing for this trip?"), isPresented: $confirmEnd, titleVisibility: .visible) {
            Button(householdTripText("End sharing"), role: .destructive) {
                Task { await model.setPermission(recipient: nil, rowIDs: [], until: nil) }
            }
            Button(ht("Cancel"), role: .cancel) { }
        }
        .task {
            await model.refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                await model.refresh()
            }
        }
        .task(id: model.page?.expiresAt) {
            guard let expiry = model.page?.expiry else { return }
            do { try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow))) } catch { return }
            await model.expire()
        }
        .onChange(of: model.page) { previous, current in
            guard let current, current.permissionId == previous?.permissionId,
                  current.authorityEpoch == previous?.authorityEpoch else {
                editing = false
                choice = SharedPickingSelection()
                department = nil
                return
            }
            // The roster and groceries can change before a permission exists.
            if editing {
                let available = choice.available(on: current)
                if available != choice {
                    choice = available
                    selectionChanged = true
                }
            }
        }
        .onDisappear { model.close() }
    }

    @ViewBuilder private var pickupName: some View {
        if let scope = household.projection {
            let reference = String(shopID.uuidString.lowercased().prefix(8))
            Text(verbatim: scope.household.label + " · " + ht("Pickup") + " " + reference)
                .textCase(nil).font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true).privacySensitive()
        }
    }

    @ViewBuilder private func editor(_ page: SharedPickingPage) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(householdTripText("Share household rows")).marketJournalTitle(.title2)
            Text(shopText("You can both mark selected groceries as picked. You handle checkout."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        let person = page.members.first(where: { $0.id == choice.recipient })
        Picker(householdTripText("Adult picking with me"), selection: Binding(get: { person?.id }, set: { choice.recipient = $0 })) {
            Text(householdTripText("Choose an adult")).tag(UUID?.none)
            ForEach(page.members) { Text(verbatim: $0.label).tag(Optional($0.id)) }
        }
        if page.members.isEmpty {
            Text(shopText("There’s no other adult available for this shop.")).foregroundStyle(Theme.secondary)
        }
        if page.availableRows.isEmpty {
            Text(shopText("There are no groceries to share in this shop.")).foregroundStyle(Theme.secondary)
        }
        ForEach(page.availableRows) { row in
            Toggle(isOn: Binding(get: { choice.rowIDs.contains(row.id) }, set: { on in
                if on { choice.rowIDs.insert(row.id) } else { choice.rowIDs.remove(row.id) }
            })) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: row.label).font(.headline)
                    LabeledContent(ht("Whole packs"), value: row.packs.formatted())
                        .font(.subheadline).foregroundStyle(Theme.secondary).monospacedDigit()
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        DatePicker(householdTripText("Shared until"), selection: $expiry, in: Date()...Date().addingTimeInterval(86_400))
        VStack(alignment: .leading, spacing: 6) {
            if let person {
                LabeledContent(householdTripText("Picking with"), value: person.label)
            }
            let count = page.availableRows.filter { choice.rowIDs.contains($0.id) }.count
            LabeledContent(shopText("Selected groceries"), value: String(format: householdTripText("%lld of %lld"),
                locale: .current, Int64(count), Int64(page.availableRows.count)))
                .font(.headline).monospacedDigit()
        }
        .fixedSize(horizontal: false, vertical: true)
        if selectionChanged {
            Label(shopText("Some choices are no longer available. Check the adult and groceries before sharing."),
                  systemImage: "exclamationmark.triangle")
                .font(.subheadline).foregroundStyle(Theme.warning)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("household.picking.selectionChanged")
        }
        Button(householdTripText("Share selected rows")) {
            Task { @MainActor in
                guard editing, let current = model.page, current == page,
                      choice.canShare(on: current, until: expiry), let recipient = choice.recipient else { return }
                await model.setPermission(recipient: recipient, rowIDs: choice.rowIDs, until: expiry)
            }
        }
        .buttonStyle(PrimaryAction()).disabled(!choice.canShare(on: page, until: expiry))
        .accessibilityIdentifier("household.picking.share")
        Button(ht("Cancel")) { editing = false }
    }
}

/// Count only published rows. A retry can already be reflected in the server's count.
private struct SharedPickingProgress: View {
    let rows: [SharedPickingPage.Row]
    let pendingCount: Int

    var body: some View {
        let picked = rows.reduce(0) { $0 + $1.picked }
        let total = rows.reduce(0) { $0 + $1.packs }
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(shopText("Shared packs picked"), value: String(format: householdTripText("%lld of %lld"),
                locale: .current, Int64(picked), Int64(total)))
                .font(.headline).monospacedDigit()
            if total > 0 {
                ProgressView(value: Double(picked), total: Double(total))
                    .tint(Theme.action).accessibilityHidden(true)
            }
            if pendingCount > 0 {
                LabeledContent(shopText("Changes awaiting confirmation"), value: pendingCount.formatted())
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.warning)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
    }
}

/// A display-only projection of the current grant's published rows. Candidate rows in the
/// management editor and private store layouts are outside this projection.
struct SharedPickingDepartments {
    enum Choice: Hashable {
        case all, department(GroceryDepartment), unclassified

        init(label: String) {
            self = GroceryDepartment.suggested(for: label).map(Self.department) ?? .unclassified
        }

        var title: String {
            switch self {
            case .all: householdTripText("All shared rows")
            case .department(let department): department.label(spanish: GroceryDepartment.usesSpanish)
            case .unclassified: householdTripText("Unclassified department")
            }
        }
    }

    struct Selection {
        let permissionID: UUID
        let choice: Choice
    }

    let options: [Choice]
    let selected: Choice
    let rows, otherChanges: [SharedPickingPage.Row]

    init(page: SharedPickingPage, selection: Selection?, pending: Set<UUID>, now: Date = Date()) {
        guard let permissionID = page.permissionId, let expiry = page.expiry, expiry > now else {
            options = []; selected = .all; rows = []; otherChanges = []
            return
        }
        let classified = page.rows.map { (row: $0, choice: Choice(label: $0.label)) }
        let present = Set(classified.map { $0.choice })
        let known = GroceryDepartment.allCases.map(Choice.department).filter(present.contains)
        let choices: [Choice] = known.count >= 2 ? [.all] + known + (present.contains(.unclassified) ? [.unclassified] : []) : [.all]
        options = choices
        let active = selection.flatMap { $0.permissionID == permissionID && choices.contains($0.choice) ? $0.choice : nil } ?? .all
        selected = active
        rows = classified.filter { active == .all || $0.choice == active }.map { $0.row }
        otherChanges = classified.filter {
            active != .all && $0.choice != active && (pending.contains($0.row.id) || $0.row.undoOperationId != nil)
        }.map { $0.row }
    }
}

private struct SharedPickingRowView: View {
    let row: SharedPickingPage.Row
    let permissionID: UUID?
    @ObservedObject var model: SharedPickingModel
    @ObservedObject var household: HouseholdModel
    let managed: Bool
    @State private var packs = 1
    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: row.label).marketJournalTitle(.title3)
                        .accessibilityIdentifier("household.picking.row." + row.id.uuidString.lowercased())
                    Spacer(minLength: 0)
                    if row.remaining == 0 {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.action)
                            .accessibilityHidden(true)
                    }
                }
                Text(SharedPickingDepartments.Choice(label: row.label).title)
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                LabeledContent(householdTripText("Packs picked"), value: String(format: householdTripText("%lld of %lld"),
                    locale: .current, Int64(row.picked), Int64(row.packs)))
                    .font(.headline).monospacedDigit()
                if let actor = row.claimedByLabel {
                    LabeledContent(householdTripText("Claimed by"), value: actor)
                        .font(.body.weight(.medium))
                } else if row.remaining > 0 { Text(householdTripText("Unclaimed")).foregroundStyle(Theme.secondary) }
                if let actor = row.lastActorLabel {
                    LabeledContent(householdTripText("Last changed by"), value: actor)
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 4)
            if let change = model.pending.first(where: { $0.intent.operation.rowId == row.id }) {
                Label(pendingTitle(change.intent.operation.action), systemImage: "clock")
                    .font(.headline).foregroundStyle(Theme.warning)
                if let count = change.intent.operation.packs { LabeledContent(householdTripText("Packs awaiting confirmation"), value: count.formatted()) }
                Button(householdTripText("Retry pending change")) { Task { await model.refresh() } }
            } else {
                if row.remaining > 0, row.claimedBy == nil {
                    Button { Task { await model.pick(.claim, row: row) } } label: {
                        ShopActionLabel(householdTripText("Claim this row"), systemImage: "person.crop.circle.badge.checkmark")
                    }
                    .accessibilityValue(Text(verbatim: row.label))
                    .accessibilityIdentifier("household.picking.claim." + row.id.uuidString.lowercased())
                }
                if row.remaining > 0, row.claimedBy == nil || row.claimedBy == model.member {
                    if row.remaining > 1 {
                        Stepper(value: $packs, in: 1...row.remaining) { LabeledContent(householdTripText("Packs to pick"), value: packs.formatted()) }
                    }
                    Button(householdTripText("Mark picked")) { Task { await model.pick(.pick, row: row, packs: min(packs, row.remaining)) } }
                        .buttonStyle(PrimaryAction()).accessibilityIdentifier("household.picking.pick." + row.id.uuidString.lowercased())
                        .accessibilityValue(Text(verbatim: row.label))
                }
                if model.page?.supportsClaimRelease == true, row.remaining > 0, row.claimedBy == model.member, model.member != nil {
                    let format = row.remaining == 1 ? "Release the remaining pack" : "Release remaining %lld packs"
                    Button(String(format: householdTripText(format), locale: .current, Int64(row.remaining))) {
                        Task { await model.pick(.release, row: row) }
                    }
                    .accessibilityValue(Text(verbatim: row.label))
                    .accessibilityIdentifier("household.picking.release." + row.id.uuidString.lowercased())
                }
                if row.undoOperationId != nil {
                    Button(householdTripText("Undo my last change")) { Task { await model.pick(.undo, row: row) } }
                        .accessibilityValue(Text(verbatim: row.label))
                }
            }
            if !managed, let field = SharedMessageField(.pickingRow, row.safetyId.uuidString, 1, .label, row.label) {
                SharedSafetyButton(channel: household.sharedSafetyChannel(afterBlock: {
                    model.close()
                    await model.refresh()
                    await household.refresh()
                }), fields: [field])
            }
        }
        .onChange(of: row.revision) { _, _ in packs = min(packs, max(1, row.remaining)) }
        .onChange(of: permissionID) { _, _ in packs = 1 }
    }

    private func pendingTitle(_ action: SharedPickAction) -> String {
        switch action {
        case .claim: shopText("Claim awaiting confirmation")
        case .release: householdTripText("Release awaiting confirmation")
        case .pick: shopText("Pick awaiting confirmation")
        case .undo: shopText("Undo awaiting confirmation")
        }
    }
}
