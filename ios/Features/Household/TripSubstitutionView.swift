import HouseholdClient
import SwiftUI

private extension TripSubstitutionChoice {
    var title: String {
        switch self {
        case .undecided: householdTripText("No answer yet")
        case .exact: householdTripText("This exact pack")
        case .alternative: householdTripText("This named alternative is OK")
        case .skip: householdTripText("Skip if unavailable")
        }
    }
}

struct TripSubstitutionLink: View {
    @ObservedObject var household: HouseholdModel
    let request: OwnRequest
    var body: some View {
        if request.route == "current", request.carriedForward != true, request.fromPreviousShop != true, ["pending", "clarified", "added"].contains(request.status),
           let shop = UUID(uuidString: request.shopId), let id = UUID(uuidString: request.id),
           household.adultRequestScope(shop: shop, capability: "trip_substitutions") != nil {
            NavigationLink {
                PrivateAdultRequestSurface(household: household, shopID: shop, capability: "trip_substitutions",
                                           unavailableMessage: householdTripText("This choice is no longer available.")) { scope in
                    TripSubstitutionView(household: household, scope: scope, requestID: id, request: request)
                }
            } label: {
                ShopActionLabel(householdTripText("If this pack is unavailable"), systemImage: "arrow.triangle.2.circlepath")
            }.accessibilityIdentifier("household.substitution." + request.id)
        }
    }
}

private extension SubstitutionReadback {
    var message: String {
        switch self {
        case .unsent: householdTripText("Your edit wasn’t sent. Reconnect to review this request.")
        case .unknown: householdTripText("The shopper may already have your choice. Check the shared choice when connected.")
        case .unavailable: householdTripText("This choice is no longer available.")
        case .review: householdTripText("Refresh to review the current request and its permissions.")
        }
    }
}

private struct TripSubstitutionView: View {
    @ObservedObject var household: HouseholdModel
    let scope: AdultRequestViewScope
    let requestID: UUID
    let request: OwnRequest
    @StateObject private var model: TripSubstitutionModel
    @Environment(\.dismiss) private var dismiss

    init(household: HouseholdModel, scope: AdultRequestViewScope, requestID: UUID, request: OwnRequest) {
        self.household = household
        self.scope = scope
        self.requestID = requestID
        self.request = request
        _model = StateObject(wrappedValue: TripSubstitutionModel(household: household, scope: scope, requestID: requestID))
    }

    var body: some View {
        WorkingForm {
            if let page = model.page {
                Section(ht("Request")) {
                    let amount = request.revision == page.requestRevision && request.originalItem == page.originalItem
                        ? request.ownQuantity : nil
                    VStack(alignment: .leading, spacing: 7) {
                        Text(requestDuplicateText("Original request")).font(.subheadline).foregroundStyle(Theme.secondary)
                        Text(verbatim: page.originalItem).marketJournalTitle(.title2)
                        if let amount { LabeledContent(ht("Quantity"), value: amount) }
                        if let requester = page.requesterLabel {
                            LabeledContent(householdTripText("Requested by"), value: requester)
                        }
                        Divider()
                        LabeledContent(householdTripText("Requester’s choice"), value: page.choice.title)
                            .font(.body.weight(.medium))
                        if let approved = page.alternative {
                            Text(shopText("Alternative pack")).font(.subheadline).foregroundStyle(Theme.secondary)
                            Text(verbatim: approved).marketJournalTitle(.title3)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .shopPaper()
                    if let phase = page.shopPhase {
                        BrandScopeLabel(ht(phase == "draft" ? "Draft shared shop" : "Frozen shared shop"),
                                        systemImage: shopPhaseSymbol(phase))
                    }
                    if let date = page.shopCreatedAt.flatMap(serviceDate) {
                        LabeledContent(householdTripText("Shop created"), value: date.formatted(date: .abbreviated, time: .shortened))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    LabeledContent(householdTripText("Shop reference"), value: String(scope.shop.uuidString.prefix(8)))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    if page.own && page.choice != .undecided {
                        Label(householdTripText("The household received this choice. The shopper’s read status is unknown."),
                              systemImage: "checkmark.circle")
                            .font(.subheadline.weight(.medium))
                    }
                    Text(householdTripText("This is the requester’s preference for the shopper. Record the retailer’s response and what arrived separately."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    if !page.own {
                        SharedSafetyButton(channel: household.sharedSafetyChannel(afterBlock: {
                            model.close()
                            await model.load()
                            await household.refresh()
                        }), fields: [
                            SharedMessageField(.request, requestID.uuidString, page.requestRevision, .item, page.originalItem),
                            SharedMessageField(.request, requestID.uuidString, page.requestRevision, .amount, amount),
                            SharedMessageField(.substitution, requestID.uuidString, page.revision, .alternative, page.alternative)
                        ].compactMap { $0 })
                    }
                }
                if page.own {
                    Section(householdTripText("Tell the shopper for this trip")) {
                        Picker(householdTripText("Requester’s choice"), selection: $model.selection) {
                            ForEach(TripSubstitutionChoice.allCases, id: \.self) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        if model.selection == .alternative {
                            let title = householdTripText("Name the alternative pack")
                            WorkingField(title) {
                                TextField(title, text: $model.name, prompt: Text(verbatim: ""), axis: .vertical)
                                    .textFieldStyle(WorkingInputStyle())
                                    .accessibilityIdentifier("household.substitution.alternative")
                            }
                        }
                        Button(householdTripText("Share my choice with the shopper")) { Task { await model.save() } }
                            .buttonStyle(PrimaryAction())
                            .disabled(!model.canShare)
                            .accessibilityIdentifier("household.substitution.save")
                    }
                }
            }
            if let notice = model.notice { Text(notice).font(.callout.weight(.medium)).foregroundStyle(Theme.warning) }
            if model.recovery == .unavailable {
                Button(householdTripText("Return to requests")) { dismiss() }
            }
            Button(householdTripText("Check shared choice")) { Task { await model.load() } }
                .accessibilityIdentifier("household.substitution.check")
            if model.busy { ProgressView() }
        }
        .navigationTitle(householdTripText("Requester’s choice"))
        .disabled(model.busy)
        .task {
            await model.load()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                await model.load()
            }
        }
        .onDisappear { model.close() }
    }
}

@MainActor final class TripSubstitutionModel: ObservableObject {
    @Published private(set) var page: TripSubstitution?
    @Published var selection = TripSubstitutionChoice.undecided {
        didSet { if selection != oldValue { retryKey = UUID() } }
    }
    @Published var name = "" {
        didSet { if name != oldValue { retryKey = UUID() } }
    }
    @Published private(set) var busy = false
    @Published private(set) var notice: String?
    @Published private(set) var recovery = SubstitutionReadback.review
    private let household: HouseholdModel
    private let scope: AdultRequestViewScope
    private let requestID: UUID
    private var life = UUID()
    private var retryKey = UUID()

    init(household: HouseholdModel, scope: AdultRequestViewScope, requestID: UUID) {
        self.household = household
        self.scope = scope
        self.requestID = requestID
    }

    private var current: Bool { household.adultRequestScope(shop: scope.shop, capability: "trip_substitutions") == scope }
    private var alternative: String? { selection == .alternative ? name.trimmingCharacters(in: .whitespacesAndNewlines) : nil }
    private var hasEdit: Bool { page.map { $0.own && (selection != $0.choice || alternative != $0.alternative) } ?? false }
    var canShare: Bool {
        hasEdit && selection != .undecided && (selection != .alternative || (alternative?.isEmpty == false && name.utf16.count <= 240))
    }

    func close() {
        life = UUID()
        page = nil
        name = ""
        selection = .undecided
        recovery = .review
        notice = nil
        busy = false
    }

    func load() async { await perform { try await $0.substitution(for: self.requestID, in: $1) } }
    func save() async {
        guard canShare, let reviewed = page else { return }
        let choice = selection, label = alternative, key = retryKey
        await perform(sharing: true) { try await $0.saveSubstitution(choice, alternative: label, reviewed: reviewed, in: $1, key: key) }
    }
    private func perform(sharing: Bool = false, _ action: (HouseholdService, AdultShopRequestSession) async throws -> TripSubstitution) async {
        guard current, !busy, let service = household.service, let projection = household.projection else { return }
        let token = life
        let hadEdit = hasEdit
        var attemptedShare = false
        busy = true
        defer {
            if life == token {
                if current { busy = false } else { close() }
            }
        }
        do {
            let session = try await service.adultShopRequestSession(projection, shopID: scope.shop)
            guard life == token, current else { return }
            attemptedShare = sharing
            let fresh = try await action(service, session)
            guard life == token, current else { return }
            let previous = page
            if fresh != page {
                selection = fresh.choice
                name = fresh.alternative ?? ""
                retryKey = UUID()
            }
            page = fresh
            recovery = .review
            if let previous, previous.authorityEpoch != fresh.authorityEpoch {
                notice = householdTripText("The assigned shopper changed. Review the current choice.")
            } else if let previous, !sharing, hadEdit, previous != fresh {
                notice = householdTripText("This request changed. Review the current choice before sharing.")
            } else {
                notice = nil
            }
        } catch {
            guard life == token, current else { return }
            if let message = sharedPublicationNotice(error) {
                notice = message
                return
            }
            // An unavailable response or a newer request invalidates the wording under review.
            page = nil; name = ""; selection = .undecided
            if let failure = error as? ClientError, failure == .sessionNeeded || failure == .accessEnded {
                await household.endTripDeviceAccess(failure, reviewed: scope)
                return
            }
            recovery = recovery.after(error as? ClientError, attemptedShare: attemptedShare, hadEdit: hadEdit)
            notice = recovery.message
        }
    }
}
