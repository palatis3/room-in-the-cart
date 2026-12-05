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
                WorkingRouteLabel(householdTripText("Live shared list"),
                                  detail: ht("Pick selected groceries together. The assigned shopper checks out."),
                                  systemImage: "person.2")
            }.accessibilityIdentifier("household.sharedPicking")
        }
    }
}

private struct SharedPickingView: View {
    @ObservedObject var household: HouseholdModel
    @StateObject private var model: SharedPickingModel
    @State private var editing = false
    @State private var recipient: UUID?
    @State private var selected = Set<UUID>()
    @State private var expiry = Date()
    @State private var confirmEnd = false
    @State private var department: SharedPickingDepartments.Selection?
    init(household: HouseholdModel, scope: AdultRequestViewScope) {
        self.household = household
        _model = StateObject(wrappedValue: SharedPickingModel(household: household, scope: scope))
    }
    var body: some View {
        WorkingForm {
            if let notice = model.notice { Text(notice).accessibilityIdentifier("household.picking.notice") }
            if let page = model.page, page.expiry.map({ $0 > Date() }) ?? true {
                if page.managed {
                    Section(householdTripText("Share household rows")) {
                        if editing { editor(page) }
                        else {
                            if page.permissionId == nil {
                                Text(ht("Choose groceries from this household shop and an adult to pick them with you. Your private list stays on this iPhone."))
                                    .font(.subheadline)
                            }
                            if let id = page.recipientId, let person = page.members.first(where: { $0.id == id }) {
                                LabeledContent(householdTripText("Picking with"), value: person.label)
                            }
                            Button(householdTripText("Choose adult and rows")) {
                                recipient = page.recipientId
                                selected = Set(page.rows.map(\.id))
                                expiry = page.expiry ?? Date().addingTimeInterval(4 * 3600)
                                editing = true
                            }
                            if page.permissionId != nil { Button(householdTripText("End sharing"), role: .destructive) { confirmEnd = true } }
                        }
                    }
                }
                if let until = page.expiry {
                    Section {
                        LabeledContent(householdTripText("Shared until"), value: until.formatted(date: .abbreviated, time: .shortened))
                    } footer: {
                        Text(householdTripText("Both adults can mark the shared items as picked. The assigned shopper handles checkout."))
                    }
                    let pendingIDs = Set(model.pending.filter { $0.intent.operation.permissionId == page.permissionId }.map { $0.intent.operation.rowId })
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
            Button(householdTripText("Refresh shared rows")) { Task { await model.refresh() } }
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
        .onChange(of: model.page?.permissionId) { _, _ in editing = false; selected = []; recipient = nil; department = nil }
        .onDisappear { model.close() }
    }
    @ViewBuilder private func editor(_ page: SharedPickingPage) -> some View {
        Picker(householdTripText("Adult picking with me"), selection: $recipient) {
            Text(householdTripText("Choose an adult")).tag(UUID?.none)
            ForEach(page.members) { Text(verbatim: $0.label).tag(Optional($0.id)) }
        }
        ForEach(page.availableRows) { row in
            Toggle(isOn: Binding(get: { selected.contains(row.id) }, set: { on in
                if on { selected.insert(row.id) } else { selected.remove(row.id) }
            })) {
                VStack(alignment: .leading) {
                    Text(verbatim: row.label)
                    LabeledContent(ht("Whole packs"), value: row.packs.formatted())
                }
            }
        }
        DatePicker(householdTripText("Shared until"), selection: $expiry, in: Date()...Date().addingTimeInterval(86_400))
        Button(householdTripText("Share selected rows")) {
            Task { await model.setPermission(recipient: recipient, rowIDs: selected, until: expiry) }
        }
        .buttonStyle(PrimaryAction()).disabled(recipient == nil || selected.isEmpty || expiry <= Date())
        .accessibilityIdentifier("household.picking.share")
        Button(ht("Cancel")) { editing = false }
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
                Text(verbatim: row.label).font(.headline)
                    .accessibilityIdentifier("household.picking.row." + row.id.uuidString.lowercased())
                Text(SharedPickingDepartments.Choice(label: row.label).title)
                    .font(.subheadline).foregroundStyle(.secondary)
                LabeledContent(householdTripText("Packs picked"), value: String(format: householdTripText("%lld of %lld"),
                    locale: .current, Int64(row.picked), Int64(row.packs))).monospacedDigit()
                if let actor = row.claimedByLabel { LabeledContent(householdTripText("Claimed by"), value: actor) }
                else if row.remaining > 0 { Text(householdTripText("Unclaimed")) }
                if let actor = row.lastActorLabel { LabeledContent(householdTripText("Last changed by"), value: actor) }
            }
            if let change = model.pending.first(where: { $0.intent.operation.rowId == row.id }) {
                Label(householdTripText(change.intent.operation.action == .release ? "Release awaiting confirmation" : "Pending"), systemImage: "clock")
                if let count = change.intent.operation.packs { LabeledContent(householdTripText("Packs awaiting confirmation"), value: count.formatted()) }
                Button(householdTripText("Retry pending change")) { Task { await model.refresh() } }
            } else {
                if row.remaining > 0, row.claimedBy == nil {
                    Button(householdTripText("Claim this row")) { Task { await model.pick(.claim, row: row) } }
                        .accessibilityIdentifier("household.picking.claim." + row.id.uuidString.lowercased())
                }
                if row.remaining > 0, row.claimedBy == nil || row.claimedBy == model.member {
                    if row.remaining > 1 {
                        Stepper(value: $packs, in: 1...row.remaining) { LabeledContent(householdTripText("Packs to pick"), value: packs.formatted()) }
                    }
                    Button(householdTripText("Mark picked")) { Task { await model.pick(.pick, row: row, packs: min(packs, row.remaining)) } }
                        .buttonStyle(PrimaryAction()).accessibilityIdentifier("household.picking.pick." + row.id.uuidString.lowercased())
                }
                if model.page?.supportsClaimRelease == true, row.remaining > 0, row.claimedBy == model.member, model.member != nil {
                    let format = row.remaining == 1 ? "Release the remaining pack" : "Release remaining %lld packs"
                    Button(String(format: householdTripText(format), locale: .current, Int64(row.remaining))) {
                        Task { await model.pick(.release, row: row) }
                    }
                    .accessibilityIdentifier("household.picking.release." + row.id.uuidString.lowercased())
                }
                if row.undoOperationId != nil {
                    Button(householdTripText("Undo my last change")) { Task { await model.pick(.undo, row: row) } }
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
}
