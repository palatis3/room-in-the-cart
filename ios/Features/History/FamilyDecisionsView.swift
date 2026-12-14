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
                    Section {
                        Text(fd("Connect an adult household account to record a shared decision."))
                            .foregroundStyle(Theme.secondary)
                        NavigationLink {
                            HouseholdSettingsView(model: household)
                        } label: {
                            HistoryRouteLabel(fd("Open household"), symbol: "person.2")
                        }
                    } header: {
                        HistoryHeading(fd("Decisions for your shops"), symbol: "checklist")
                    }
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
            HistoryRouteLabel(fd("Saved pickup decisions on this iPhone"),
                              detail: fd("Store preferences and meal repairs by pickup"),
                              symbol: fromFamily ? "iphone" : "checklist", tint: DinnerTint.sage)
        }
        .accessibilityLabel(fd("Saved pickup decisions on this iPhone"))
        .accessibilityValue(fd("Store preferences and meal repairs by pickup"))
    }
}

private struct LocalDecisionList: View {
    let shopID: UUID?
    @State private var workspaceID: UUID?
    @State private var query = ""
    let reviewForHousehold: ((FamilyDecisionInput) -> Void)?
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var access: WorkspaceAccess
    @Environment(\.dismiss) private var dismiss

    init(shopID: UUID?, workspaceID: UUID?, reviewForHousehold: ((FamilyDecisionInput) -> Void)?) {
        self.shopID = shopID
        _workspaceID = State(initialValue: workspaceID)
        self.reviewForHousehold = reviewForHousehold
    }

    private var canRead: Bool {
        access.unlocked && workspaceID != nil && pickup.sourceWorkspaceID == workspaceID && pickup.ready
    }

    private func matches(_ item: PickupDecisionEvidence, query: String) -> Bool {
        let fields = [item.draft.dish, item.draft.product, item.draft.occasion, item.draft.decision]
        return fields.contains { $0?.localizedStandardContains(query) == true }
    }

    var body: some View {
        JournalList {
            if canRead {
                let groups = PickupDecisionEvidence.groups(in: pickup.journeys, shopID: shopID)
                let filtered = groups.compactMap { group -> PickupDecisionEvidence.Group? in
                    guard let match = cleanDecisionField(query), !group.title.localizedStandardContains(match) else { return group }
                    let items = group.decisions.filter { matches($0, query: match) }
                    guard !items.isEmpty else { return nil }
                    return .init(id: group.id, title: group.title, saved: group.saved, decisions: items)
                }
                if groups.isEmpty {
                    HistoryPanel(fd("Pickup decisions"), detail: fd("Saved store preferences and reviewed meal repairs will appear here."), pose: .book)
                } else if filtered.isEmpty {
                    Text(fd("No matching decisions."))
                    Button(fd("Clear search")) { query = "" }.frame(minHeight: 44)
                }
                ForEach(filtered) { group in
                    Section {
                        ForEach(group.decisions) { item in
                            decision(item)
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 4) {
                            HistoryHeading(group.title, symbol: "basket")
                            Text(verbatim: group.saved).font(.subheadline).foregroundStyle(Theme.secondary)
                        }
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
        .searchable(text: $query, prompt: fd("Find a pickup, dish or decision"))
        .onChange(of: canRead) { _, allowed in if !allowed { query = "" } }
        .privacySensitive()
    }

    private func decision(_ item: PickupDecisionEvidence) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            BrandScopeLabel(fd(item.draft.kind == .preference ? "Store preference" : "Meal repair"),
                            systemImage: item.draft.kind == .preference ? "heart" : "checklist")
            Text(verbatim: item.draft.decision).marketJournalTitle(.title3)
                .fixedSize(horizontal: false, vertical: true)
            if let dish = item.draft.dish { LabeledContent(fd("Dish"), value: dish) }
            if let product = item.draft.product { LabeledContent(fd("Product"), value: product) }
            if let occasion = item.draft.occasion { LabeledContent(fd("Occasion"), value: occasion) }
            ForEach(item.exclusions, id: \.self) { exclusion in LabeledContent(fd("Exclusion"), value: exclusion) }
            if let response = item.retailerResponse { LabeledContent(fd("Entered retailer response"), value: response) }
            ForEach(item.arrivals, id: \.key) { arrival in
                LabeledContent(fd("Recorded arrival"), value: "\(arrival.itemName) · \(pQuantity(arrival.received))")
            }
            Text(fd("Applies to this pickup")).font(.footnote).foregroundStyle(Theme.secondary)
            Text(fd("Meal outcome unconfirmed")).font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary)
            if let reviewForHousehold {
                Button {
                    guard canRead else { return }
                    reviewForHousehold(item.draft)
                    dismiss()
                } label: {
                    JournalActionLabel(fd("Prepare a shared copy for review"), systemImage: "doc.on.doc")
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
    private enum Focus: Hashable {
        case status, shop, detail, lookup, noMatches, result(UUID), reference(UUID)
    }
    @State private var destination: Focus?
    @AccessibilityFocusState private var focus: Focus?
    @State private var origin: Focus = .shop
    @State private var justSaved = false
    @State private var preparingCopy = false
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

    private var decisionList: some View {
        JournalList {
            PickupDecisionsLink(shopID: localShopID, fromFamily: true, reviewForHousehold: model.canWrite ? { input in
                draft = input
                editing = true
                preparingCopy = true
            } : nil)
            if model.record == nil, model.pending == nil, !editing {
                HistoryPanel(fd("Decisions for your shops"),
                             detail: fd("Only the assigned shopper can open a decision, record one or update its outcome. Notes on this iPhone stay private unless you save a shared copy."),
                             pose: .book)
            }
            if model.busy { ProgressView(fd("Checking decision records…")) }
            if let notice = model.notice {
                Text(verbatim: notice).font(.subheadline.weight(.medium))
                    .accessibilityFocused($focus, equals: .status)
                    .id(Focus.status)
            }
            if let pending = model.pending {
                Section(fd("Saved retry")) {
                    Text(fd("The service may already have this change. Retry the original to check it."))
                    Button(fd("Retry original change")) { Task { await model.retry() } }
                    Button(fd("Discard local retry"), role: .destructive) { retryToRemove = pending }
                        .accessibilityIdentifier("history.reviewDiscardDecisionRetry")
                }
            }
            if let record = model.record { detail(record) }
            shopSelection
            if let shopID = chosenShop, model.shops.contains(where: { UUID(uuidString: $0.id) == shopID }) {
                decisionEditor(shopID)
                savedDecisions(shopID)
            }
            if model.hasAssignedShops, permitsResults {
                decisionSearch
            } else if model.hasAssignedShops {
                Section(fd("Search household decisions")) {
                    Text(fd("A planning seat lets you search your assigned shops and keep preferences for later. You can still open a saved decision by its ID."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
        }
        .privacySensitive()
    }

    private var shopSelection: some View {
        Section {
            if editing && chosenShop == nil { Text(fd("Choose a shared shop, then review the copy before saving it.")) }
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
            NavigationLink {
                HouseholdShopSelector(household: household)
            } label: {
                HistoryRouteLabel(fd("Choose shared shop"), detail: ht("Changes the selected shop throughout the app."), symbol: "person.2")
            }
            .accessibilityLabel(fd("Choose shared shop"))
            .accessibilityValue(ht("Changes the selected shop throughout the app."))
            Button(fd("Refresh decision access")) {
                Task {
                    if !permitsResults { await membership.model(for: household.membershipSession)?.verifyMembership() }
                    await model.load()
                }
            }
            .frame(minHeight: 44)
        } header: {
            HistoryHeading(fd("Shared shop for this record"), symbol: "basket")
                .accessibilityFocused($focus, equals: .shop)
        }
        .id(Focus.shop)
    }

    private func open(_ id: UUID, shop: UUID, from source: Focus) {
        origin = source
        justSaved = false
        Task {
            await model.open(shopID: shop, id: id)
            if model.record?.id == id, model.record?.shopId == shop { destination = .detail }
        }
    }

    private func savedDecisions(_ shopID: UUID) -> some View {
        Section {
            HistoryInput(fd("Decision ID from another device"), text: $recordID)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button(fd("Open saved decision")) {
                if let id = UUID(uuidString: recordID) { open(id, shop: shopID, from: .lookup) }
            }
            .disabled(UUID(uuidString: recordID) == nil)
            .frame(minHeight: 44)
            .accessibilityFocused($focus, equals: .lookup)
            .id(Focus.lookup)
            ForEach(model.refs.filter { $0.shopID == shopID }) { ref in
                Button {
                    open(ref.id, shop: shopID, from: .reference(ref.id))
                } label: {
                    Label(fd("Saved decision") + " · " + String(ref.id.uuidString.suffix(8)), systemImage: "bookmark")
                        .frame(minHeight: 44)
                }
                .accessibilityFocused($focus, equals: .reference(ref.id))
                .id(Focus.reference(ref.id))
            }
        } header: {
            HistoryHeading(fd("Free saved decisions"), symbol: "bookmark")
        }
    }

    private func decisionEditor(_ shopID: UUID) -> some View {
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
            }
            .buttonStyle(PrimaryAction())
            .disabled(!model.canWrite || (try? draft.validate()) == nil)
        }
        .disclosureGroupStyle(LabeledFormDisclosureStyle(label: fd("Record a decision"), identifier: "history.recordDecision"))
    }

    var body: some View {
        ScrollViewReader { proxy in
            decisionList.onChange(of: destination) { _, target in
                guard let target else { return }
                destination = nil
                proxy.scrollTo(target, anchor: .top)
                focus = target
            }
        }
        .disabled(model.busy)
        .onChange(of: model.notice) { _, notice in
            if notice != nil { destination = .status }
        }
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
        .onChange(of: model.lastWrite) { _, write in
            guard write != nil else { return }
            draft = .init(kind: .preference, dish: nil, product: nil, occasion: nil, decision: "", outcome: nil)
            observation = ""
            editing = false
            justSaved = true
            origin = .shop
            destination = .detail
        }
        .task {
            await model.load()
            if preparingCopy {
                preparingCopy = false
                if model.notice == nil { destination = .shop }
            }
        }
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
                        Text(verbatim: input.decision).marketJournalTitle(.title3)
                        LabeledContent(fd("Observed outcome"), value: input.outcome ?? fd("Outcome unconfirmed"))
                    case .observe(_, let text):
                        if let record = model.record {
                            Text(verbatim: record.decision).marketJournalTitle(.title3)
                            if let outcome = record.outcome { LabeledContent(fd("Previous outcome"), value: outcome) }
                        }
                        LabeledContent(fd("Observed outcome"), value: text)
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
                }.privacySensitive().navigationTitle(fd("Review shared change"))
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { confirming = nil } } }
            }
        }
    }
    private var decisionSearch: some View {
        Section {
            if let shop = model.searchShopID {
                LabeledContent(fd("Searching shared shop"), value: String(shop.uuidString.suffix(8)))
            } else {
                Text(fd("Search includes all shops assigned to you, regardless of the shop chosen for a saved decision."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            HistoryInput(fd("Filter by dish"), text: $dish)
            HistoryInput(fd("Filter by product"), text: $product)
            HistoryInput(fd("Filter by occasion"), text: $occasion)
            Button(fd("Search decisions")) { search() }
                .buttonStyle(PrimaryAction()).disabled(!permitsResults)
            if !dish.isEmpty || !product.isEmpty || !occasion.isEmpty {
                Button(fd("Clear search")) {
                    dish = ""
                    product = ""
                    occasion = ""
                }
                .frame(minHeight: 44)
            }
            ForEach(model.results) { result in
                Button { open(result.id, shop: result.shopId, from: .result(result.id)) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        let context = [result.dish, result.product, result.occasion].compactMap { $0 }.joined(separator: " · ")
                        Text(verbatim: result.decision).marketJournalTitle(.headline)
                        if !context.isEmpty { Text(verbatim: context) }
                        Text(decisionKind(result.kind) + " · " + (result.scope == .lasting ? fd("Retained for future review") : fd("Applies to this pickup")))
                        if let date = serviceDate(result.recordedAt) {
                            Text(verbatim: date.formatted(date: .abbreviated, time: .shortened))
                        }
                        LabeledContent(fd("Shared shop"), value: String(result.shopId.uuidString.suffix(8)))
                    }
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityFocused($focus, equals: .result(result.id))
                .id(Focus.result(result.id))
            }
            if model.searched && model.results.isEmpty {
                Text(fd("No matching decisions."))
                    .accessibilityFocused($focus, equals: .noMatches)
                    .id(Focus.noMatches)
            }
            if model.cursor != nil { Button(fd("More decisions")) { search(more: true) }.frame(minHeight: 44) }
        } header: {
            HistoryHeading(fd("Search household decisions"), symbol: "magnifyingglass")
        }
    }

    @ViewBuilder private func detail(_ record: FamilyDecisionRecord) -> some View {
        Section {
            if justSaved {
                HistoryPanel(fd("Shared decision saved"), detail: decisionKind(record.kind),
                             pose: .checked, tint: DinnerTint.sage, acknowledgement: model.lastWrite?.hashValue)
            }
            VStack(alignment: .leading, spacing: 5) {
                if !justSaved { Text(decisionKind(record.kind)).font(.subheadline).foregroundStyle(Theme.secondary) }
                Text(verbatim: record.decision).marketJournalTitle(.title3)
                Text(record.scope == .lasting ? fd("Retained for future review") : fd("Applies to this pickup"))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            LabeledContent(fd("Shared shop"), value: String(record.shopId.uuidString.suffix(8)))
            if let dish = record.dish { LabeledContent(fd("Dish"), value: dish) }
            if let product = record.product { LabeledContent(fd("Product"), value: product) }
            if let occasion = record.occasion { LabeledContent(fd("Occasion"), value: occasion) }
            LabeledContent(fd("Observed outcome"), value: record.outcome ?? fd("Outcome unconfirmed"))
            if let date = serviceDate(record.recordedAt) { LabeledContent(fd("Recorded"), value: date.formatted()) }
            if let date = record.observedAt.flatMap(serviceDate) { LabeledContent(fd("Outcome recorded"), value: date.formatted()) }
            if let date = record.promotedAt.flatMap(serviceDate) { LabeledContent(fd("Preference retained"), value: date.formatted()) }
            DisclosureGroup(record.outcome == nil ? fd("Add observed outcome") : fd("Correct observed outcome")) {
                HistoryInput(fd("What actually happened?"), text: $observation, axis: .vertical)
                Button(fd("Review observed outcome")) {
                    confirming = .init(shopID: record.shopId, recordID: record.id, action: .observe(version:record.version,text:observation))
                }.disabled(!model.canWrite || cleanDecisionField(observation) == nil || observation.utf16.count > 500)
            }
            .disclosureGroupStyle(LabeledFormDisclosureStyle(identifier: "history.reviewOutcome"))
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
            LabeledContent(fd("Decision ID"), value: record.id.uuidString).font(.caption).textSelection(.enabled)
            Button(fd("Close decision")) {
                model.closeRecord()
                switch origin {
                case .result(let id) where !permitsResults || !model.results.contains(where: { $0.id == id }):
                    destination = .shop
                default:
                    destination = origin
                }
            }
            .frame(minHeight: 44)
        } header: {
            HistoryHeading(fd("Decision details"), symbol: "checklist")
                .accessibilityFocused($focus, equals: .detail)
        }
        .id(Focus.detail)
    }
    private func input(_ key: WritableKeyPath<FamilyDecisionInput,String?>) -> Binding<String> {
        Binding(get: { draft[keyPath:key] ?? "" }, set: { draft[keyPath:key] = $0.isEmpty ? nil : $0 })
    }
    private func search(more: Bool = false) {
        Task {
            let index = more ? model.results.count : 0
            await model.search(dish: cleanDecisionField(dish), product: cleanDecisionField(product), occasion: cleanDecisionField(occasion),
                               more: more, permitsResults: { permitsResults })
            guard permitsResults, model.searched else { return }
            if model.results.indices.contains(index) { destination = .result(model.results[index].id) }
            else if model.results.isEmpty { destination = .noMatches }
        }
    }
}
