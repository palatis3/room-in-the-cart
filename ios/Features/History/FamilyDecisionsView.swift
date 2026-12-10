import SwiftUI
import HouseholdClient

private func fd(_ key: String) -> String { HistoryCopy.text(key) }
private func cleanDecisionField(_ text: String) -> String? {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty ? nil : value
}
private func decisionKind(_ kind: FamilyDecisionKind) -> String {
    switch kind {
    case .approval: fd("Approval")
    case .exclusion: fd("Exclusion")
    case .preference: fd("Preference")
    }
}

struct FamilyDecisionsEntry: View {
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var pickup: PickupModel
    var localShopID: UUID?
    var initialDish = ""
    var body: some View {
        Group {
            if let access = household.decisionAccess, let service = household.service {
                FamilyDecisionServiceView(access: access, service: service, household: household, initialDish: initialDish, localShopID: localShopID)
                    .id(access)
            } else {
                JournalList {
                    PickupDecisionsLink(shopID: localShopID, fromFamily: true)
                    Text(fd("Connect an adult household account to record a shared decision."))
                    NavigationLink(HistoryCopy.text("Open household")) { HouseholdSettingsView(model: household) }
                }
            }
        }.task { await pickup.load() }.navigationTitle(fd("Family decision history"))
    }
}

struct PickupDecisionsLink: View {
    @EnvironmentObject private var pickup: PickupModel
    let shopID: UUID?
    var fromFamily = false
    var reviewForHousehold: ((FamilyDecisionInput) -> Void)? = nil

    var body: some View {
        NavigationLink {
            LocalDecisionList(shopID: shopID, workspaceID: pickup.sourceWorkspaceID, reviewForHousehold: reviewForHousehold)
        } label: {
            WorkingRouteLabel(fd("Saved pickup decisions on this iPhone"),
                              detail: fd("Store preferences and meal repairs by pickup"),
                              systemImage: fromFamily ? "checklist" : nil)
        }
        .accessibilityLabel(fd("Saved pickup decisions on this iPhone"))
        .accessibilityValue(fd("Store preferences and meal repairs by pickup"))
    }
}

private struct LocalDecisionList: View {
    let shopID: UUID?
    @State private var workspaceID: UUID?
    let reviewForHousehold: ((FamilyDecisionInput) -> Void)?
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var access: WorkspaceAccess
    @Environment(\.dismiss) private var dismiss

    init(shopID: UUID?, workspaceID: UUID?, reviewForHousehold: ((FamilyDecisionInput) -> Void)?) {
        self.shopID = shopID
        _workspaceID = State(initialValue: workspaceID)
        self.reviewForHousehold = reviewForHousehold
    }

    var body: some View {
        JournalList {
            if access.unlocked, let workspaceID, pickup.sourceWorkspaceID == workspaceID, pickup.ready {
                let groups = PickupDecisionEvidence.groups(in: pickup.journeys, shopID: shopID)
                if groups.isEmpty { Text(fd("Saved store preferences and reviewed meal repairs will appear here.")) }
                ForEach(groups) { group in
                    Section {
                        ForEach(group.decisions) { item in
                            decision(item)
                        }
                    } header: {
                        WorkingRecordHeading(group.title, detail: group.saved, systemImage: "basket")
                            .textCase(nil).privacySensitive()
                            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("history.decisionPickup." + group.id.uuidString)
                    }
                }
            } else {
                Text(fd("Reopen this pickup to check your saved decisions."))
            }
        }
        .navigationTitle(fd("Pickup decisions"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func decision(_ item: PickupDecisionEvidence) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.draft.decision).font(.headline)
            if let dish = item.draft.dish { LabeledContent(fd("Dish"), value: dish) }
            if let product = item.draft.product { LabeledContent(fd("Product"), value: product) }
            if let occasion = item.draft.occasion { LabeledContent(fd("Occasion"), value: occasion) }
            ForEach(item.exclusions, id: \.self) { exclusion in LabeledContent(fd("Exclusion"), value: exclusion) }
            if let response = item.retailerResponse { LabeledContent(fd("Entered retailer response"), value: response) }
            ForEach(item.arrivals, id: \.key) { arrival in
                LabeledContent(fd("Recorded arrival"), value: "\(arrival.itemName) · \(pQuantity(arrival.received))")
            }
            Text(fd("Applies to this pickup")).font(.subheadline).foregroundStyle(Theme.secondary)
            Text(fd("Meal outcome unconfirmed")).font(.subheadline).foregroundStyle(Theme.secondary)
            if let reviewForHousehold {
                Button {
                    guard access.unlocked, pickup.sourceWorkspaceID == workspaceID, pickup.ready else { return }
                    reviewForHousehold(item.draft)
                    dismiss()
                } label: {
                    Text(fd("Prepare a shared copy for review"))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
        .privacySensitive()
    }
}

private struct FamilyDecisionServiceView: View {
    @EnvironmentObject private var membership: MembershipCoordinator
    @Environment(\.scenePhase) private var scene
    private var permitsResults: Bool {
        guard scene == .active, model.access == household.decisionAccess,
              let member = membership.model, let context = member.context,
              context.householdID == model.access.householdID, context.purchaserID == model.access.memberID,
              !member.verificationFailed else { return false }
        return member.hasPaidAccess
    }
    @ObservedObject var household: HouseholdModel
    let localShopID: UUID?
    @StateObject private var model: FamilyDecisionModel
    @State private var draft = FamilyDecisionInput(kind: .preference, dish: nil, product: nil, occasion: nil, decision: "", outcome: nil)
    @State private var chosenShop: UUID?
    @State private var recordID = ""
    @State private var dish: String
    @State private var product = ""
    @State private var occasion = ""
    @State private var observation = ""
    @State private var editing = false
    @State private var retryToRemove: FamilyDecisionIntent?
    @State private var confirming: ReviewedAction?
    private struct ReviewedAction: Identifiable {
        let id = UUID()
        let shopID: UUID
        let recordID: UUID?
        let action: FamilyDecisionAction
    }
    init(access: FamilyDecisionAccess, service: HouseholdService, household: HouseholdModel, initialDish: String, localShopID: UUID?) {
        self.localShopID = localShopID
        self.household = household
        _chosenShop = State(initialValue: access.shopID)
        _dish = State(initialValue: initialDish)
        _model = StateObject(wrappedValue: .init(access: access, service: service, store: household.decisionStore,
            currentAccess: { [weak household] in household?.decisionAccess }))
    }

    var body: some View {
        JournalList {
            PickupDecisionsLink(shopID: localShopID, fromFamily: true, reviewForHousehold: model.canWrite ? { input in
                draft = input; editing = true
            } : nil)
            Section {
                WorkingRecordHeading(fd("Decisions for your shops"),
                    detail: fd("Only the assigned shopper can open a decision, record one or update its outcome. Notes on this iPhone stay private unless you save a shared copy."),
                    systemImage: "checklist")
            }
            if editing && chosenShop == nil { Text(fd("Choose a shared shop, then review the copy before saving it.")) }
            if model.busy { ProgressView(fd("Checking decision records…")) }
            if let notice = model.notice { Text(notice) }
            if let pending = model.pending {
                Section(fd("Saved retry")) {
                    Text(fd("The service may already have this change. Retry the original to check it."))
                    Button(fd("Retry original change")) { Task { await model.retry() } }
                    Button(fd("Discard local retry"), role: .destructive) { retryToRemove = pending }
                        .accessibilityIdentifier("history.reviewDiscardDecisionRetry")
                }
            }
            Section(fd("Shared shop for this record")) {
                if model.hasAssignedShops {
                    Picker(fd("Shared shop"), selection: $chosenShop) {
                        Text(fd("Choose a shop")).tag(nil as UUID?)
                        ForEach(model.shops) { shop in
                            Text(verbatim: HistoryCopy.shop(shop)).tag(UUID(uuidString: shop.id))
                        }
                    }
                } else if !model.busy && model.notice == nil {
                    Text(fd("No assigned shops in this selection. Choose another shop or open your private pickup decisions above."))
                        .accessibilityIdentifier("history.noAssignedDecisions")
                }
                if model.shopCursor != nil { Button(fd("More shops")) { Task { await model.moreShops() } } }
                NavigationLink(HistoryCopy.text("Choose shared shop")) { HouseholdShopSelector(household: household) }
                Button(fd("Refresh decision access")) {
                    Task {
                        if !permitsResults { await membership.model(for: household.membershipSession)?.verifyMembership() }
                        await model.load()
                    }
                }
                .frame(minHeight: 44)
            }
            if let shopID = chosenShop, model.shops.contains(where: { UUID(uuidString:$0.id) == shopID }) {
                Section(fd("Free saved decisions")) {
                    ForEach(model.refs.filter { $0.shopID == shopID }) { ref in
                        Button { Task { await model.open(shopID: shopID, id: ref.id) } } label: {
                            Text(verbatim: "\(fd("Saved decision")) · \(ref.id.uuidString.suffix(8))")
                        }
                    }
                    TextField(fd("Decision ID from another device"), text: $recordID).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button(fd("Open saved decision")) {
                        if let id = UUID(uuidString: recordID) { Task { await model.open(shopID: shopID, id: id) } }
                    }.disabled(UUID(uuidString: recordID) == nil)
                }
                DisclosureGroup(fd("Record a decision"), isExpanded: $editing) {
                    Picker(fd("Decision type"), selection: $draft.kind) {
                        ForEach(FamilyDecisionKind.allCases, id: \.self) { Text(decisionKind($0)).tag($0) }
                    }
                    Group {
                        WorkingField(fd("Dish")) { TextField("", text: input(\.dish)) }
                        WorkingField(fd("Product")) { TextField("", text: input(\.product)) }
                        WorkingField(fd("Occasion")) { TextField("", text: input(\.occasion)) }
                        WorkingField(fd("What was decided?")) {
                            TextField("", text: $draft.decision, axis: .vertical)
                        }
                        WorkingField(fd("Observed outcome, if known")) {
                            TextField("", text: input(\.outcome), axis: .vertical)
                        }
                    }
                    .textFieldStyle(WorkingInputStyle())
                    Text(fd("Leave the outcome blank until someone observes what happened."))
                    Text(fd("Enter at least one dish, product or occasion. Each label allows 120 characters. Decision and outcome allow 500 each.")).font(.footnote)
                    Button(fd("Review shared decision")) {
                        confirming = .init(shopID: shopID, recordID: nil, action: .create(draft))
                    }.disabled(!model.canWrite || (try? draft.validate()) == nil)
                }
            }
            if model.hasAssignedShops, permitsResults {
                decisionSearch
            } else if model.hasAssignedShops {
                Section(fd("Search household decisions")) {
                    Text(fd("A planning seat lets you search your assigned shops and keep preferences for later. You can still open a saved decision by its ID."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
            if let record = model.record { detail(record) }
        }
        .disabled(model.busy)
        .onChange(of: permitsResults) { _, allowed in
            if !allowed {
                model.forgetSearch()
                if case .promote = confirming?.action { confirming = nil }
            }
        }
        .onChange(of: model.busy) { _, busy in
            if !busy, let chosenShop, !model.shops.contains(where: { UUID(uuidString: $0.id) == chosenShop }) {
                self.chosenShop = nil
            }
        }
        .onChange(of: [dish,product,occasion]) { _,_ in model.forgetSearch() }
        .onChange(of: chosenShop) { _,_ in
            retryToRemove = nil
            recordID = ""; observation = ""; model.closeRecord()
        }
        .onChange(of: model.pending) { _, pending in
            if retryToRemove != pending { retryToRemove = nil }
        }
        .onChange(of: scene) { _, phase in if phase != .active { retryToRemove = nil } }
        .alert(fd("Remove this retry from this iPhone?"), isPresented: Binding(
            get: { retryToRemove != nil }, set: { if !$0 { retryToRemove = nil } }), presenting: retryToRemove) { original in
            Button(tr("Cancel"), role: .cancel) {}
            Button(fd("Remove this retry"), role: .destructive) { Task { await model.discardRetry(original) } }
        } message: { _ in
            Text(fd("The household may already have this change. Removing the retry cannot undo a saved decision. To check the original result, cancel and retry the change."))
        }
        .onChange(of: model.record) { _,_ in observation = "" }
        .onChange(of: model.lastWrite) { _,_ in draft = .init(kind:.preference,dish:nil,product:nil,occasion:nil,decision:"",outcome:nil); observation = ""; editing = false }
        .task { await model.load() }
        .sheet(item: $confirming) { review in
            NavigationStack {
                JournalList {
                    if let shop = model.shops.first(where: { UUID(uuidString: $0.shopId) == review.shopID }) {
                        LabeledContent(fd("Shared shop"), value: HistoryCopy.shop(shop))
                    } else {
                        LabeledContent(fd("Shared shop"), value: review.shopID.uuidString)
                    }
                    switch review.action {
                    case .create(let input):
                        Text(decisionKind(input.kind))
                        if let dish = input.dish { LabeledContent(fd("Dish"), value: dish) }
                        if let product = input.product { LabeledContent(fd("Product"), value: product) }
                        if let occasion = input.occasion { LabeledContent(fd("Occasion"), value: occasion) }
                        Text(input.decision).font(.headline)
                        Text(input.outcome ?? fd("Outcome unconfirmed"))
                    case .observe(_,let text): Text(text)
                    case .promote:
                        Text(model.record?.decision ?? "")
                        Text(fd("Keep this preference for future review. Future baskets still require shopper approval."))
                    }
                    Button(fd("Confirm shared change")) {
                        confirming = nil
                        Task {
                            await model.save(shopID: review.shopID, recordID: review.recordID, action: review.action,
                                             permitsPlanning: { permitsResults })
                        }
                    }
                    .buttonStyle(PrimaryAction())
                    .disabled(!model.canReview(review.action, shopID: review.shopID, recordID: review.recordID, planning: permitsResults))
                }.navigationTitle(fd("Review shared change"))
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { confirming = nil } } }
            }
        }
    }
    private var decisionSearch: some View {
        Section(fd("Search household decisions")) {
            if let shop = model.searchShopID {
                LabeledContent(fd("Searching shared shop"), value: String(shop.uuidString.suffix(8)))
            } else {
                Text(fd("Search includes all shops assigned to you, regardless of the shop chosen for a saved decision."))
            }
            TextField(fd("Filter by dish"), text: $dish)
            TextField(fd("Filter by product"), text: $product)
            TextField(fd("Filter by occasion"), text: $occasion)
            Button(fd("Search decisions")) { search() }.disabled(!permitsResults)
            ForEach(model.results) { result in
                Button { Task { await model.open(shopID: result.shopId, id: result.id) } } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: result.decision).font(.headline).foregroundStyle(Theme.ink)
                        if let context = result.dish ?? result.product ?? result.occasion {
                            Text(verbatim: context).font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                        Text(result.scope == .lasting ? fd("Retained for future review") : fd("Applies to this pickup"))
                        if let date = serviceDate(result.recordedAt) {
                            Text(verbatim: date.formatted(date: .abbreviated, time: .shortened))
                        }
                        LabeledContent(fd("Shared shop"), value: String(result.shopId.uuidString.suffix(8)))
                    }
                }
            }
            if permitsResults && model.searched && model.results.isEmpty { Text(fd("No matching decisions.")) }
            if permitsResults && model.cursor != nil { Button(fd("More decisions")) { search(more: true) } }
        }
    }

    @ViewBuilder private func detail(_ record: FamilyDecisionRecord) -> some View {
        Section(fd("Decision details")) {
            Text(decisionKind(record.kind)).font(.headline)
            LabeledContent(fd("Shared shop"), value: String(record.shopId.uuidString.suffix(8)))
            Text(record.decision)
            if let dish = record.dish { LabeledContent(fd("Dish"), value: dish) }
            if let product = record.product { LabeledContent(fd("Product"), value: product) }
            if let occasion = record.occasion { LabeledContent(fd("Occasion"), value: occasion) }
            Text(record.scope == .lasting ? fd("Retained for future review") : fd("Applies to this pickup"))
            LabeledContent(fd("Observed outcome"), value: record.outcome ?? fd("Outcome unconfirmed"))
            LabeledContent(fd("Decision ID"), value: record.id.uuidString).textSelection(.enabled)
            if let date = serviceDate(record.recordedAt) { LabeledContent(fd("Recorded"), value: date.formatted()) }
            if let date = record.observedAt.flatMap(serviceDate) { LabeledContent(fd("Outcome recorded"), value: date.formatted()) }
            if let date = record.promotedAt.flatMap(serviceDate) { LabeledContent(fd("Preference retained"), value: date.formatted()) }
            DisclosureGroup(record.outcome == nil ? fd("Add observed outcome") : fd("Correct observed outcome")) {
                TextField(fd("What actually happened?"), text: $observation, axis: .vertical)
                Button(fd("Review observed outcome")) {
                    confirming = .init(shopID: record.shopId, recordID: record.id, action: .observe(version:record.version,text:observation))
                }.disabled(!model.canWrite || cleanDecisionField(observation) == nil || observation.utf16.count > 500)
            }
            if record.kind == .preference {
                if household.mealPreferenceScope?.administer == true {
                    // Ordinary household editing stays available independently of importing this decision.
                    HouseholdMealPreferencesLink(household: household, source: permitsResults ? record : nil)
                }
                if record.scope == .oneShop, permitsResults {
                    Button(fd("Review keeping this preference")) {
                        confirming = .init(shopID: record.shopId, recordID: record.id, action: .promote(version:record.version))
                    }
                    .disabled(!model.canWrite).frame(minHeight: 44)
                }
            }
        }
    }
    private func input(_ key: WritableKeyPath<FamilyDecisionInput,String?>) -> Binding<String> {
        Binding(get: { draft[keyPath:key] ?? "" }, set: { draft[keyPath:key] = $0.isEmpty ? nil : $0 })
    }
    private func search(more: Bool = false) {
        Task { await model.search(dish:cleanDecisionField(dish), product:cleanDecisionField(product), occasion:cleanDecisionField(occasion),more:more, permitsResults: { permitsResults }) }
    }
}
