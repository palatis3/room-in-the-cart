import Foundation
import Combine
import CryptoKit
import CoreDomain
import LocalStore
import RecordArchive

func pTr(_ key: String) -> String { String(localized: String.LocalizationValue(key), table: "Pickup") }
func pCook(_ key: String, language: String) -> String {
    let code = language.hasPrefix("es") ? "es" : "en"
    let bundle = Bundle.main.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
    return bundle.localizedString(forKey: key, value: key, table: "Pickup")
}

func pMoney(_ money: Money) -> String { moneyText(money) }
func pExclusions(_ values: [String]) -> String {
    var seen = Set<String>()
    return values.filter { seen.insert($0).inserted }.joined(separator: ", ")
}
func pQuantity(_ quantity: Quantity, language: String? = nil) -> String {
    pQuantity(quantity.amount, unit: quantity.unit, language: language)
}
func pQuantity(_ amount: Rational, unit: UnitOfMeasure, language: String? = nil) -> String {
    pQuantity(amount.description, unit: unit, singular: amount == .one, language: language)
}

// Coverage from the shared service can contain exact fractions larger than Int64.
func pQuantity(_ exactAmount: String, unit: UnitOfMeasure, singular: Bool, language: String?,
               properFraction: Bool = false) -> String {
    if properFraction && unit == .count {
        let key = "Fractional count unit"
        return exactAmount + " " + (language.map { pCook(key, language: $0) } ?? pTr(key))
    }
    let label = pUnitLabel(unit, singular: singular, language: language)
    return "\(exactAmount) \(label)"
}

func pUnitLabel(_ unit: UnitOfMeasure, singular: Bool, language: String?) -> String {
    let key: String
    if unit == .count {
        key = singular ? "One count unit" : "count"
    } else {
        key = singular ? unit.rawValue : "Quantity plural " + unit.rawValue
    }
    return language.map { pCook(key, language: $0) } ?? pTr(key)
}

enum NextShopDisposition: String, Codable, CaseIterable {
    case keep, accept, handled, dismissed
}

struct NextShopReview: Codable, Equatable {
    let sourceRevision: Int64
    let choices: [UUID: NextShopDisposition]
}

/// The review and the new draft use the same confirmed stock and remaining portions.
struct NextShopMealNeeds: Equatable {
    let urgent: [UrgentMealNeed]
    let meals: [AllocationNeed]
    let unverified: Set<UUID>
}

extension PickupJourney {
    func nextShopMealNeeds(closing: [UUID: NextShopDisposition], at instant: Date) throws -> NextShopMealNeeds {
        let coverage = try carryoverAllocation(at: instant)
        let byID = Dictionary(uniqueKeysWithValues: coverage.demands.map { ($0.id, $0) })
        let currentUrgent = recoveryCurrentUrgent
        let urgentIDs = Set(currentUrgent.map(\.id))
        let urgent = currentUrgent.compactMap { original -> UrgentMealNeed? in
            guard !original.resolved, byID[original.id]?.shortfall != .zero else { return nil }
            var need = original
            if let demand = byID[original.id], let shortfall = demand.shortfall {
                need.required = Quantity(amount: shortfall, unit: demand.unit, originalLiteral: shortfall.description)
            }
            need.carriedFromID = id
            return need
        }
        let handledLines = Set(deferred.filter {
            ["handled", "dismissed"].contains(closing[$0.id]?.rawValue ?? $0.status)
        }.map { $0.line.id })
        // Earlier deferrals may have no active allocation on this pickup.
        var meals = carriedMeals.filter { !handledLines.contains($0.orderLineID) && byID[$0.id] == nil }
        for original in recoveryCurrentAllocationNeeds where !urgentIDs.contains(original.id) && !handledLines.contains(original.orderLineID) {
            guard let demand = byID[original.id], demand.shortfall != .zero else { continue }
            let remaining = demand.shortfall.map { Quantity(amount: $0, unit: demand.unit, originalLiteral: $0.description) }
            meals.append(AllocationNeed(id: original.id, orderLineID: original.orderLineID, name: original.name,
                                        amount: remaining ?? original.amount, priority: original.priority))
        }
        return NextShopMealNeeds(urgent: urgent, meals: meals, unverified: Set(coverage.demands.filter { $0.shortfall == nil }.map(\.id)))
    }
}

struct DeferredPickupNeed: Codable, Equatable, Identifiable {
    let id: UUID
    let sourceShopID: UUID
    let line: BasketLine
    var status: String = "review"
}
struct UrgentMealNeed: Codable, Equatable, Identifiable {
    let id: UUID
    let food: String
    let meal: String
    var required: Quantity
    let available: Quantity
    let due: Date?
    let confirmedAt: Date
    var repair: String = ""
    var resolved: Bool = false
    var carriedFromID: UUID? = nil
}
struct PickupRepair: Codable, Equatable, Identifiable {
    let id: UUID
    let needID: UUID
    let instruction: String
    let createdAt: Date
    let extraTripAgreed: Bool
    let repeatMealAgreed: Bool
    let elapsedMinutes: Int?
    let due: Date?
    var timingConfirmed: Bool {
        guard let elapsedMinutes, let due else { return false }
        return createdAt.addingTimeInterval(TimeInterval(elapsedMinutes * 60)) <= due
    }
}
struct PickupCookShareEvent: Codable, Equatable, Identifiable {
    let id: UUID
    let noteID: UUID
    let occurredAt: Date
    let action: HandoffActionKind
    let destination: String?
}
struct PickupCookNote: Codable, Equatable, Identifiable {
    let id: UUID
    let text: String
    let language: String
    let createdAt: Date
    let revision: Int64
    var sentTo: String?
    var sentAt: Date?
    var reviewedHandoff: CookHandoffReview?
}
struct PickupOfferAction: Codable, Equatable, Identifiable {
    let id: UUID
    let offerID: UUID
    let kind: HandoffActionKind
    let occurredAt: Date
}
struct PickupOffer: Codable, Equatable, Identifiable {
    let id: UUID
    let lineID: UUID
    let replacement: String
    let required: Quantity
    let remainingOriginal: Quantity
    let price: CostEvidence
    let ceiling: Money?
    let deadline: RetailerDeadline
    let fallback: String
    var householdPreference: String
    var retailerResponse: String
    var awaitingRetailerResponse: Bool {
        retailerResponse.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var evaluation: PickupOfferEvaluationEvidence? = nil
}
struct PickupRecoveryPreparation: Codable, Equatable {
    let requiredLeadMinutes: Int?
    let advanceComplete: Bool
}
struct PickupNeedDetail: Codable, Equatable, Identifiable {
    let id: UUID
    let mealName: String
    let exclusions: [String]
    var scheduledDay: MealDay?
    let leadTimeMinutes: Int?
    let completedSteps: [String]
    var sourceContributionID: UUID? = nil
    var sourceOccurrenceID: UUID? = nil
    var sourceGroupID: UUID? = nil
    var sourceLedgerRevisionID: UUID? = nil
    var due: Date? = nil
    var preparationNotes: [String]? = nil
    var recoveryPreparation: PickupRecoveryPreparation? = nil
    var sourceURL: String? = nil
}
struct PickupDeferralReview {
    fileprivate let workspaceID: UUID
    fileprivate let shopID: UUID
    fileprivate let sourceRevision: Int64
    fileprivate let proposal: BasketProposal
    let comparison: CheckoutComparison
}

struct EarlierCheckoutQuote: Codable, Equatable, Identifiable {
    let id: Int64 // The durable pickup revision that held this quote.
    let basketRevisionID: UUID
    let quote: CheckoutQuote
    let cap: CheckoutCap?
}

struct PickupJourney: Codable, Equatable, Identifiable {
    let id: UUID
    var version = 1
    var revision: Int64 = 0
    var basket: BasketPlan?
    var context: CheckoutContext?
    var cap: CheckoutCap?
    var quote: CheckoutQuote?
    var quotedRevisionID: UUID?
    var basketPriceTerms: PickupPricingTerms?
    var earlierQuotes: [EarlierCheckoutQuote] = []
    var frozenQuotes: [UUID: CheckoutQuote] = [:]
    // A missing entry also covers older snapshots whose cap was never recorded.
    var frozenCaps: [String: CheckoutCap]?
    var pickup: PickupLedger?
    var needs: [AllocationNeed] = []
    var plannedNeeds: [AllocationNeed] = []
    var needDetails: [PickupNeedDetail] = []
    var mealSource: PickupCheckoutMealSource?
    var mealRecovery: PickupMealRecoveryHistory?
    var cookedMeals: [PantryCookRecord]?
    var ledgerBasis: ShopBasis?
    // Standalone and carried-forward pickups may have no shopping-list basis.
    var standaloneCurrency: Currency?
    var currency: Currency { ledgerBasis?.currency ?? standaloneCurrency ?? context?.currency ?? cap?.amount.currency ?? .usd }
    var ledgerSourceRevisionID: UUID?
    var ledgerPackSelections: [LedgerPackSelection] = []
    var originShopID: UUID?
    var nextShopReview: NextShopReview?
    var carriedMeals: [AllocationNeed] = []
    var urgent: [UrgentMealNeed] = []
    var stockLots: [ConfirmedStockLot] = []
    var stockNeeds: [StockNeed] = []
    var awayCarryovers: [AwayCarryoverRecord] = []
    var repairs: [PickupRepair] = []
    var deferred: [DeferredPickupNeed] = []
    var flexible: Set<UUID> = []
    var proposals: [BasketProposal] = []
    var undoneProposals: Set<UUID> = []
    var offers: [PickupOffer] = []
    var offerActions: [PickupOfferAction] = []
    var notes: [PickupCookNote] = []
    var recipientSends: [RecipientSend]?
    var cookShareEvents: [PickupCookShareEvent] = []
    var settlement = SettlementLedger()
    var feedback: PickupFeedback?
    var closedAt: Date?
    var savedAt: Date
}

// New optional local projections can be absent in an earlier version-one document.
// Required identity/version/date still fail closed, and validate checks all links.
extension PickupJourney {
    // Older versions allowed a later quote to overwrite the active store and cap while frozen.
    mutating func restoreCheckoutTerms(from snapshot: HandoffSnapshot) {
        guard let frozen = frozenQuotes[snapshot.id] else { return }
        if let savedCap = frozenCaps?[snapshot.id.uuidString] {
            cap = savedCap
        } else if quote != frozen || context != frozen.context {
            cap = nil
        }
        context = frozen.context
    }

    private func observedArrivalLines(at instant: Date) -> Set<UUID> {
        Set(pickup?.receipts.filter { $0.receivedAt <= instant }.map(\.key.orderLineID) ?? [])
    }

    func unobservedRetailerLines(at instant: Date) -> [PickupOrderLine] {
        guard closedAt == nil, basket?.phase == .reportedPlaced else { return [] }
        let observed = observedArrivalLines(at: instant)
        return retailerOrderLines.filter { !observed.contains($0.id) }
    }

    func shouldResumeArrival(at instant: Date) -> Bool {
        let outstanding = Set(unobservedRetailerLines(at: instant).map(\.id))
        // The separate offer shortcut already resumes an outstanding line, including after its cutoff.
        return !outstanding.isEmpty && !offers.contains { outstanding.contains($0.lineID) }
    }

    func unfilledOffers(at instant: Date) -> [PickupOffer] {
        guard closedAt == nil else { return [] }
        let observed = observedArrivalLines(at: instant)
        let activeLines = Set(retailerOrderLines.map(\.id))
        return offers.filter { activeLines.contains($0.lineID) && !observed.contains($0.lineID) }
    }

    func nextUnfilledOffer(at date: Date) -> PickupOffer? {
        let outstanding = unfilledOffers(at: date).sorted { $0.deadline.cutoff < $1.deadline.cutoff }
        return outstanding.first { date < $0.deadline.cutoff } ?? outstanding.last
    }

    private enum CodingKeys: String, CodingKey {
        case standaloneCurrency, recipientSends, mealSource, mealRecovery, cookedMeals, earlierQuotes, basketPriceTerms
        case awayCarryovers, id, savedAt, version, revision, basket, context, cap, quote, quotedRevisionID, frozenQuotes, frozenCaps, pickup, needs, plannedNeeds, needDetails, ledgerBasis, ledgerSourceRevisionID, ledgerPackSelections, originShopID, nextShopReview, carriedMeals, urgent, stockLots, stockNeeds, repairs, deferred, flexible, proposals, undoneProposals, offers, offerActions, notes, cookShareEvents, settlement, closedAt, feedback
    }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try container.decode(UUID.self, forKey: .id), savedAt: try container.decode(Date.self, forKey: .savedAt))
        version = try container.decode(Int.self, forKey: .version)
        revision = try container.decode(Int64.self, forKey: .revision)
        basket = try container.decodeIfPresent(BasketPlan.self, forKey: .basket)
        context = try container.decodeIfPresent(CheckoutContext.self, forKey: .context)
        cap = try container.decodeIfPresent(CheckoutCap.self, forKey: .cap)
        quote = try container.decodeIfPresent(CheckoutQuote.self, forKey: .quote)
        quotedRevisionID = try container.decodeIfPresent(UUID.self, forKey: .quotedRevisionID)
        basketPriceTerms = try container.decodeIfPresent(PickupPricingTerms.self, forKey: .basketPriceTerms)
        earlierQuotes = try container.decodeIfPresent([EarlierCheckoutQuote].self, forKey: .earlierQuotes) ?? []
        if let decoded = try container.decodeIfPresent([UUID: CheckoutQuote].self, forKey: .frozenQuotes) { frozenQuotes = decoded }
        frozenCaps = try container.decodeIfPresent([String: CheckoutCap].self, forKey: .frozenCaps)
        pickup = try container.decodeIfPresent(PickupLedger.self, forKey: .pickup)
        if let decoded = try container.decodeIfPresent([AllocationNeed].self, forKey: .needs) { needs = decoded }
        if let decoded = try container.decodeIfPresent([AllocationNeed].self, forKey: .plannedNeeds) { plannedNeeds = decoded }
        if let decoded = try container.decodeIfPresent([PickupNeedDetail].self, forKey: .needDetails) { needDetails = decoded }
        standaloneCurrency = try container.decodeIfPresent(Currency.self, forKey: .standaloneCurrency)
        ledgerBasis = try container.decodeIfPresent(ShopBasis.self, forKey: .ledgerBasis)
        ledgerSourceRevisionID = try container.decodeIfPresent(UUID.self, forKey: .ledgerSourceRevisionID)
        ledgerPackSelections = try container.decodeIfPresent([LedgerPackSelection].self, forKey: .ledgerPackSelections) ?? []
        originShopID = try container.decodeIfPresent(UUID.self, forKey: .originShopID)
        nextShopReview = try container.decodeIfPresent(NextShopReview.self, forKey: .nextShopReview)
        if let decoded = try container.decodeIfPresent([AllocationNeed].self, forKey: .carriedMeals) { carriedMeals = decoded }
        if let decoded = try container.decodeIfPresent([UrgentMealNeed].self, forKey: .urgent) { urgent = decoded }
        if let decoded = try container.decodeIfPresent([ConfirmedStockLot].self, forKey: .stockLots) { stockLots = decoded }
        if let decoded = try container.decodeIfPresent([StockNeed].self, forKey: .stockNeeds) { stockNeeds = decoded }
        awayCarryovers = try container.decodeIfPresent([AwayCarryoverRecord].self, forKey: .awayCarryovers) ?? []
        if let decoded = try container.decodeIfPresent([PickupRepair].self, forKey: .repairs) { repairs = decoded }
        if let decoded = try container.decodeIfPresent([DeferredPickupNeed].self, forKey: .deferred) { deferred = decoded }
        if let decoded = try container.decodeIfPresent(Set<UUID>.self, forKey: .flexible) { flexible = decoded }
        if let decoded = try container.decodeIfPresent([BasketProposal].self, forKey: .proposals) { proposals = decoded }
        if let decoded = try container.decodeIfPresent(Set<UUID>.self, forKey: .undoneProposals) { undoneProposals = decoded }
        if let decoded = try container.decodeIfPresent([PickupOffer].self, forKey: .offers) { offers = decoded }
        if let decoded = try container.decodeIfPresent([PickupOfferAction].self, forKey: .offerActions) { offerActions = decoded }
        if let decoded = try container.decodeIfPresent([PickupCookNote].self, forKey: .notes) { notes = decoded }
        recipientSends = try container.decodeIfPresent([RecipientSend].self, forKey: .recipientSends)
        mealSource = try container.decodeIfPresent(PickupCheckoutMealSource.self, forKey: .mealSource)
        mealRecovery = try container.decodeIfPresent(PickupMealRecoveryHistory.self, forKey: .mealRecovery)
        cookedMeals = try container.decodeIfPresent([PantryCookRecord].self, forKey: .cookedMeals)
        if let decoded = try container.decodeIfPresent([PickupCookShareEvent].self, forKey: .cookShareEvents) { cookShareEvents = decoded }
        if let decoded = try container.decodeIfPresent(SettlementLedger.self, forKey: .settlement) { settlement = decoded }
        feedback = try container.decodeIfPresent(PickupFeedback.self, forKey: .feedback)
        closedAt = try container.decodeIfPresent(Date.self, forKey: .closedAt)
        if let basket, !basket.amendments.isEmpty, let pickup, let branch = context?.branchID,
           let original = basket.reportedOrderLines,
           Dictionary(uniqueKeysWithValues: pickup.orderLines.map { ($0.id, $0) }) ==
            Dictionary(uniqueKeysWithValues: original.map { ($0.id, PickupOrderLine(id: $0.id, branchID: branch, name: $0.name, ordered: $0.quantity)) }) {
            self.pickup = try pickup.withOrderLines(basket.physicalOrderLines(branch: branch))
        }

    }
}

private enum PickupModelError: Error { case missing, invalid, pending, unsupported }

/// A draft belongs to the placed order that opened the editor. A different tab can
/// select another pickup without dismissing this editor or changing its SwiftUI state.
struct PickupOrderSource: Equatable {
    let workspaceID: UUID
    let generation: UUID
    let journeyID: UUID
    let orderID: UUID
    let currency: Currency

    @MainActor init?(model: PickupModel) {
        guard model.ready, let workspaceID = model.sourceWorkspaceID,
              let journey = model.journey, let orderID = journey.pickup?.orderID else { return nil }
        self.workspaceID = workspaceID
        generation = model.privatePantryGeneration
        journeyID = journey.id
        self.orderID = orderID
        currency = journey.currency
    }

    @MainActor func original(in model: PickupModel) -> PickupJourney? {
        guard model.ready, model.sourceWorkspaceID == workspaceID, model.privatePantryGeneration == generation,
              let journey = model.journeys.first(where: { $0.id == journeyID }),
              journey.pickup?.orderID == orderID, journey.currency == currency else { return nil }
        return journey
    }

    @MainActor func matches(_ model: PickupModel) -> Bool {
        model.selectedID == journeyID && original(in: model) != nil
    }
}

struct PickupPersistenceLocation {
    let databaseURL: URL
    let resetTestDatabase: Bool

    /// An injected database is authoritative, including in UI-test processes.
    /// Resolve the default support location only when no database was supplied.
    static func resolve(databaseURL: URL?, arguments: [String],
                        applicationSupport: () throws -> URL) rethrows -> PickupPersistenceLocation {
        if let databaseURL { return PickupPersistenceLocation(databaseURL: databaseURL, resetTestDatabase: false) }
        let base = try applicationSupport()
        #if DEBUG
        if arguments.contains("--ui-testing") {
            return PickupPersistenceLocation(databaseURL: base.appendingPathComponent("UITestWorkspace", isDirectory: true).appendingPathComponent("pickup.sqlite"),
                resetTestDatabase: arguments.contains("--reset-test-workspace"))
        }
        #endif
        return PickupPersistenceLocation(databaseURL: base.appendingPathComponent("RoomInTheCart", isDirectory: true).appendingPathComponent("pickup.sqlite"), resetTestDatabase: false)
    }
}

/// One durable document per journey. Candidate data is published only after SQLite
/// commits; retry writes the identical encoded candidate and original event IDs.
@MainActor final class PickupModel: ObservableObject, PantryErasureObserver {
    /// Captures the actual reviewed ledger, before asynchronous pantry refresh or
    /// save preparation. A fresh store read cannot silently replace this base.
    struct CheckoutLedgerBasis: Equatable {
        let originID: UUID
        let revision: Int64
        let digest: Data
        @MainActor init(ledger: LedgerModel) throws {
            guard ledger.ready, !ledger.saving, !ledger.hasPendingSave, let origin = ledger.sourceWorkspaceID else {
                throw LedgerCheckoutError.staleSource
            }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            originID = origin; revision = ledger.revision
            digest = Data(SHA256.hash(data: try encoder.encode(ledger.workspace)))
        }
        func matches(_ request: PantryPickupDelta.Request) -> Bool {
            request.ledgerOriginID == originID && request.ledgerRevision == revision && request.ledgerDigest == digest
        }
    }
    /// Exact inventory and ledger basis shown by a canonical recovery preview.
    /// The prepared source delta must produce these same claims before journaling.
    struct PantryWriteReview {
        let inventory: LedgerCanonicalPackStockEvidence.Basis
        let ledger: CheckoutLedgerBasis
        let resultingReservations: [InventoryReservation]
        func matches(_ review: PantryPickupCommitPort.Review) -> Bool {
            let actualHeads = review.sourceRevisions.map {
                LedgerCanonicalPackStockEvidence.SourceHead(journeyID: $0.key, revision: $0.value)
            }.sorted { $0.journeyID.uuidString < $1.journeyID.uuidString }
            return review.submission.request.originID == inventory.originID &&
                review.submission.request.inventoryRevision == inventory.inventoryRevision &&
                actualHeads == inventory.sourceHeads.sorted { $0.journeyID.uuidString < $1.journeyID.uuidString } &&
                ledger.matches(review.submission.request) &&
                review.resultingReservations.sorted { $0.id.uuidString < $1.id.uuidString } ==
                    resultingReservations.sorted { $0.id.uuidString < $1.id.uuidString }
        }
    }
    struct PantryConfiguration {
        let privateDinnerActorID: UUID?
        let ledger: LedgerStore
        let pendingStore: PantryPickupPendingStore
        let gate: PantryMutationGate
        let authorize: () -> Bool
        let erasureAuthorization: () -> Bool
        var erasureJournalDirectory: URL {
            pendingStore.fileURL.deletingLastPathComponent().appendingPathComponent("PrivacyErasure", isDirectory: true)
        }
        let foodPendingStore: PantryPendingStore?
        let packSelectionPort: PantryPackSelectionCommitPort?
        init(ledger: LedgerStore, pendingStore: PantryPickupPendingStore, gate: PantryMutationGate,
             authorize: @escaping () -> Bool, foodPendingStore: PantryPendingStore? = nil,
             packSelectionPort: PantryPackSelectionCommitPort? = nil, erasureAuthorization: (() -> Bool)? = nil, privateDinnerActorID: UUID? = nil) {
            self.ledger = ledger; self.pendingStore = pendingStore; self.gate = gate
            self.authorize = authorize; self.erasureAuthorization = erasureAuthorization ?? authorize
            self.privateDinnerActorID = privateDinnerActorID
            self.foodPendingStore = foodPendingStore
            self.packSelectionPort = packSelectionPort
        }
    }
    @Published private(set) var journeys: [PickupJourney] = []
    var arrivalDrafts = ArrivalDrafts()
    @Published var selectedID: UUID?
    @Published private(set) var ready = false
    @Published private(set) var saving = false
    @Published private(set) var hasPendingSave = false
    @Published private(set) var pantrySnapshot: PantryRepository.Snapshot?
    @Published private(set) var pantryReadIsCurrent = false
    /// Remains true if private data is cleared, so views cannot fall back to an
    /// old journey's copied stock after this model has observed cutover.
    @Published private(set) var pantryIsActive = false
    @Published var error: String?
    private var store: ComparisonStore?
    private var surfaceListingVersion: ComparisonListingVersion?
    private let databaseURL: URL?
    private let clock: () -> Date
    private let launchArguments: [String]
    private let mutationGate: PantryMutationGate?
    private var pantryConfiguration: PantryConfiguration?
    let usesLivePantry: Bool
    private(set) var privatePantryGeneration = UUID()
    private var receiptAliasPersona: UUID?
    private var receiptDraftOwner: UUID?
    private var livePantryScope: (@MainActor () -> Bool)?
    @Published private(set) var retiredPantryOrigins: Set<UUID> = []
    @Published private var retiredPantryReceipt: InventoryErasureReceipt?
    var pantryRestartAvailable: Bool {
        usesLivePantry && retiredPantryReceipt != nil && pantryConfiguration?.authorize() == true
    }
    private var pantryReaderGeneration = UUID()
    @Published private var pantryOriginReadable = false
    @Published private var pantrySetupIsStaging = false
    private var pantryReaderMapping: PantryLegacyMigration.Plan? {
        didSet { recentPurchaseCache = nil }
    }
    private var recentPurchaseCache: [PantryRecentPurchase]?
    private var pantryPackSelectionPort: PantryPackSelectionCommitPort?
    private var pendingPantry: PantryPickupPendingStore.Entry?
    private var validatingRecoveryOperationID: UUID?
    var hasPendingPantrySave: Bool { pendingPantry != nil }
    func isValidatingRecoverySave(_ operationID: UUID) -> Bool { validatingRecoveryOperationID == operationID }
    private var opening = false
    private var readingPantryStock = false
    private var pantryStockReadWaiters: [CheckedContinuation<Void, Never>] = []
    private var storeRevisions: [UUID: Int64] = [:]
    private weak var cookLedger: LedgerModel?
    private struct Pending {
        let value: PickupJourney
        let payload: Data
        let requiredRevisions: [UUID: Int64]
        let selectsPickup: Bool
        let recoveryOperationID: UUID?
        let authorize: (@MainActor () -> Bool)?
    }
    private var pending: Pending?
    // Ephemeral review receipts allow an exact double tap to succeed without another write.
    var appliedStockReviewRevisions: [UUID: Int64] = [:]
    init(store: ComparisonStore? = nil, databaseURL: URL? = nil, clock: @escaping () -> Date = Date.init,
         launchArguments: [String] = ProcessInfo.processInfo.arguments, mutationGate: PantryMutationGate? = nil,
         pantry: PantryConfiguration? = nil, usesLivePantry: Bool = false) {
        self.store = store; self.databaseURL = databaseURL; self.clock = clock; self.launchArguments = launchArguments
        self.mutationGate = pantry?.gate ?? mutationGate
        pantryConfiguration = pantry
        self.usesLivePantry = usesLivePantry
        observePrivatePantryErasure(self)
    }
    func observePrivatePantryErasure(_ observer: any PantryErasureObserver) {
        mutationGate?.observeErasure(observer)
    }
    func invalidatePantryPresentation(origin: UUID, initiatedHere: Bool) {
        if sourceWorkspaceID == origin { invalidatePantryAfterErasure() }
    }
    func pantryCleanupFinished(origin: UUID, initiatedHere: Bool) async {
        guard sourceWorkspaceID == origin, pantryConfiguration?.authorize() == true, !ready else { return }
        await load()
    }
    var sourceWorkspaceID: UUID? { store?.workspaceID }

    func sourceHeads(for journeyIDs: Set<UUID>) -> [UUID: Int64] {
        storeRevisions.filter { journeyIDs.contains($0.key) }
    }
    /// Records must be able to complete a durable erasure after ordinary reads
    /// of the retired origin have been fenced by SQLite.
    var pantryErasureStores: (inventory: ComparisonStore, configuration: PantryConfiguration)? {
        guard let configuration = pantryConfiguration, let store, configuration.erasureAuthorization(),
              configuration.pendingStore.inventoryWorkspaceID == store.workspaceID,
              configuration.pendingStore.ledgerWorkspaceID == configuration.ledger.workspaceID else { return nil }
        return (store, configuration)
    }

    var pantryRouteAvailable: Bool {
        pantryOriginReadable && pantryConfiguration?.authorize() == true
    }

    var pantrySetupAvailable: Bool {
        guard (ready || pantrySetupIsStaging), !saving, !hasPendingSave, let configuration = pantryConfiguration,
              configuration.authorize(), store?.workspaceID == configuration.pendingStore.inventoryWorkspaceID else { return false }
        guard let ledger = cookLedger else { return !usesLivePantry }
        return ledger.ready && !ledger.saving && !ledger.hasPendingSave && !ledger.hasPendingLedgerDeletion &&
            !ledger.hasPendingPantryProjection && ledger.sourceWorkspaceID == configuration.ledger.workspaceID
    }

    func makePantrySetupCoordinator(authorize: @escaping @MainActor () -> Bool) throws -> PantryMigrationCoordinator {
        guard pantrySetupAvailable, authorize(), let store, let configuration = pantryConfiguration else {
            throw PantryMigrationCoordinator.Failure.unauthorized
        }
        return PantryMigrationCoordinator(store: store, ledger: configuration.ledger, gate: configuration.gate,
            authorize: { [weak self] in authorize() && configuration.authorize() && self?.pantrySetupAvailable == true }, clock: clock,
            stagingChanged: { [weak self] staging in self?.setPantryStaging(staging) })
    }

    /// Every window shares the paired-store gate. Each foreground adult session
    /// gets a distinct authority, even when it reopens the same physical stores.
    func bindPrivatePantry(ledger: LedgerModel, receiptAliasPersona: UUID? = nil, receiptDraftOwner: UUID? = nil, privateDinnerActorID: UUID? = nil, authorize: @escaping @MainActor () -> Bool) async throws {
        guard usesLivePantry, let gate = mutationGate, authorize(),
              let ledgerStore = ledger.pantryBackingStore(gate: gate) else { throw PickupModelError.missing }
        cookLedger = ledger
        let location = try persistenceLocation(), locator = PantryOriginLocator(base: location.databaseURL)
        if store == nil {
            try locator.checkBase()
            store = try openStore(location, inventoryEnabled: true)
        }
        guard let initial = store else { throw PickupModelError.missing }
        let resolved = try await locator.resolve(from: initial, previous: retiredPantryOrigins)
        guard authorize(), ledger.pantryBackingStore(gate: gate) === ledgerStore else { throw PickupModelError.missing }
        if let configuration = pantryConfiguration, configuration.erasureAuthorization(), configuration.ledger === ledgerStore,
           configuration.pendingStore.inventoryWorkspaceID == resolved.store.workspaceID, self.receiptAliasPersona == receiptAliasPersona,
           self.receiptDraftOwner == receiptDraftOwner, configuration.privateDinnerActorID == privateDinnerActorID { return }
        guard store === initial || store?.workspaceID == resolved.store.workspaceID else { throw PickupModelError.missing }
        let originChanged = initial.workspaceID != resolved.store.workspaceID
        suspendPrivatePantry()
        if originChanged { pantryIsActive = false; selectedID = nil; appliedStockReviewRevisions = [:] }
        store = resolved.store; retiredPantryOrigins = resolved.retired
        self.receiptAliasPersona = receiptAliasPersona
        self.receiptDraftOwner = receiptDraftOwner
        livePantryScope = authorize
        let directory = location.databaseURL.deletingLastPathComponent().appendingPathComponent("PantryPending", isDirectory: true)
        let journal = try PantryPickupPendingStore(directory: directory, inventoryWorkspaceID: resolved.store.workspaceID, ledgerWorkspaceID: ledgerStore.workspaceID)
        let generation = privatePantryGeneration, origin = resolved.store.workspaceID
        let authority: () -> Bool = { [weak self, weak ledger] in
            self?.privatePantryGeneration == generation && self?.sourceWorkspaceID == origin &&
                authorize() && ledger?.pantryBackingStore(gate: gate) === ledgerStore
        }
        installPrivatePantry(ledger: ledgerStore, journal: journal, gate: gate, privateDinnerActorID: privateDinnerActorID, authority: authority)
    }

    /// A fresh start is a separate user action. Prior origins remain permanently
    /// retired, including when their IDs occur only in imported historical lineage.
    func restartRetiredPantry(authorize: @escaping @MainActor () -> Bool) async throws {
        guard pantryRestartAvailable, authorize(), let receipt = retiredPantryReceipt, let store,
              let configuration = pantryConfiguration, let scope = livePantryScope, let ledger = cookLedger else {
            throw PickupModelError.missing
        }
        let gate = configuration.gate
        do {
            let lease = try gate.beginExclusiveWrite(); defer { gate.endExclusiveWrite(lease) }
            guard try await store.inventoryOriginRetirement() == receipt, configuration.authorize(), authorize() else {
                throw PickupModelError.missing
            }
            let locator = PantryOriginLocator(base: try persistenceLocation().databaseURL)
            _ = try await locator.start(after: receipt, previous: retiredPantryOrigins,
                authorize: { configuration.authorize() && authorize() })
        }
        try await bindPrivatePantry(ledger: ledger, receiptAliasPersona: receiptAliasPersona, receiptDraftOwner: receiptDraftOwner, privateDinnerActorID: configuration.privateDinnerActorID, authorize: scope)
        guard sourceWorkspaceID != receipt.workspaceID else { throw PickupModelError.missing }
        await load()
        guard ready else { throw PickupModelError.missing }
    }

    private func installPrivatePantry(ledger: LedgerStore, journal: PantryPickupPendingStore, gate: PantryMutationGate, privateDinnerActorID: UUID?, authority: @escaping () -> Bool) {
        let reader = pantryReaderGeneration
        let directory = journal.fileURL.deletingLastPathComponent().appendingPathComponent("PrivacyErasure", isDirectory: true)
        pantryConfiguration = PantryConfiguration(ledger: ledger, pendingStore: journal, gate: gate, authorize: { [weak self] in
            self?.pantryReaderGeneration == reader && authority() &&
                !PantryErasureCoordinator.hasPendingCleanup(in: directory, originID: journal.inventoryWorkspaceID)
        }, erasureAuthorization: authority, privateDinnerActorID: privateDinnerActorID)
    }

    /// Called after the erasure receipt, before the exclusive cleanup lease ends.
    /// The cleanup authority stays valid while all earlier food editors expire.
    func invalidatePantryAfterErasure() {
        guard let configuration = pantryConfiguration else { return }
        arrivalDrafts = ArrivalDrafts()
        pantryReaderGeneration = UUID()
        if usesLivePantry {
            installPrivatePantry(ledger: configuration.ledger, journal: configuration.pendingStore, gate: configuration.gate, privateDinnerActorID: configuration.privateDinnerActorID,
                                authority: configuration.erasureAuthorization)
        }
        cookLedger?.suspendPrivatePantryBinding()
        pantryPackSelectionPort = nil
        pending = nil; pendingPantry = nil; hasPendingSave = false
        ready = false; journeys = []; selectedID = nil; storeRevisions = [:]
        pantryReaderMapping = nil; pantrySnapshot = nil; pantryReadIsCurrent = false; pantryOriginReadable = false
    }

    private func setPantryStaging(_ staging: Bool) {
        pantrySetupIsStaging = staging
        if staging {
            ready = false; journeys = []; storeRevisions = [:]; pantryReaderMapping = nil
            pantrySnapshot = nil; pantryReadIsCurrent = false
        }
    }

    func suspendPrivatePantry() {
        arrivalDrafts = ArrivalDrafts()
        guard usesLivePantry, pantryConfiguration != nil else { return }
        privatePantryGeneration = UUID()
        receiptAliasPersona = nil; receiptDraftOwner = nil; livePantryScope = nil; retiredPantryReceipt = nil
        pantryOriginReadable = false; pantrySetupIsStaging = false
        pantryConfiguration = nil
        cookLedger?.suspendPrivatePantryBinding()
        pantryPackSelectionPort = nil
        if pendingPantry != nil { pending = nil; pendingPantry = nil; hasPendingSave = false }
        ready = false; journeys = []; pantrySnapshot = nil; pantryReaderMapping = nil
        pantryReadIsCurrent = false; storeRevisions = [:]
    }

    private func bindLiveLedgerRecovery(_ configuration: PantryConfiguration) async throws {
        guard usesLivePantry, let ledger = cookLedger else { return }
        let port = try pantryIsActive ? makePantryPackSelectionPort() : nil
        try await ledger.bindPrivatePantryRecovery(port, authorize: { [weak self] in
            configuration.authorize() && self?.pantrySetupIsStaging == false
        }, allowLedgerErasure: { [weak self] in
            guard let self, !self.hasPendingSave, !self.saving, !self.pantrySetupIsStaging,
                  configuration.authorize(), try configuration.pendingStore.read() == nil else { return false }
            return try port?.readPending() == nil
        })
    }

    var pantryRecoveryAvailable: Bool {
        pantryIsActive && ready && pantryConfiguration?.authorize() == true && store != nil
    }
    /// Records uses the same canonical store, journal and mutation gate as food edits.
    /// Authorization is bound to both physical origins for the complete capture.
    func capturePantryArchive(worker: PantryArchiveWorker,
                             authorize: @escaping RecordsToolsModel.Authorization) async throws -> PantryArchiveHandle {
        guard pantryRecoveryAvailable, authorize(), let configuration = pantryConfiguration,
              let store else { throw ArchiveError.unavailable }
        let origin = store.workspaceID, ledgerOrigin = configuration.ledger.workspaceID
        let capture = PantryArchiveCapture(inventory: store, ledger: configuration.ledger,
            pending: configuration.pendingStore, gate: configuration.gate, authorize: { [weak self] inventoryID, ledgerID in
                guard let self else { return false }
                return authorize() && configuration.authorize() && self.sourceWorkspaceID == origin &&
                    inventoryID == origin && ledgerID == ledgerOrigin && configuration.ledger.workspaceID == ledgerOrigin
            })
        let result = try await capture.captureHandle(worker: worker, at: clock())
        guard authorize(), configuration.authorize(), sourceWorkspaceID == origin,
              configuration.ledger.workspaceID == ledgerOrigin else { throw ArchiveError.unavailable }
        return result
    }
    func validatePantryArchive(_ handle: PantryArchiveHandle, worker: PantryArchiveWorker,
                               authorize: @escaping RecordsToolsModel.Authorization) async throws {
        guard pantryRecoveryAvailable, authorize(), let store, let configuration = pantryConfiguration else {
            throw ArchiveError.unavailable
        }
        try await PantryArchivePrivacyValidator.validate(handle, worker: worker, inventory: store,
            ledger: configuration.ledger, gate: configuration.gate, retiredOrigins: retiredPantryOrigins, authorize: { [weak self] in
                authorize() && configuration.authorize() && self?.sourceWorkspaceID == store.workspaceID
            })
    }
    var recoveryLedger: LedgerModel? { cookLedger }
    func saveRecoveryCandidate(_ value: PickupJourney, operationID: UUID,
                               reviewedPantry: PantryWriteReview? = nil,
                               authorize: @escaping @MainActor () -> Bool) async -> Bool {
        await save(value, selecting: false, recoveryOperationID: operationID, authorize: authorize,
            reviewedPantry: reviewedPantry)
    }
    /// Read-only original candidate for an authorized recovery screen. Returning
    /// it never stages/rebases a command or grants permission to apply it.
    func pendingRecoveryCandidate(operationID: UUID) -> PickupJourney? {
        guard ready, pantryConfiguration?.authorize() != false,
              let pending, pending.recoveryOperationID == operationID else { return nil }
        return pending.value
    }
    func retryRecoveryCandidate(operationID: UUID, authorize: (@MainActor () -> Bool)? = nil,
                                matches: (PickupJourney) -> Bool) async -> Bool {
        guard let pending, pending.recoveryOperationID == operationID, matches(pending.value) else { return false }
        if let authorize {
            self.pending = Pending(value: pending.value, payload: pending.payload, requiredRevisions: pending.requiredRevisions,
                selectsPickup: pending.selectsPickup, recoveryOperationID: operationID, authorize: authorize)
        }
        return await retrySave()
    }
    var journey: PickupJourney? { journeys.first { $0.id == selectedID } }
    var cookJourney: PickupJourney? {
        guard let journey else { return nil }
        guard journey.ledgerSourceRevisionID != nil, let cookLedger else { return journey }
        guard cookLedger.ready, !cookLedger.saving, !cookLedger.hasPendingSave else { return nil }
        guard let shop = cookLedger.workspace.shops.first(where: { $0.id == journey.id }) else { return journey }
        return journey.withCurrentMealDates(from: shop)
    }
    func bindCookLedger(_ ledger: LedgerModel) {
        cookLedger = ledger
    }
    var cookLedgerRevisions: AnyPublisher<Int64, Never> {
        cookLedger?.$revision.removeDuplicates().dropFirst().eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()
    }
    var reminderJourneys: [PickupJourney] {
        let previousTrips = Set(journeys.compactMap(\.originShopID))
        return journeys.filter { !previousTrips.contains($0.id) }
    }
    func resumableJourney(for shopID: UUID?) -> PickupJourney? {
        let target = shopID ?? selectedID
        return reminderJourneys.first { $0.id == target && $0.closedAt == nil }
    }
    var currentDinnerActorID: UUID? {
        guard let config = pantryConfiguration, config.authorize() else { return nil }
        return config.privateDinnerActorID
    }

    func dinnerAuthorizedPacks(_ selections: [LedgerPackSelection], ledger: LedgerModel, shop: ShoppingLedger) -> [LedgerPackSelection] {
        guard let id = ledger.sourceWorkspaceID else { return [] }
        return ledger.workspace.dinnerAuthorizedPacks(in: selections, shop: shop, workspaceID: id,
            originID: sourceWorkspaceID, actorID: currentDinnerActorID?.uuidString)
    }

    var hasCurrentBasketStockBasis: Bool {
        guard let value = journey else { return true }
        if pantryIsActive {
            // An actual placed order remains an immutable historical fact.
            if value.basket?.phase == .reportedPlaced { return true }
            guard pantryConfiguration?.authorize() == true, pantryReadIsCurrent else { return false }
            let cookedOmissions = value.cookPurchaseOmissions
            if value.ledgerPackSelections.isEmpty && cookedOmissions.isEmpty { return true }
            guard let ledger = cookLedger, ledger.ready, !ledger.saving, !ledger.hasPendingSave,
                  let workspaceID = ledger.sourceWorkspaceID,
                  let shop = ledger.workspace.shops.first(where: { $0.id == value.id }),
                  let context = try? canonicalPackContext(for: value.id) else { return false }
            let authorized = dinnerAuthorizedPacks(value.ledgerPackSelections, ledger: ledger, shop: shop)
            guard authorized == value.ledgerPackSelections else { return false }
            if !cookedOmissions.isEmpty {
                guard value.ledgerSourceRevisionID == shop.revisionID,
                      let review = try? LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: ledger.revision, previous: value,
                          packSelections: dinnerAuthorizedPacks(ledger.workspace.packSelections, ledger: ledger, shop: shop),
                          workspaceID: workspaceID, pickupWorkspaceID: sourceWorkspaceID, bindings: ledger.workspace.dinnerPlanning.portionBindings,
                          pantryContext: context, pantryIsActive: true, dinnerWorkspace: ledger.workspace, dinnerActorID: currentDinnerActorID),
                      cookedOmissions.isDisjoint(with: review.lines.map(\.id)) else { return false }
            }
            if authorized.isEmpty { return true }
            return PantryPackStockReview.basketBasisIsCurrent(value, shop: shop, workspaceID: workspaceID,
                bindings: ledger.workspace.dinnerPlanning.portionBindings, context: context)
        }
        if value.basket?.phase != .reportedPlaced && !value.cookPurchaseOmissions.isEmpty { return false }
        return LedgerPackStockReview.basketBasisIsCurrent(value, pickupWorkspaceID: sourceWorkspaceID)
    }
    func confirmedPackStock(shop: ShoppingLedger, lineID: UUID, bindings: [DinnerPortionBinding]) throws -> Quantity? {
        guard ready, !saving, !hasPendingSave else { throw LedgerPackError.staleSource }
        let requirement = try LedgerPackRequirement.review(shop: shop, lineID: lineID, bindings: bindings)
        if pantryIsActive {
            guard let context = try pantryReviewContext() else { throw LedgerPackError.staleSource }
            guard context.mapping.sourceHeads.contains(where: { $0.id == shop.id }) else { return nil }
            return try PantryPackStockReview.evidence(shop: shop, lineID: lineID, requirement: requirement,
                bindings: bindings, context: context).confirmedQuantity(for: requirement)
        }
        return try LedgerPackStockReview.evidence(shop: shop, lineID: lineID, requirement: requirement,
            journey: journeys.first { $0.id == shop.id }, pickupWorkspaceID: sourceWorkspaceID,
            bindings: bindings)?.confirmedQuantity(for: requirement)
    }
    func isPackSelectionCurrent(_ selection: LedgerPackSelection, shop: ShoppingLedger,
                                workspaceID: UUID, bindings: [DinnerPortionBinding]) -> Bool {
        guard ready, !saving, !hasPendingSave else { return false }
        if selection.isNoPurchase, let ledger = cookLedger,
           dinnerAuthorizedPacks([selection], ledger: ledger, shop: shop).isEmpty { return false }
        do {
            if pantryIsActive, selection.isGrossOnlyPurchase {
                guard try pantryReviewContext() != nil else { return false }
                return try selection.isCurrent(in: shop, workspaceID: workspaceID, bindings: bindings)
            }
            let context = try canonicalPackContext(for: shop.id)
            let evidence = try context.map { try PantryPackStockReview.currentEvidence(for: selection, shop: shop, bindings: bindings, context: $0) }
            return try LedgerPackStockReview.isCurrent(selection, shop: shop, workspaceID: workspaceID,
                journey: journeys.first { $0.id == shop.id }, pickupWorkspaceID: sourceWorkspaceID,
                bindings: bindings, currentCanonicalEvidence: evidence, pantryIsActive: pantryIsActive)
        } catch { return false }
    }
    var result: CheckoutResult? {
        guard hasCurrentBasketStockBasis, let value = journey, let basket = value.basket,
              basket.amendments.isEmpty else { return nil }
        if basket.phase == .frozen, let snapshot = frozenSnapshot, let frozen = value.frozenQuotes[snapshot.id] {
            return try? CheckoutEngine.evaluate(frozen, cap: value.frozenCaps?[snapshot.id.uuidString])
        }
        guard let quote = value.quote, value.quotedRevisionID == basket.current.id else { return nil }
        return try? CheckoutEngine.evaluate(quote, cap: value.cap, currency: value.currency)
    }
    var allocation: StockAllocationResult? {
        guard let value = journey else { return nil }
        if pantryIsActive {
            return try? liveStockProjection(for: value.id)?.legacyAllocation()
        }
        return try? value.carryoverAllocation(at: clock())
    }
    func liveStockProjection(for journeyID: UUID) throws -> PantryLiveStockProjection? {
        guard let snapshot = pantrySnapshot else { return nil }
        guard pantryConfiguration?.authorize() == true, pantryReadIsCurrent,
              let mapping = pantryReaderMapping else { throw PickupModelError.missing }
        return try PantryLiveStockProjection.build(snapshot: snapshot, mapping: mapping, journeyID: journeyID, at: clock())
    }
    func canonicalPackContext(for journeyID: UUID) throws -> PantryPackStockReview.Context? {
        guard let context = try pantryReviewContext() else { return nil }
        guard journeys.contains(where: { $0.id == journeyID }) else { throw PickupModelError.missing }
        return context
    }
    func pantryReviewContext(forRecoveryOperationID operationID: UUID? = nil) throws -> PantryPackStockReview.Context? {
        guard pantryIsActive else { return nil }
        let validatingRecovery = operationID.map(isValidatingRecoverySave) ?? false
        guard ready, pantryConfiguration?.authorize() == true, pantryReadIsCurrent,
              validatingRecovery || (!saving && !hasPendingSave), let snapshot = pantrySnapshot,
              let mapping = pantryReaderMapping else {
            throw PickupModelError.missing
        }
        return .init(snapshot: snapshot, mapping: mapping, asOf: clock())
    }
    func quickGroceryPantryContext(ledgerWorkspaceID: UUID) throws -> PantryPackStockReview.Context? {
        guard pantryConfiguration?.ledger.workspaceID == ledgerWorkspaceID else { return nil }
        return try pantryReviewContext()
    }

    func groceryStockGeneration(ledgerWorkspaceID: UUID) -> UUID? {
        guard ready, pantryIsActive, !hasPendingSave, !saving,
              let configuration = pantryConfiguration, configuration.ledger.workspaceID == ledgerWorkspaceID,
              configuration.authorize() else { return nil }
        return privatePantryGeneration
    }

    /// Inspect physical stock without restoring pending changes, selecting a pickup or rebinding the ledger.
    func groceryStock(ledgerWorkspaceID: UUID, generation: UUID) async throws -> PantryLiveStockProjection {
        guard groceryStockGeneration(ledgerWorkspaceID: ledgerWorkspaceID) == generation,
              let configuration = pantryConfiguration, let store else { throw PickupModelError.missing }
        let current = try await pantryPort(configuration: configuration, store: store).loadCurrent(waitForShelf: true)
        guard !Task.isCancelled, groceryStockGeneration(ledgerWorkspaceID: ledgerWorkspaceID) == generation,
              current.inventory.state.workspaceID == sourceWorkspaceID else { throw PickupModelError.missing }
        let now = clock()
        let mapping = try PantryLegacyMigration.map(originID: current.inventory.state.workspaceID,
            heads: current.sources, ledger: .unavailable, at: now)
        return try PantryLiveStockProjection.buildGlobal(snapshot: current.inventory, mapping: mapping, at: now)
    }

    func quickGroceryAliases(merchant: String, language: String, origin: UUID) async throws -> [InventoryReceiptAlias] {
        guard !merchant.isEmpty, let persona = receiptAliasPersona, let configuration = pantryConfiguration,
              configuration.authorize(), let store, store.workspaceID == origin else { return [] }
        let generation = privatePantryGeneration
        let aliases = try await store.receiptAliases(personaID: persona, merchant: merchant, language: language)
        guard generation == privatePantryGeneration, configuration.authorize(), receiptAliasPersona == persona,
              sourceWorkspaceID == origin else { return [] }
        return aliases
    }

    func makePantryPackSelectionPort() throws -> PantryPackSelectionCommitPort {
        guard pantryIsActive, let configuration = pantryConfiguration, configuration.authorize(), let store,
              store.workspaceID == configuration.pendingStore.inventoryWorkspaceID else { throw PickupModelError.missing }
        if let pantryPackSelectionPort { return pantryPackSelectionPort }
        if let port = configuration.packSelectionPort {
            guard port.inventoryWorkspaceID == store.workspaceID, port.ledgerWorkspaceID == configuration.ledger.workspaceID,
                  port.matchesGate(configuration.gate) else { throw PickupModelError.missing }
            pantryPackSelectionPort = port
            return port
        }
        let pending = try PantryPackSelectionPendingStore(directory: configuration.pendingStore.fileURL.deletingLastPathComponent(),
            inventoryWorkspaceID: store.workspaceID, ledgerWorkspaceID: configuration.ledger.workspaceID)
        let port = PantryPackSelectionCommitPort(store: store, ledger: configuration.ledger, pendingStore: pending,
            gate: configuration.gate, authorize: { _, _ in configuration.authorize() },
            authorizeAction: { _ in false }, clock: clock)
        pantryPackSelectionPort = port
        return port
    }
    private func recentPurchases(for state: InventoryState) -> [PantryRecentPurchase] {
        guard ready, pantryIsActive, pantryReadIsCurrent, !saving, !hasPendingSave, pantryConfiguration?.authorize() == true,
              let snapshot = pantrySnapshot, snapshot.state == state, let mapping = pantryReaderMapping else { return [] }
        let candidates: [PantryRecentPurchase]
        if let cached = recentPurchaseCache {
            candidates = cached
        } else {
            candidates = PantryLiveStockProjection.recentPurchases(snapshot: snapshot, mapping: mapping, journeys: journeys)
            recentPurchaseCache = candidates
        }
        let now = clock()
        return candidates.filter { $0.receivedAt <= now && $0.confirmedAt <= now }
    }

    /// All private pantry entry points use this factory so an independent count
    /// updates the pickup/cook read basis after the repository releases its lease.
    func makePantryModel() -> PantryModel? {
        guard let configuration = pantryConfiguration, let store, configuration.authorize(),
              !hasPendingSave, !saving, pantrySnapshot != nil else { return nil }
        do {
            guard configuration.pendingStore.inventoryWorkspaceID == store.workspaceID else { throw PickupModelError.missing }
            let defaultPending = try configuration.pendingStore.makeFoodPendingStore()
            let pending = configuration.foodPendingStore ?? defaultPending
            guard pending.inventoryWorkspaceID == store.workspaceID,
                  pending.fileURL == defaultPending.fileURL else { throw PickupModelError.missing }
            return PantryModel(repository: PantryRepository(store: store, mutationGate: configuration.gate,
                pendingStore: pending, aliasPersonaID: receiptAliasPersona,
                receiptDraftStore: PantryDigestStore.shared.receiptDrafts, receiptDraftOwner: receiptDraftOwner,
                authorize: configuration.authorize), clock: clock,
                receiptTrips: { [weak self] state in
                    guard let self, self.ready, self.pantryIsActive, self.pantryReadIsCurrent, !self.saving,
                          !self.hasPendingSave, self.pantryConfiguration?.authorize() == true, self.pantrySnapshot?.state == state else { return [] }
                    return self.journeys.compactMap(ReceiptTripPlan.init(journey:)).sorted { $0.date > $1.date }
                },
                recentPurchases: { [weak self] state in self?.recentPurchases(for: state) ?? [] },
                willMutateOrRecover: { [weak self] in self?.pantryReadIsCurrent = false }, didSave: { [weak self] in
                    _ = await self?.refreshPantryStock()
                })
        } catch {
            self.error = pTr("Could not open saved pickups. Retry; existing records have not been replaced.")
            return nil
        }
    }

    func cookCompletionPort(ledger: LedgerModel, authorize: @escaping @MainActor () -> Bool) throws -> PantryCookPort {
        guard let store, let configuration = pantryConfiguration, pantryIsActive, ready, !saving, !hasPendingSave,
              ledger.pantryBackingStore(gate: configuration.gate) === configuration.ledger, configuration.authorize(), authorize() else {
            throw PantryCookPort.Failure.unavailable
        }
        return PantryCookPort(store: store, ledger: configuration.ledger, gate: configuration.gate, authorize: { [weak self, weak ledger] in
            guard let self, let ledger else { return false }
            return configuration.authorize() && authorize() && !self.saving && !self.hasPendingSave &&
                !ledger.saving && !ledger.hasPendingSave && ledger.pantryBackingStore(gate: configuration.gate) === configuration.ledger
        }, clock: clock)
    }
    /// Unlike load(), refreshes an already-ready model. It never replaces a
    /// pending submission, acknowledges it, or copies its old authorization.
    @discardableResult func refreshPantryStock(waitForShelf: Bool = false) async -> Bool {
        guard let configuration = pantryConfiguration, let store else { return false }
        let generation = privatePantryGeneration
        // Saving preferences can reopen Tonight before its first stock read has finished.
        // Let that read finish before starting a fresh one for the updated preferences.
        while waitForShelf && readingPantryStock {
            await withCheckedContinuation { pantryStockReadWaiters.append($0) }
        }
        guard generation == privatePantryGeneration, !waitForShelf || !Task.isCancelled else { return false }
        pantryReadIsCurrent = false
        guard !saving, !opening else { return false }
        readingPantryStock = true
        saving = true
        defer {
            readingPantryStock = false
            saving = false
            let waiters = pantryStockReadWaiters
            pantryStockReadWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }
        do {
            let current = try await pantryPort(configuration: configuration, store: store).loadCurrent(waitForShelf: waitForShelf)
            let (mapping, decoded) = try PantryLegacyMigration.mapWithJourneys(originID: current.inventory.state.workspaceID,
                heads: current.sources, ledger: .unavailable, at: clock())
            guard generation == privatePantryGeneration, configuration.authorize() else { throw PickupModelError.missing }
            journeys = decoded.sorted { $0.savedAt == $1.savedAt ? $0.id.uuidString < $1.id.uuidString : $0.savedAt > $1.savedAt }
            storeRevisions = Dictionary(uniqueKeysWithValues: current.sources.map { ($0.id, $0.revision) })
            pantryReaderMapping = mapping; pantrySnapshot = current.inventory; pantryReadIsCurrent = true; pantryIsActive = true; pantrySetupIsStaging = false; pantryOriginReadable = true
            try await bindLiveLedgerRecovery(configuration)
            guard generation == privatePantryGeneration, configuration.authorize() else { throw PickupModelError.missing }
            if !journeys.contains(where: { $0.id == selectedID }) { selectedID = journeys.first?.id }
            ready = true
            if !hasPendingSave { error = nil }
            return true
        } catch {
            guard generation == privatePantryGeneration else { return false }
            if !configuration.authorize() {
                journeys = []; storeRevisions = [:]; pantrySnapshot = nil; pantryReaderMapping = nil
                pending = nil; pendingPantry = nil; hasPendingSave = false; ready = false
            }
            self.error = pTr("Could not open saved pickups. Retry; existing records have not been replaced.")
            return false
        }
    }
    var stockAllocation: StockAllocationResult? { allocation }
    var stockReviewDate: Date { clock() }
    private func persistenceLocation() throws -> PickupPersistenceLocation {
        try PickupPersistenceLocation.resolve(databaseURL: databaseURL, arguments: launchArguments) {
            try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        }
    }
    private func openStore(_ location: PickupPersistenceLocation, inventoryEnabled: Bool) throws -> ComparisonStore {
        let directory = location.databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: directory.path)
        #endif
        if location.resetTestDatabase {
            for suffix in ["", "-wal", "-shm"] {
                let file = URL(fileURLWithPath: location.databaseURL.path + suffix)
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            }
        }
        return try ComparisonStore(url: location.databaseURL, inventoryEnabled: inventoryEnabled)
    }
    func load() async {
        guard !ready, !opening, !usesLivePantry || pantryConfiguration != nil else { return }
        opening = true; defer { opening = false }
        do {
            if let configuration = pantryConfiguration, !configuration.authorize() { throw PickupModelError.missing }
            if store == nil {
                store = try openStore(persistenceLocation(), inventoryEnabled: pantryConfiguration != nil)
            }
            guard let store else { throw PickupModelError.missing }
            if let configuration = pantryConfiguration {
                if let retirement = try await store.inventoryOriginRetirement() {
                    guard configuration.authorize(), retirement.workspaceID == store.workspaceID, retirement.scope == .origin else {
                        throw PickupModelError.missing
                    }
                    retiredPantryReceipt = retirement
                    pantryOriginReadable = false
                    if usesLivePantry, let ledger = cookLedger {
                        // Retirement is permanent for the pickup store. Independent ledger
                        // edits may resume after all receipt-bound cleanup has finished.
                        try await ledger.bindPrivatePantryRecovery(nil, authorize: configuration.authorize,
                            allowLedgerErasure: { configuration.authorize() })
                    }
                    throw PickupModelError.missing
                }
                let staging = try await store.inventoryPendingMigration() != nil
                guard configuration.authorize() else { throw PickupModelError.missing }
                setPantryStaging(staging)
                if staging { pantryOriginReadable = true; return }
            }
            let configuration = pantryConfiguration
            var active = false
            if let configuration {
                guard configuration.authorize(), configuration.pendingStore.inventoryWorkspaceID == store.workspaceID,
                      configuration.pendingStore.ledgerWorkspaceID == configuration.ledger.workspaceID else { throw PickupModelError.missing }
                active = try await store.inventoryState().active
                guard configuration.authorize() else { throw PickupModelError.missing }
            }
            var decoded: [PickupJourney] = []
            var revisions: [UUID: Int64] = [:]
            if !active {
                let records = try await store.list()
                decoded = try records.map { record in
                    let value = try JSONDecoder().decode(PickupJourney.self, from: record.payload)
                    guard value.feedback == nil || value.eligibleForFeedback, value.version == 1, value.id == record.id else { throw PickupModelError.unsupported }
                    try Self.validate(value)
                    return value
                }
                revisions = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.revision) })
                // Cutover can finish in another window while the legacy read is suspended.
                if let configuration {
                    active = try await store.inventoryState().active
                    guard configuration.authorize() else { throw PickupModelError.missing }
                }
            }
            if let configuration {
                if active {
                    pantryIsActive = true
                    let current = try await pantryPort(configuration: configuration, store: store).loadCurrent()
                    // This map supplies only stable source/need aliases. Live
                    // quantity, pins and claim status come from canonical state;
                    // unavailable ledger context cannot invent plan authority.
                    let mapped = try PantryLegacyMigration.mapWithJourneys(originID: current.inventory.state.workspaceID,
                        heads: current.sources, ledger: .unavailable, at: clock())
                    pantryReaderMapping = mapped.plan
                    pantrySnapshot = current.inventory
                    pantryReadIsCurrent = true
                    decoded = mapped.journeys
                    revisions = Dictionary(uniqueKeysWithValues: current.sources.map { ($0.id, $0.revision) })
                }
                try await bindLiveLedgerRecovery(configuration)
                if let entry = try configuration.pendingStore.read() {
                    try restorePantryPending(entry)
                }
                guard configuration.authorize() else { throw PickupModelError.missing }
            }
            storeRevisions = revisions
            journeys = decoded
            if !decoded.contains(where: { $0.id == selectedID }) { selectedID = decoded.first?.id }
            pantryOriginReadable = pantryConfiguration != nil
            ready = true
            error = pendingPantry == nil ? nil : pantryText("A saved change is waiting for recovery. Retry it or review its saved status.")
        } catch {
            if pantryConfiguration != nil { journeys = []; pantrySnapshot = nil; pantryReaderMapping = nil; pantryReadIsCurrent = false; storeRevisions = [:] }
            self.error = pTr("Could not open saved pickups. Retry; existing records have not been replaced.")
        }
    }
    /// Shortcuts need a readable store, but never use its archived payloads.
    /// Retain only the version of a fully readable listing. The store checks
    /// retirement and writes through other connections even on a version hit.
    func validatedSurfaceWorkspaceID() async throws -> UUID {
        guard ready, !saving, !hasPendingSave, let store else { throw PickupModelError.missing }
        let update = try await store.listing(ifChangedSince: surfaceListingVersion)
        guard ready, !saving, !hasPendingSave, self.store === store else { throw PickupModelError.missing }
        if let update {
            if let invalid = update.listing.unavailable.first { throw invalid.reason }
            surfaceListingVersion = update.version
        }
        return store.workspaceID
    }

    func archiveSnapshot() async throws -> (workspaceID: UUID, records: [SavedComparison]) {
        if !ready { await load() }
        if pantryRestartAvailable, let store { return (store.workspaceID, []) }
        guard ready, let store else { throw PickupModelError.missing }
        return (store.workspaceID, try await store.list())
    }
    func archiveListing() async throws -> (workspaceID: UUID, listing: ComparisonListing) {
        if store == nil { await load() }
        if pantryRestartAvailable, let store { return (store.workspaceID, .empty) }
        guard let store else { throw PickupModelError.missing }
        return (store.workspaceID, try await store.listing())
    }
    func archiveTombstones() async throws -> [ComparisonTombstone] {
        if store == nil { await load() }
        guard let store else { throw PickupModelError.missing }
        return try await store.tombstones()
    }
    func deleteArchived(id: UUID, expectedRevision: Int64, operationID: UUID) async throws {
        let lease = try mutationGate?.beginWrite()
        defer { if let lease { mutationGate?.endWrite(lease) } }
        if !ready { await load() }
        guard ready, !saving, pending == nil, !usesLivePantry || pantryConfiguration?.authorize() == true, let store else { throw PickupModelError.pending }
        saving = true; defer { saving = false }
        _ = try await store.erase(id: id, expectedRevision: expectedRevision, operationID: operationID, at: clock())
        // Once erasure commits, never leave its content visible even if refreshing
        // another record fails. An exact operation retry returns the same tombstone.
        if let order = journeys.first(where: { $0.id == id })?.pickup?.orderID, arrivalDrafts.orderID == order {
            arrivalDrafts = ArrivalDrafts()
        }
        storeRevisions[id] = nil
        journeys.removeAll { $0.id == id }
        if selectedID == id { selectedID = journeys.first?.id }
        do {
            let records = try await store.list()
            let refreshed = try records.map { record -> PickupJourney in
                let value = try JSONDecoder().decode(PickupJourney.self, from: record.payload)
                guard value.id == record.id else { throw PickupModelError.invalid }
                try Self.validate(value)
                return value
            }
            storeRevisions = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.revision) })
            journeys = refreshed
            if selectedID == nil { selectedID = refreshed.first?.id }
            error = nil
        } catch {
            self.error = pTr("The record was deleted, but remaining records could not be refreshed. Retry opening.")
            ready = false
            throw error
        }
    }
    @discardableResult func start(from lines: [BasketLine], shopID: UUID, context: CheckoutContext, cap: CheckoutCap? = nil, plannedNeeds: [AllocationNeed] = [], ledgerBasis: ShopBasis? = nil,
                                  ledgerSourceRevisionID: UUID? = nil, needDetails: [PickupNeedDetail] = [], ledgerPackSelections: [LedgerPackSelection] = [], mealSource: PickupCheckoutMealSource? = nil,
                                  reviewedLedger: CheckoutLedgerBasis? = nil, reviewedPantryBasis: LedgerCanonicalPackStockEvidence.Basis? = nil,
                                  authorize: (@MainActor () -> Bool)? = nil) async -> Bool {
        if !ready { await load() }
        guard ready, !saving, pending == nil else { return false }
        if journeys.contains(where: { $0.id == shopID }) {
            guard reviewedPantryBasis == nil else { return false }; selectedID = shopID; return true
        }
        do {
            let basket = try BasketPlan(id: shopID, revisionID: UUID(), lines: lines, createdAt: clock())
            var value = PickupJourney(id: shopID, savedAt: clock())
            if ledgerBasis == nil {
                let currencies = try lines.compactMap { try $0.expectedCost.evidenceCurrency() }
                value.standaloneCurrency = context.currency ?? cap?.amount.currency ?? currencies.first ?? .groceryDefault()
            }
            value.basketPriceTerms = .from(context, scope: PickupPricingTerms.scope(cap: cap, basis: ledgerBasis))
            value.basket = basket; value.context = context; value.cap = cap; value.plannedNeeds = plannedNeeds
            value.ledgerBasis = ledgerBasis; value.ledgerSourceRevisionID = ledgerSourceRevisionID; value.needDetails = needDetails
            value.ledgerPackSelections = ledgerPackSelections; value.mealSource = mealSource
            return await save(value, authorize: authorize, reviewedLedger: reviewedLedger, reviewedPantryBasis: reviewedPantryBasis)
        } catch { self.error = pTr("Check the amounts and units. Your saved pickup has not changed."); return false }
    }
    @discardableResult private func save(_ value: PickupJourney, reviewing source: UUID? = nil, selecting: Bool = true,
        recoveryOperationID: UUID? = nil, authorize: (@MainActor () -> Bool)? = nil,
        reviewedLedger: CheckoutLedgerBasis? = nil, reviewedPantry: PantryWriteReview? = nil,
        reviewedPantryBasis: LedgerCanonicalPackStockEvidence.Basis? = nil) async -> Bool {
        let originalAccess = pantryConfiguration?.authorize
        guard (reviewedPantry == nil && reviewedPantryBasis == nil) || pantryIsActive else { return false }
        guard ready, !saving, pending == nil, !usesLivePantry || pantryConfiguration?.authorize() == true,
              evaluateAuthorization(authorize, operationID: recoveryOperationID) else { return false }
        do {
            saving = true
            defer { saving = false }
            let instant = clock()
            var candidate = value; candidate.savedAt = instant
            let previous = journeys.first(where: { $0.id == value.id })
            guard candidate.revision == (previous?.revision ?? 0) else {
                error = pTr("The saved pickup changed or was removed. Reopen its current details before trying again.")
                return false
            }
            if let previous, let quote = previous.quote, let basketRevisionID = previous.quotedRevisionID,
               previous.quote != candidate.quote || previous.cap != candidate.cap || previous.quotedRevisionID != candidate.quotedRevisionID {
                candidate.earlierQuotes.append(EarlierCheckoutQuote(id: previous.revision, basketRevisionID: basketRevisionID,
                                                                    quote: quote, cap: previous.cap))
            }
            try candidate.synchronizeRecoveryOutside(at: instant)
            let increment = candidate.revision.addingReportingOverflow(1)
            guard !increment.overflow else { throw PickupModelError.invalid }
            candidate.revision = increment.partialValue
            try Self.validate(candidate)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            var revisions = [value.id: storeRevisions[value.id] ?? 0]
            if let source {
                guard let revision = storeRevisions[source] else { throw PickupModelError.missing }
                revisions[source] = revision
            }
            if let configuration = pantryConfiguration, let store,
               try await store.inventoryState().active {
                guard configuration.authorize(), evaluateAuthorization(authorize, operationID: recoveryOperationID), let pantrySnapshot else { throw PickupModelError.missing }
                let payload = try encoder.encode(candidate)
                let sourceRevision = storeRevisions[candidate.id] ?? 0
                guard sourceRevision < Int64.max else { throw PickupModelError.invalid }
                let head = PantryLegacyMigration.SourceHead(id: candidate.id,
                    revision: sourceRevision + 1, payload: payload, savedAt: instant)
                let review = try await pantryPort(configuration: configuration, store: store)
                    .prepare(operationID: UUID(), changedHeads: [head], preparedAt: instant)
                guard reviewedLedger?.matches(review.submission.request) ?? true else { throw LedgerCheckoutError.staleSource }
                guard reviewedPantry?.matches(review) ?? true else { throw ComparisonStoreError.staleInventory }
                if let basis = reviewedPantryBasis {
                    let heads = review.sourceRevisions.map {
                        LedgerCanonicalPackStockEvidence.SourceHead(journeyID: $0.key, revision: $0.value)
                    }.sorted { $0.journeyID.uuidString < $1.journeyID.uuidString }
                    guard basis.originID == review.submission.request.originID,
                          basis.inventoryRevision == review.submission.request.inventoryRevision,
                          basis.sourceHeads == heads else { throw ComparisonStoreError.staleInventory }
                }
                guard review.submission.request.inventoryRevision == pantrySnapshot.state.revision,
                      revisions.allSatisfy({ (review.sourceRevisions[$0.key] ?? 0) == $0.value }),
                      configuration.authorize(), evaluateAuthorization(authorize, operationID: recoveryOperationID) else { throw ComparisonStoreError.staleInventory }
                let selection: PantryPickupPendingStore.Selection = selecting ? .select(candidate.id) : .preserve
                let staged = Pending(value: candidate, payload: payload, requiredRevisions: revisions,
                    selectsPickup: selecting, recoveryOperationID: recoveryOperationID, authorize: authorize)
                let entry: PantryPickupPendingStore.Entry
                do {
                    entry = try configuration.pendingStore.save(submission: review.submission, selection: selection,
                        recoveryOperationID: recoveryOperationID, requiresActionAuthorization: authorize != nil)
                } catch {
                    // Atomic bytes may exist even when subsequent protection metadata failed.
                    if let saved = try? configuration.pendingStore.read(), saved.submission == review.submission,
                       saved.selection == selection, saved.recoveryOperationID == recoveryOperationID,
                       saved.requiresActionAuthorization == (authorize != nil) {
                        pending = staged; pendingPantry = saved; hasPendingSave = true
                    }
                    throw error
                }
                pending = staged; pendingPantry = entry; hasPendingSave = true
                saving = false
                return await retryPantrySave()
            }
            let retryAccess: (@MainActor () -> Bool)?
            if usesLivePantry {
                guard originalAccess?() == true else { throw PickupModelError.missing }
                retryAccess = { originalAccess?() == true && authorize?() != false }
            } else { retryAccess = authorize }
            pending = Pending(value: candidate, payload: try encoder.encode(candidate), requiredRevisions: revisions, selectsPickup: selecting,
                recoveryOperationID: recoveryOperationID, authorize: retryAccess)
            hasPendingSave = true
            saving = false
            return await retrySave()
        } catch ComparisonStoreError.staleInventory {
            ready = false; await load()
            error = pantryText("Food or reservations changed. Refresh and review again before saving.")
            return false
        } catch PantryPickupDelta.Failure.portionRecountRequired {
            error = pantryText("The original batch was split or had food discarded. Recount each remaining portion in My Pantry.")
            return false
        } catch PantryPickupDelta.Failure.staleSource {
            ready = false; await load()
            error = pantryText("Food or reservations changed. Refresh and review again before saving.")
            return false
        } catch { self.error = pTr("Could not prepare this change. Your saved pickup has not changed."); return false }
    }
    @discardableResult func retrySave() async -> Bool {
        if pendingPantry != nil { return await retryPantrySave() }
        guard !saving, let pending, let store, !usesLivePantry || pantryConfiguration?.authorize() == true else { return false }
        let lease: UUID?
        do { lease = try mutationGate?.beginWrite() }
        catch {
            self.error = pantryText("Pantry setup is in progress. Retry this change when it finishes.")
            return false
        }
        defer { if let lease { mutationGate?.endWrite(lease) } }
        guard pending.authorize?() != false else {
            if pending.recoveryOperationID == nil {
                discardPending()
                error = pTr("Feedback was not saved. Check your pickup and feedback setting before trying again.")
            } else {
                error = recoveryText("Your access or selection changed. Discard this pending recovery and review it again.")
            }
            return false
        }
        saving = true; defer { saving = false }
        do {
            let saved = try await store.save(id: pending.value.id, title: "Pickup", payload: pending.payload,
                                             savedAt: pending.value.savedAt, requiring: pending.requiredRevisions)
            storeRevisions[saved.id] = saved.revision
            journeys.removeAll { $0.id == pending.value.id }; journeys.insert(pending.value, at: 0)
            if pending.selectsPickup { selectedID = pending.value.id }
            self.pending = nil; hasPendingSave = false; error = nil; return true
        } catch ComparisonStoreError.staleRevision, ComparisonStoreError.erased {
            self.pending = nil; hasPendingSave = false
            await reloadAfterStaleRevision()
            return false
        } catch { self.error = pTr("Not saved. Retry this change before continuing; your last saved pickup is intact."); return false }
    }
    private func confirmSavedRevision(of id: UUID) async -> Bool {
        saving = true
        defer { saving = false }
        do {
            guard let store, let revision = storeRevisions[id],
                  try await store.load(id: id)?.revision == revision else {
                await reloadAfterStaleRevision()
                return false
            }
            error = nil
            return true
        } catch {
            self.error = pTr("Could not open saved pickups. Retry; existing records have not been replaced.")
            return false
        }
    }
    private func reloadAfterStaleRevision() async {
        ready = false
        journeys = []; storeRevisions = [:]
        await load()
        error = pTr("The saved pickup changed or was removed. Reopen its current details before trying again.")
    }
    func discardPending() {
        guard !saving else { return }
        guard pendingPantry == nil else {
            error = pantryText("Review the saved status before discarding this change."); return
        }
        pending = nil; hasPendingSave = false; error = nil
    }
    func recordFeedback(_ feedback: PickupFeedback?, shopID: UUID, revision: Int64,
                        consent: LocalPickupFeedbackConsent) async -> Bool {
        guard let workspaceID = sourceWorkspaceID, var current = journey else { return false }
        let currentConsent = consent.authorization(for: workspaceID)
        let authorized: @MainActor () -> Bool = { [weak self] in
            guard let self, self.sourceWorkspaceID == workspaceID, let selected = self.journey,
                  selected.id == shopID, selected.revision == revision, selected.eligibleForFeedback else { return false }
            return feedback == nil || currentConsent()
        }
        if pendingPantry != nil, let pending, pending.recoveryOperationID == nil,
           pending.value.id == shopID, pending.value.feedback == feedback {
            self.pending = Pending(value: pending.value, payload: pending.payload, requiredRevisions: pending.requiredRevisions,
                selectsPickup: pending.selectsPickup, recoveryOperationID: nil, authorize: authorized)
            return await retrySave()
        }
        current.feedback = feedback
        return await save(current, selecting: false, authorize: authorized)
    }

    /// A dated manual instruction never consumes food. An assisted instruction
    /// must still match the pantry basis that supplied its availability claims.
    @discardableResult func saveReviewedRepair(_ repair: PickupRepair, journeyID: UUID,
        reviewedPantryBasis: LedgerCanonicalPackStockEvidence.Basis? = nil) async -> Bool {
        guard ready, !saving else { return false }
        if hasPendingSave {
            return await retryRecoveryCandidate(operationID: repair.id, matches: {
                $0.id == journeyID && $0.repairs.first(where: { $0.id == repair.id }) == repair
            })
        }
        if pantryIsActive, !(await refreshPantryStock()) { return false }
        guard var value = journey, value.id == journeyID else { return false }
        if let existing = value.repairs.first(where: { $0.id == repair.id }) {
            guard existing == repair else { return false }
            return pantryIsActive ? true : await confirmSavedRevision(of: journeyID)
        }
        do {
            try value.recordRepair(repair)
            return await save(value, selecting: false, recoveryOperationID: repair.id,
                reviewedPantryBasis: reviewedPantryBasis)
        } catch {
            self.error = recoveryText("The meal or food changed. Review the replacement again before saving.")
            return false
        }
    }

    /// Rebind the verified meal source of the same gross draft. Preserve the entire basket and its terms.
    func saveDinnerServingSource(_ review: DinnerServingAllocationReview, ledger: LedgerModel,
                                 authorize: @escaping @MainActor () -> Bool) async throws -> Bool {
        guard authorize(), ledger.ready, !ledger.saving, !ledger.hasPendingSave, !ledger.hasPendingPantryProjection,
              !ledger.hasPendingLedgerDeletion, ledger.sourceWorkspaceID == review.source.ledgerWorkspaceID,
              ledger.shop == review.source.shop, ledger.revision == review.ledgerRevision,
              var value = journeys.first(where: { $0.id == review.source.shop.id }),
              value.revision == review.journeyRevision else { throw DinnerPlanningError.stalePreview }
        value.mealSource = review.source
        value.needDetails = review.source.details
        value.ledgerSourceRevisionID = review.source.shop.revisionID
        return await save(value, selecting: false, authorize: authorize, reviewedLedger: try CheckoutLedgerBasis(ledger: ledger),
                          reviewedPantryBasis: review.basis)
    }

    @discardableResult func change(reviewedLedger: CheckoutLedgerBasis? = nil, authorize: (@MainActor () -> Bool)? = nil, _ edit: (inout PickupJourney) throws -> Void) async -> Bool {
        guard var value = journey, !saving, pending == nil else { return false }
        do { try edit(&value); return await save(value, authorize: authorize, reviewedLedger: reviewedLedger) }
        catch { self.error = pTr("Check the amounts and units. Your saved pickup has not changed."); return false }
    }
    @discardableResult func setQuote(_ quote: CheckoutQuote, cap: CheckoutCap?, reviewed draft: PickupCheckoutDraft? = nil) async -> Bool {
        guard hasCurrentBasketStockBasis else { error = ledgerText("Confirmed stock changed. Review ingredient needs and whole packs before continuing checkout."); return false }
        return await change { value in
            guard let basket = value.basket, basket.phase == .draft else { throw PickupModelError.invalid }
            if let draft {
                let expected = try draft.submission(for: value, workspaceID: sourceWorkspaceID)
                guard expected.quote == quote, expected.cap == cap else { throw PickupCheckoutDraftError.staleSource }
            }
            _ = try CheckoutEngine.evaluate(quote, cap: cap, currency: value.currency)
            if value.basketPriceTerms == nil, value.quote == nil, let source = value.context {
                value.basketPriceTerms = .from(source, scope: PickupPricingTerms.scope(cap: value.cap, basis: value.ledgerBasis))
            }
            value.quote = quote; value.context = quote.context; value.cap = cap; value.quotedRevisionID = basket.current.id
        }
    }
    func deferralPreview(_ ids: Set<UUID>) throws -> PickupDeferralReview {
        guard hasCurrentBasketStockBasis, let workspaceID = sourceWorkspaceID, let value = journey,
              let basket = value.basket, basket.phase == .draft, let quote = value.quote, value.quotedRevisionID == basket.current.id,
              !ids.isEmpty, ids.isSubset(of: value.flexible), ids.isSubset(of: basket.current.lines.map(\.id)),
              !value.plannedNeeds.contains(where: { ids.contains($0.orderLineID) && $0.priority == .protected })
        else { throw PickupModelError.invalid }
        let proposal = BasketProposal(id: UUID(), baseRevisionID: basket.current.id, revisionID: UUID(), changes: ids.map { .remove($0) })
        let changed = try repriced(quote, removing: ids)
        let comparison = try CheckoutEngine.compare(before: quote, after: changed, cap: value.cap)
        return PickupDeferralReview(workspaceID: workspaceID, shopID: value.id, sourceRevision: value.revision,
                                    proposal: proposal, comparison: comparison)
    }
    private func repriced(_ quote: CheckoutQuote, removing ids: Set<UUID>) throws -> CheckoutQuote {
        guard case let .components(lines, complete, fees, discounts, tax, deposits) = quote.pricing else { throw PickupModelError.invalid }
        return CheckoutQuote(scope: quote.scope, context: quote.context, pricing: .components(lines: lines.filter { !ids.contains($0.id) }, lineSetComplete: complete, fees: fees, discounts: discounts, tax: tax, deposits: deposits))
    }
    @discardableResult func applyDeferral(_ review: PickupDeferralReview) async -> Bool {
        guard ready, !saving, pending == nil, sourceWorkspaceID == review.workspaceID,
              var value = journey, value.id == review.shopID else { return false }
        let proposal = review.proposal
        if let applied = value.proposals.first(where: { $0.id == proposal.id }) {
            guard applied == proposal, !value.undoneProposals.contains(proposal.id) else { return false }
            return await confirmSavedRevision(of: value.id)
        }
        guard value.revision == review.sourceRevision, hasCurrentBasketStockBasis else {
            error = pTr("The pickup changed. Preview the deferral again before applying.")
            return false
        }
        do {
            guard var basket = value.basket, basket.phase == .draft, let quote = value.quote else { throw PickupModelError.invalid }
            let ids = Set(proposal.changes.compactMap { change -> UUID? in if case let .remove(id) = change { return id }; return nil })
            guard ids.isSubset(of: value.flexible),
                  !value.plannedNeeds.contains(where: { ids.contains($0.orderLineID) && $0.priority == .protected })
            else { throw PickupModelError.invalid }
            value.carriedMeals += value.plannedNeeds.filter { ids.contains($0.orderLineID) }
            value.plannedNeeds.removeAll { ids.contains($0.orderLineID) }
            let removed = basket.current.lines.filter { ids.contains($0.id) }
            try basket.apply(proposal, at: clock()); value.basket = basket
            value.quote = try repriced(quote, removing: ids); value.quotedRevisionID = basket.current.id
            value.proposals.append(proposal)
            value.deferred += removed.map { DeferredPickupNeed(id: UUID(), sourceShopID: value.id, line: $0) }
            return await save(value)
        } catch {
            self.error = pTr("Check the amounts and units. Your saved pickup has not changed.")
            return false
        }
    }
    @discardableResult func undoDeferral(_ proposal: BasketProposal) async -> Bool {
        await change { value in
            guard var basket = value.basket else { throw PickupModelError.missing }
            guard basket.phase == .draft else { throw PickupModelError.invalid }
            try basket.undo(operationID: UUID(), proposalID: proposal.id, expectedRevision: basket.current.id, revisionID: UUID(), at: clock())
            value.basket = basket; value.quote = nil; value.quotedRevisionID = nil; value.undoneProposals.insert(proposal.id)
            let restored = Set(basket.current.lines.map(\.id)); value.deferred.removeAll { restored.contains($0.line.id) }
            value.plannedNeeds += value.carriedMeals.filter { restored.contains($0.orderLineID) }
            value.carriedMeals.removeAll { restored.contains($0.orderLineID) }
        }
    }
    @discardableResult func freeze(reviewing reviewed: PickupJourney? = nil) async -> Bool {
        guard hasCurrentBasketStockBasis else { error = ledgerText("Confirmed stock changed. Review ingredient needs and whole packs before continuing checkout."); return false }
        return await change { value in
            if let reviewed, value.id != reviewed.id || value.revision != reviewed.revision {
                throw PickupModelError.invalid
            }
            guard var basket = value.basket, !basket.current.lines.isEmpty, let quote = value.quote, value.quotedRevisionID == basket.current.id else { throw PickupModelError.missing }
            if basket.snapshots.contains(where: { $0.revision.id == basket.current.id }) { return }
            let snapshot = try basket.freeze(snapshotID: UUID(), expectedRevision: basket.current.id, at: clock())
            value.frozenQuotes[snapshot.id] = quote
            if let cap = value.cap {
                if value.frozenCaps == nil { value.frozenCaps = [:] }
                value.frozenCaps?[snapshot.id.uuidString] = cap
            }
            value.basket = basket
        }
    }
    @discardableResult func reopenDraft(reviewing reviewed: HandoffSnapshot? = nil) async -> Bool {
        guard let snapshot = currentFrozenSnapshot(reviewing: reviewed) else { return false }
        return await change { value in
            guard var basket = value.basket, basket.phase == .frozen, basket.id == snapshot.basketID,
                  basket.current.id == snapshot.revision.id, !basket.current.lines.isEmpty else { throw PickupModelError.invalid }
            let revision = BasketProposal(id: UUID(), baseRevisionID: basket.current.id, revisionID: UUID(), changes: basket.current.lines.map { .upsert($0) })
            try basket.apply(revision, at: clock())
            value.restoreCheckoutTerms(from: snapshot)
            value.basket = basket; value.quote = nil; value.quotedRevisionID = nil
        }
    }
    var frozenSnapshot: HandoffSnapshot? {
        guard let basket = journey?.basket else { return nil }
        return basket.snapshots.last { $0.revision.id == basket.current.id }
    }
    private func currentFrozenSnapshot(reviewing reviewed: HandoffSnapshot?) -> HandoffSnapshot? {
        let current = frozenSnapshot
        if let reviewed, reviewed != current {
            error = pTr("The saved pickup changed or was removed. Reopen its current details before trying again.")
            return nil
        }
        return current
    }
    @discardableResult func recordHandoff(_ kind: HandoffActionKind, snapshot: HandoffSnapshot? = nil, destination: String? = nil) async -> Bool {
        guard let snapshot = snapshot ?? frozenSnapshot,
              var value = journeys.first(where: { $0.id == snapshot.basketID }),
              var basket = value.basket, basket.snapshots.contains(snapshot) else { return false }
        if [.prepared, .copyAttempted, .shareOpened].contains(kind) {
            guard frozenSnapshot?.id == snapshot.id else { return false }
            guard hasCurrentBasketStockBasis else {
                error = ledgerText("Confirmed stock changed. Review ingredient needs and whole packs before continuing checkout.")
                return false
            }
        }
        do {
            try basket.recordHandoff(HandoffAction(id: UUID(), snapshotID: snapshot.id, kind: kind, occurredAt: clock(), destination: destination))
            value.basket = basket
            return await save(value, selecting: false)
        } catch {
            self.error = pTr("Could not prepare this change. Your saved pickup has not changed.")
            return false
        }
    }
    @discardableResult func recordCookShare(_ kind: HandoffActionKind, copy: HandoffCopy, destination: String? = nil) async -> Bool {
        guard copy.channel == .cook, var value = journeys.first(where: { $0.id == copy.shopID }),
              let note = value.notes.first(where: { $0.id == copy.versionID }),
              HandoffCopy.cook(note, shopID: value.id) == copy else { return false }
        if kind == .shareOpened, copy.shopID != selectedID { return false }
        value.cookShareEvents.append(PickupCookShareEvent(id: UUID(), noteID: note.id, occurredAt: clock(), action: kind, destination: destination))
        return await save(value, selecting: false)
    }
    @discardableResult func reportPlaced(reviewing reviewed: HandoffSnapshot? = nil, by localActorID: UUID? = nil,
                                         acknowledgingChangedStock: Bool = false) async -> Bool {
        guard let snapshot = currentFrozenSnapshot(reviewing: reviewed) else { return false }
        if let existing = journey?.basket?.placements.first { return existing.snapshotID == snapshot.id }
        guard hasCurrentBasketStockBasis || acknowledgingChangedStock else {
            error = ledgerText("Confirmed stock changed. If you already placed this frozen order with the retailer, record that original order explicitly."); return false
        }
        guard !snapshot.revision.lines.isEmpty else { return false }
        return await change { value in
            guard var basket = value.basket, basket.id == snapshot.basketID,
                  basket.current.id == snapshot.revision.id, basket.placements.isEmpty else { throw PickupModelError.invalid }
            value.restoreCheckoutTerms(from: snapshot)
            if let frozenQuote = value.frozenQuotes[snapshot.id] {
                value.quote = frozenQuote
                value.quotedRevisionID = snapshot.revision.id
            }
            guard let context = value.context else { throw PickupModelError.invalid }
            let placement = ReportedPlacement(id: UUID(), intentID: UUID(), snapshotID: snapshot.id,
                                              reportedAt: clock(), reportedByLocalActorID: localActorID)
            try basket.reportPlaced(placement); value.basket = basket
            value.needs = value.plannedNeeds
            value.pickup = try PickupLedger(orderID: placement.id, orderLines: snapshot.revision.lines.map { PickupOrderLine(id: $0.id, branchID: context.branchID, name: $0.name, ordered: $0.quantity) })
        }
    }
    func hasPendingRetailerAmendment(_ review: PickupAmendmentReview) -> Bool {
        guard sourceWorkspaceID == review.base.workspaceID, selectedID == review.base.shopID,
              let candidate = pendingRecoveryCandidate(operationID: review.event.id) else { return false }
        return candidate.id == review.base.shopID && candidate.basket?.amendments.last == review.event
    }

    @discardableResult func confirmRetailerAmendment(_ review: PickupAmendmentReview,
            currentActor: @escaping @MainActor () -> UUID?) async -> Bool {
        let base = review.base, event = review.event
        let authorized: @MainActor () -> Bool = { [weak self] in
            guard let self, let journey = self.journey else { return false }
            return self.ready && self.sourceWorkspaceID == base.workspaceID && journey.id == base.shopID &&
                journey.basket?.placements.first?.id == base.placementID && currentActor() == base.actorID &&
                event.recordedByLocalActorID == base.actorID && event.placementID == base.placementID
        }
        guard authorized(), var value = journey, var basket = value.basket, let pickup = value.pickup,
              let branch = value.context?.branchID else { return false }
        if let saved = basket.amendments.first(where: { $0.id == event.id }) {
            guard saved == event else { error = pTr("This confirmation has different details. Reopen the placed order."); return false }
            return true
        }
        guard value.revision == base.revision, basket.amendments.last?.id == base.predecessor,
              basket.effectiveOrderLines == base.lines else {
            error = pTr("The order changed. Reopen the placed order and review the retailer confirmation again.")
            return false
        }
        if hasPendingSave {
            return await retryRecoveryCandidate(operationID: event.id, authorize: authorized) { $0.basket?.amendments.last == event }
        }
        do {
            try review.validate(in: basket, now: clock())
            try basket.confirmAmendment(event)
            value.basket = basket
            value.pickup = try pickup.withOrderLines(basket.physicalOrderLines(branch: branch))
            return await save(value, selecting: false, recoveryOperationID: event.id, authorize: authorized)
        } catch {
            self.error = pTr("Check the confirmed lines, retailer reference and confirmation time.")
            return false
        }
    }

    @discardableResult func receive(_ fragment: ReceiptFragment, usable: UsableObservation?) async -> Bool {
        guard ready, !saving, pending == nil else { return false }
        if let usable, usable.receipt != fragment.key {
            error = pTr("Check the amounts and units. Your saved pickup has not changed.")
            return false
        }
        let receiptExists = journey?.pickup?.receipts.contains(fragment) == true
        let observationExists = usable.map { journey?.pickup?.usableObservations.contains($0) == true } ?? true
        if receiptExists && observationExists {
            error = nil
            return true
        }
        let observedAt = clock()
        guard fragment.receivedAt <= observedAt, usable.map({ $0.confirmedAt <= observedAt }) ?? true else {
            error = pTr("Record an arrival or usable confirmation only after it has happened.")
            return false
        }
        return await change { value in
            guard var pickup = value.pickup else { throw PickupModelError.missing }
            try pickup.receive(fragment)
            if let usable { try pickup.confirmUsable(usable) }
            value.pickup = pickup
        }
    }
    @discardableResult func confirmUsable(_ observation: UsableObservation) async -> Bool {
        let observedAt = clock()
        let alreadyRecorded = journey?.pickup?.usableObservations.contains(observation) == true
        guard alreadyRecorded || (observation.confirmedAt <= observedAt &&
            journey?.pickup?.receipts.first(where: { $0.key == observation.receipt }).map { $0.receivedAt <= observedAt } == true) else {
            error = pTr("Record an arrival or usable confirmation only after it has happened.")
            return false
        }
        return await change { value in
            guard var pickup = value.pickup else { throw PickupModelError.missing }
            try pickup.confirmUsable(observation); value.pickup = pickup
        }
    }
    @discardableResult func addUrgent(_ need: UrgentMealNeed) async -> Bool {
        if !ready { await load() }
        guard ready, !saving, pending == nil else { return false }
        if let original = journeys.first(where: { $0.urgent.contains { $0.id == need.id && $0.carriedFromID == nil } }) {
            guard original.urgent.contains(need) else { error = pTr("This saved operation already has different content. Review it before trying again."); return false }
            guard await confirmSavedRevision(of: original.id) else { return false }
            selectedID = original.id
            return true
        }
        var value: PickupJourney
        if let current = journey, current.basket == nil, current.closedAt == nil {
            value = current
        } else {
            value = PickupJourney(id: PickupCheckoutMealSource.identity("urgent-meal-plan", [need.id]), standaloneCurrency: .groceryDefault(), savedAt: clock())
        }
        value.urgent.append(need)
        value.stockLots.append(ConfirmedStockLot(id: need.id, foodID: need.id, name: need.food, usable: need.available, confirmedAt: need.confirmedAt))
        value.stockNeeds.append(StockNeed(id: need.id, foodID: need.id, name: need.meal, amount: need.required, priority: .required))
        do { _ = try ConfirmedStockAllocator.allocate(lots: value.stockLots, needs: value.stockNeeds) }
        catch { self.error = pTr("Check the confirmed food amounts and matching units."); return false }
        return await save(value)
    }
    @discardableResult func saveStockLot(_ lot: ConfirmedStockLot, in journeyID: UUID,
                                         replacing original: ConfirmedStockLot? = nil,
                                         carriedFrom priorLot: ConfirmedStockLot? = nil,
                                         createIfEmpty: Bool = false) async -> Bool {
        if !ready { await load() }
        guard !pantryIsActive else {
            error = pantryText("Add or change pantry food in My Pantry.")
            return false
        }
        var candidate = journey
        if createIfEmpty, ready, journeys.isEmpty, original == nil, priorLot == nil {
            candidate = PickupJourney(id: journeyID, standaloneCurrency: .groceryDefault(), savedAt: clock())
        }
        guard let current = candidate, current.id == journeyID, !saving, pending == nil else { return false }
        do {
            let updated = try PickupStockReviewEngine.candidate(lot, current: current, replacing: original,
                carriedFrom: priorLot, previous: journeys.first { $0.id == current.originShopID }, at: clock())
            if current.stockLots.first(where: { $0.id == lot.id }) == lot { return true }
            return await save(updated, reviewing: priorLot == nil ? nil : current.originShopID)
        } catch {
            self.error = pTr((error as? PickupStockReviewError) == .stale
                ? "Review the saved batch again before changing it." : "Check the confirmed food amounts and matching units.")
            return false
        }
    }
    @discardableResult func settle(_ entry: SettlementEntry, source: PickupOrderSource? = nil) async -> Bool {
        guard ready, var value = journey, !saving, pending == nil else { return false }
        if let source {
            guard source.matches(self), entry.amount.currency == source.currency else { return false }
        }
        do {
            guard value.pickup != nil else { throw PickupModelError.invalid }
            guard try value.settlement.appendReviewed(entry) else {
                // Another window or Records can change or erase the pickup after this model loads.
                saving = true
                defer { saving = false }
                guard let store, let expected = storeRevisions[value.id],
                      try await store.load(id: value.id)?.revision == expected else {
                    await reloadAfterStaleRevision()
                    return false
                }
                error = nil
                return true
            }
            guard entry.occurredAt <= clock() else {
                error = pTr("Choose the date the financial evidence was observed.")
                return false
            }
            // The candidate and any exact retry contain this order ID. Completing a
            // scoped save must not select it again if another tab has moved on.
            return await save(value, selecting: source == nil)
        } catch PickupError.replayConflict {
            error = pTr("This evidence ID matches an existing record. Review the saved entry and its date before trying again.")
            return false
        } catch {
            self.error = pTr("Check the amounts and units. Your saved pickup has not changed.")
            return false
        }
    }
    nonisolated static func validate(_ value: PickupJourney) throws {
        guard value.feedback == nil || value.eligibleForFeedback, value.version == 1, value.revision >= 0, value.savedAt.timeIntervalSinceReferenceDate.isFinite,
              value.basket != nil || value.cookedMeals?.isEmpty == false || !value.urgent.isEmpty || value.stockLots.contains(where: { $0.id == $0.foodID && $0.source != .manual }),
              value.basket == nil || value.basket?.id == value.id,
              Set(value.urgent.map(\.id)).count == value.urgent.count,
              Set(value.notes.map(\.id)).count == value.notes.count,
              Set(value.repairs.map(\.id)).count == value.repairs.count,
              Set(value.deferred.map(\.id)).count == value.deferred.count else { throw PickupModelError.invalid }
        if let cooked = value.cookedMeals {
            let active = cooked.filter(\.isActive)
            let operationIDs = cooked.map(\.draft.id) + cooked.compactMap { $0.undo?.id }
            guard !cooked.isEmpty, cooked.count <= 500, Set(active.map(\.draft.meal.id)).count == active.count,
                  Set(operationIDs).count == operationIDs.count else { throw PickupModelError.invalid }
            for record in cooked { try record.validate(shopID: value.id) }
            _ = try value.remainingPhysicalNeeds()
        }
        try value.validateRecipientSends()
        try value.mealSource?.validate()
        let recordedReplacements = (value.cookedMeals ?? []).compactMap { $0.draft.recoveredMeal }
        if let history = value.mealRecovery {
            try history.validate(recordedReplacements: recordedReplacements)
            try value.validateRecoveryRawBasis(history)
        } else if !recordedReplacements.isEmpty { throw PickupModelError.invalid }
        try value.validateAwayCarryovers()
        try value.ledgerBasis?.validate()
        let currency = value.currency
        guard [value.context?.currency, value.cap?.amount.currency, value.standaloneCurrency,
               value.mealSource?.shop.basis.currency].compactMap({ $0 }).allSatisfy({ $0 == currency })
        else { throw PickupModelError.invalid }
        func validateCurrency(of line: BasketLine) throws {
            if let recorded = try line.expectedCost.evidenceCurrency(), recorded != currency { throw PickupModelError.invalid }
        }
        if let basket = value.basket {
            for revision in basket.revisions { try revision.lines.forEach(validateCurrency) }
            for amendment in basket.amendments { try amendment.lines.forEach(validateCurrency) }
        }
        for deferred in value.deferred { try validateCurrency(of: deferred.line) }
        guard value.ledgerPackSelections.count <= 10_000,
              Set(value.ledgerPackSelections.map(\.lineID)).count == value.ledgerPackSelections.count else { throw PickupModelError.invalid }
        let noPurchaseLineIDs = Set(value.ledgerPackSelections.filter(\.isNoPurchase).map(\.lineID))
        for selection in value.ledgerPackSelections {
            try selection.validate()
            guard selection.selectedResult.totalCost?.currency == currency, selection.shopID == value.id, selection.shopRevisionID == value.ledgerSourceRevisionID,
                  (noPurchaseLineIDs.contains(selection.lineID) || value.basket?.revisions.contains(where: { revision in revision.lines.contains(where: { $0.id == selection.lineID }) }) == true) else { throw PickupModelError.invalid }
        }
        guard value.originShopID != value.id, Set(value.needDetails.map(\.id)).count == value.needDetails.count else { throw PickupModelError.invalid }
        if let review = value.nextShopReview {
            guard value.originShopID != nil, review.sourceRevision >= 0,
                  review.choices.values.allSatisfy({ $0 != .keep }) else { throw PickupModelError.invalid }
        }
        for detail in value.needDetails {
            let hasMealProvenance = detail.sourceOccurrenceID != nil || detail.sourceGroupID != nil || detail.sourceLedgerRevisionID != nil
            if hasMealProvenance {
                guard detail.sourceContributionID != nil, detail.sourceOccurrenceID != nil, detail.sourceLedgerRevisionID != nil else { throw PickupModelError.invalid }
            }
            try detail.scheduledDay?.validate()
            guard detail.due.map({ $0.timeIntervalSince1970.isFinite }) ?? true else { throw PickupModelError.invalid }
            guard [detail.leadTimeMinutes, detail.recoveryPreparation?.requiredLeadMinutes]
                .compactMap({ $0 }).allSatisfy({ (0...525_600).contains($0) }) else { throw PickupModelError.invalid }
        }
        // An undone cook can still describe why an earlier basket omitted a
        // purchase. Current checkout authorization independently rejects it.
        var historicCookNeeds = [UUID: AllocationNeed]()
        if let source = value.mealSource {
            for record in value.cookedMeals ?? [] {
                historicCookNeeds.merge(record.fulfilledPurchaseNeeds(in: source)) { original, _ in original }
            }
        }
        let plannedLineIDs = Set(value.basket?.current.lines.map(\.id) ?? []).union(noPurchaseLineIDs)
        guard Set(value.plannedNeeds.map(\.id)).count == value.plannedNeeds.count,
              value.plannedNeeds.allSatisfy({ plannedLineIDs.contains($0.orderLineID) || historicCookNeeds[$0.id] == $0 }) else { throw PickupModelError.invalid }
        _ = try ConfirmedStockAllocator.allocate(lots: [], needs: value.plannedNeeds.map { StockNeed(id: $0.id, foodID: $0.orderLineID, name: $0.name, amount: $0.amount, priority: $0.priority) })
        if let pickup = value.pickup {
            guard let basket = value.basket, let placement = basket.placements.first,
                  pickup.orderID == placement.id, let branch = value.context?.branchID,
                  Dictionary(uniqueKeysWithValues: pickup.orderLines.map { ($0.id, $0) }) ==
                    Dictionary(uniqueKeysWithValues: basket.physicalOrderLines(branch: branch).map { ($0.id, $0) }) else { throw PickupModelError.invalid }
            let actualLineIDs = Set(pickup.orderLines.map(\.id))
            guard value.needs.allSatisfy({ actualLineIDs.contains($0.orderLineID) || noPurchaseLineIDs.contains($0.orderLineID) || historicCookNeeds[$0.id] == $0 }) else { throw PickupModelError.invalid }
            _ = try pickup.allocate(value.needs.filter { actualLineIDs.contains($0.orderLineID) })
        } else {
            guard value.needs.isEmpty, value.settlement.entries.isEmpty, value.basket?.placements.isEmpty != false else { throw PickupModelError.invalid }
        }
        let basketRevisionIDs = Set(value.basket?.revisions.map(\.id) ?? [])
        for quote in value.frozenQuotes.values { _ = try CheckoutEngine.evaluate(quote, currency: currency) }
        if let caps = value.frozenCaps {
            let snapshots = Set(value.basket?.snapshots.map(\.id) ?? [])
            for (key, cap) in caps {
                guard let id = UUID(uuidString: key), id.uuidString == key, snapshots.contains(id),
                      let quote = value.frozenQuotes[id] else { throw PickupModelError.invalid }
                _ = try CheckoutEngine.evaluate(quote, cap: cap, currency: currency)
            }
        }
        var previousRevision: Int64 = -1
        for earlier in value.earlierQuotes {
            guard earlier.id > previousRevision, earlier.id < value.revision, basketRevisionIDs.contains(earlier.basketRevisionID)
            else { throw PickupModelError.invalid }
            _ = try CheckoutEngine.evaluate(earlier.quote, cap: earlier.cap, currency: currency)
            previousRevision = earlier.id
        }
        if let quote = value.quote {
            guard let revisionID = value.quotedRevisionID,
                  value.basket?.revisions.contains(where: { $0.id == revisionID }) == true else { throw PickupModelError.invalid }
            _ = try CheckoutEngine.evaluate(quote, cap: value.cap, currency: value.currency)
        } else if value.quotedRevisionID != nil { throw PickupModelError.invalid }
        for need in value.urgent {
            guard !need.food.isEmpty, !need.meal.isEmpty, need.confirmedAt.timeIntervalSinceReferenceDate.isFinite,
                  need.due?.timeIntervalSinceReferenceDate.isFinite != false else { throw PickupModelError.invalid }
            _ = try ConfirmedStockAllocator.allocate(lots: [ConfirmedStockLot(id: need.id, foodID: need.id, name: need.food, usable: need.available, confirmedAt: need.confirmedAt)], needs: [StockNeed(id: need.id, foodID: need.id, name: need.meal, amount: need.required, priority: .required)])
        }
        _ = try ConfirmedStockAllocator.allocate(lots: value.stockLots, needs: value.stockNeeds)
        guard value.cookShareEvents.allSatisfy({ event in value.notes.contains { $0.id == event.noteID } }),
              value.offerActions.allSatisfy({ event in value.offers.contains { $0.id == event.offerID } }) else { throw PickupModelError.invalid }
        for offer in value.offers {
            let inputs = offer.evaluation?.inputs
            let currencies = try [offer.price.evidenceCurrency(), offer.ceiling?.currency, inputs?.lineAllowance?.currency,
                                  inputs?.retainedOriginalCharge.evidenceCurrency(), inputs?.otherCheckoutCost.evidenceCurrency(),
                                  inputs?.wholeCheckoutCap?.currency, offer.evaluation?.effectiveNoteCeiling?.currency]
            guard currencies.compactMap({ $0 }).allSatisfy({ $0 == currency }) else { throw PickupModelError.invalid }
        }
        _ = try value.settlement.summary(currency: value.currency)
    }
    private func nextDraftID(for source: UUID) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(("room-in-the-cart/next-shop/" + source.uuidString).utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    @discardableResult func startNextShop(accept ids: Set<UUID>, closing: [UUID: NextShopDisposition] = [:],
                                          sourceID: UUID? = nil, sourceRevision: Int64? = nil,
                                          reviewedMeals: NextShopMealNeeds? = nil) async -> Bool {
        guard let previous = journey, sourceID == nil || sourceID == previous.id,
              sourceRevision == nil || sourceRevision == previous.revision else {
            error = pTr("Reopen the next-shop review to use the current pickup.")
            return false
        }
        let reviewable = Set(previous.deferred.filter { $0.status == "review" }.map(\.id))
        guard ids.isSubset(of: Set(previous.deferred.map(\.id))), Set(closing.keys).isSubset(of: reviewable),
              ids.isDisjoint(with: closing.keys), closing.values.allSatisfy({ $0 == .handled || $0 == .dismissed }) else {
            error = pTr("Reopen the next-shop review to use the current pickup.")
            return false
        }
        var choices = closing
        for id in ids where reviewable.contains(id) { choices[id] = .accept }
        let review = NextShopReview(sourceRevision: previous.revision, choices: choices)
        if let existing = journeys.first(where: { $0.originShopID == previous.id }) {
            if sourceRevision != nil, existing.nextShopReview != review {
                error = pTr("A next-shop draft already exists. Open it to review its saved choices.")
                return false
            }
            selectedID = existing.id
            return true
        }
        let accepted = previous.deferred.filter { ids.contains($0.id) && $0.status == "review" }
        do {
            let newID = nextDraftID(for: previous.id)
            let lines = accepted.map { BasketLine(id: UUID(), name: $0.line.name, quantity: $0.line.quantity, expectedCost: .unknown(reason: pTr("Recheck the price for this shop")), itemExclusions: $0.line.itemExclusions ?? []) }
            var next = PickupJourney(id: newID, savedAt: clock())
            next.standaloneCurrency = previous.currency
            next.originShopID = previous.id
            next.nextShopReview = review
            next.basket = try BasketPlan(id: newID, revisionID: UUID(), lines: lines, createdAt: clock())
            next.deferred = previous.deferred.filter { !ids.contains($0.id) && $0.status == "review" }.map { need in
                DeferredPickupNeed(id: need.id, sourceShopID: need.sourceShopID,
                                   line: BasketLine(id: need.line.id, name: need.line.name, quantity: need.line.quantity,
                                                    expectedCost: .unknown(reason: pTr("Recheck the price for this shop")), itemExclusions: need.line.itemExclusions ?? []),
                                   status: closing[need.id]?.rawValue ?? "review")
            }
            let remaining = try previous.nextShopMealNeeds(closing: closing, at: clock())
            guard reviewedMeals == nil || reviewedMeals == remaining else {
                error = pTr("Reopen the next-shop review to use the current pickup.")
                return false
            }
            next.urgent = remaining.urgent
            next.carriedMeals = remaining.meals
            next.stockNeeds = next.urgent.map { need in
                StockNeed(id: need.id, foodID: need.id, name: need.meal, amount: need.required, priority: .required)
            }
            let carriedIDs = Set(next.carriedMeals.map(\.id) + next.stockNeeds.map(\.id))
            next.needDetails = previous.recoveryCurrentDetails.filter { carriedIDs.contains($0.id) }
            return await save(next, reviewing: previous.id)
        } catch { self.error = pTr("Could not prepare this change. Your saved pickup has not changed."); return false }
    }
}

extension PickupModel {
    private func evaluateAuthorization(_ authorize: (@MainActor () -> Bool)?, operationID: UUID?) -> Bool {
        let prior = validatingRecoveryOperationID
        validatingRecoveryOperationID = operationID
        defer { validatingRecoveryOperationID = prior }
        return authorize?() != false
    }
    private func authorizePendingAction() -> Bool {
        guard let pending, let authorize = pending.authorize else { return false }
        return evaluateAuthorization(authorize, operationID: pending.recoveryOperationID)
    }
    private func pantryPort(configuration: PantryConfiguration, store: ComparisonStore,
                            entry: PantryPickupPendingStore.Entry? = nil,
                            requireActionAuthorization: Bool = false) throws -> PantryPickupCommitPort {
        guard configuration.pendingStore.inventoryWorkspaceID == store.workspaceID,
              configuration.pendingStore.ledgerWorkspaceID == configuration.ledger.workspaceID else { throw PickupModelError.missing }
        return PantryPickupCommitPort(store: store, ledger: configuration.ledger, gate: configuration.gate,
            authorize: { [weak self] _, _ in
                guard configuration.authorize() else { return false }
                if let entry {
                    guard (try? configuration.pendingStore.read()) == entry else { return false }
                    if requireActionAuthorization && entry.requiresActionAuthorization {
                        guard self?.authorizePendingAction() == true else { return false }
                    }
                }
                return true
            }, clock: clock)
    }

    private func restorePantryPending(_ entry: PantryPickupPendingStore.Entry) throws {
        guard entry.submission.changedHeads.count == 1, let head = entry.submission.changedHeads.first else { throw PickupModelError.invalid }
        let value = try JSONDecoder().decode(PickupJourney.self, from: head.payload)
        try Self.validate(value)
        guard value.id == head.id, value.savedAt == head.savedAt else { throw PickupModelError.invalid }
        let selecting: Bool
        switch entry.selection { case .preserve: selecting = false; case .select(let id):
            guard id == value.id else { throw PickupModelError.invalid }; selecting = true }
        pending = Pending(value: value, payload: head.payload, requiredRevisions: [head.id: head.revision - 1],
            selectsPickup: selecting, recoveryOperationID: entry.recoveryOperationID, authorize: nil)
        pendingPantry = entry; hasPendingSave = true
    }

    /// A previous write may have reached disk before an attribute/cleanup error.
    /// Accept only advancement of acknowledgment, never a changed submitted action.
    private func currentPantryPending(_ configuration: PantryConfiguration) throws -> PantryPickupPendingStore.Entry {
        guard configuration.authorize(), let previous = pendingPantry,
              let current = try configuration.pendingStore.read(),
              previous.submission == current.submission, previous.selection == current.selection,
              previous.recoveryOperationID == current.recoveryOperationID,
              previous.requiresActionAuthorization == current.requiresActionAuthorization,
              previous.acknowledgment == nil || previous.acknowledgment == current.acknowledgment else { throw PickupModelError.pending }
        try configuration.pendingStore.ensureProtected(expected: current)
        pendingPantry = current
        return current
    }

    @discardableResult private func retryPantrySave() async -> Bool {
        guard !saving, let configuration = pantryConfiguration, let store, pendingPantry != nil else { return false }
        saving = true; defer { saving = false }
        do {
            if let resolved = try await reconcileClearedPantryPending(configuration, store: store) { return resolved }
            let entry = try currentPantryPending(configuration)
            let recovery = try pantryPort(configuration: configuration, store: store, entry: entry)
            if let committed = try await recovery.recover(entry.submission) {
                try adoptPantry(committed, entry: entry, configuration: configuration)
                return true
            }
            guard entry.acknowledgment == nil else { throw PickupModelError.invalid }
            guard !entry.requiresActionAuthorization || authorizePendingAction() else {
                error = pantryText("Review this action again before retrying. Your saved pantry has not changed.")
                return false
            }
            let writer = try pantryPort(configuration: configuration, store: store, entry: entry, requireActionAuthorization: true)
            let result = try await writer.apply(entry.submission)
            try adoptPantry(result, entry: entry, configuration: configuration)
            return true
        } catch {
            if !configuration.authorize() {
                journeys = []; storeRevisions = [:]; pantrySnapshot = nil; pantryReaderMapping = nil; pantryReadIsCurrent = false; pending = nil; pendingPantry = nil
                hasPendingSave = false; ready = false
            }
            self.error = pantryText(pendingPantry?.acknowledgment != nil
                ? "Your change is saved. Retry to finish recovery."
                : "Could not confirm the save. Retry the exact reviewed change.")
            return false
        }
    }

    /// Another model may already have cleared this journal after adoption or
    /// discard. Establish the outcome from SQLite before releasing cached work;
    /// never recreate a missing submission or treat an unreadable file as absent.
    private func reconcileClearedPantryPending(_ configuration: PantryConfiguration,
                                               store: ComparisonStore) async throws -> Bool? {
        guard let entry = pendingPantry, try configuration.pendingStore.read() == nil else { return nil }
        let port = try pantryPort(configuration: configuration, store: store)
        let committed = try await port.reconcileForDiscard(entry.submission, whenUnapplied: {
            guard entry.acknowledgment == nil, try configuration.pendingStore.read() == nil else {
                throw PickupModelError.pending
            }
        })
        guard configuration.authorize(), pendingPantry == entry,
              try configuration.pendingStore.read() == nil else { throw PickupModelError.pending }
        pending = nil; pendingPantry = nil; hasPendingSave = false
        ready = false
        await load()
        if committed != nil, ready, case .select(let id) = entry.selection,
           journeys.contains(where: { $0.id == id }) { selectedID = id }
        return committed != nil && ready
    }

    private func adoptPantry(_ result: PantryPickupCommitPort.Result, entry: PantryPickupPendingStore.Entry,
                            configuration: PantryConfiguration) throws {
        guard configuration.authorize(), result.current.state.workspaceID == configuration.pendingStore.inventoryWorkspaceID else {
            throw PickupModelError.missing
        }
        let decoded = try result.sources.map { head -> PickupJourney in
            let value = try JSONDecoder().decode(PickupJourney.self, from: head.payload)
            try Self.validate(value)
            guard value.id == head.id, value.savedAt == head.savedAt else { throw PickupModelError.invalid }
            return value
        }
        let mapping = try PantryLegacyMigration.map(originID: result.current.state.workspaceID,
            heads: result.sources, ledger: .unavailable, at: clock())
        journeys = decoded.sorted { $0.savedAt == $1.savedAt ? $0.id.uuidString < $1.id.uuidString : $0.savedAt > $1.savedAt }
        storeRevisions = Dictionary(uniqueKeysWithValues: result.sources.map { ($0.id, $0.revision) })
        pantryReaderMapping = mapping
        pantrySnapshot = result.current
        pantryReadIsCurrent = true
        pantryIsActive = true
        if case .select(let id) = entry.selection, journeys.contains(where: { $0.id == id }) { selectedID = id }
        if !journeys.contains(where: { $0.id == selectedID }) { selectedID = journeys.first?.id }
        let acknowledged = try configuration.pendingStore.acknowledgeAdoption(expected: entry,
            receipt: result.receipt, currentInventoryRevision: result.current.state.revision)
        pendingPantry = acknowledged
        try configuration.pendingStore.clearAcknowledged(expected: acknowledged)
        pending = nil; pendingPantry = nil; hasPendingSave = false; error = nil
    }

    /// Discard is a read-before-clear operation for durable pantry saves. If the
    /// save actually committed, adopt it; never pretend that deleting a file undoes food.
    func discardPendingSafely() async {
        guard !saving else { return }
        guard pendingPantry != nil else { discardPending(); return }
        guard let configuration = pantryConfiguration, let store else { return }
        saving = true; defer { saving = false }
        do {
            if try await reconcileClearedPantryPending(configuration, store: store) != nil { return }
            let entry = try currentPantryPending(configuration)
            let port = try pantryPort(configuration: configuration, store: store, entry: entry)
            if let committed = try await port.reconcileForDiscard(entry.submission, whenUnapplied: {
                try configuration.pendingStore.discardUnapplied(expected: entry)
            }) {
                try adoptPantry(committed, entry: entry, configuration: configuration)
            } else {
                pending = nil; pendingPantry = nil; hasPendingSave = false
                ready = false
                await load()
            }
        } catch { self.error = pantryText("Could not confirm the save. Retry the exact reviewed change.") }
    }
}
