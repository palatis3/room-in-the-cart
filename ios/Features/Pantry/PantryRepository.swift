import DeviceSurfaces
import CryptoKit
import Foundation
import UIKit
import CoreDomain
import LocalStore

/// Private pantry access only. Composition supplies current workspace/persona authorization;
/// knowing a database UUID is never authorization. Migration activation is a separate operation.
@MainActor
final class PantryRepository {
    enum Failure: Error, Equatable {
        case inactive, unauthorized, wrongWorkspace, inconsistentSnapshot, invalidProvenance, pendingUnavailable
    }

    struct ReadLimits {
        let payloadBytes: Int
        let observations: Int
        static let standard = ReadLimits(payloadBytes: 32 * 1_024 * 1_024, observations: 100_000)
    }

    struct Snapshot {
        let state: InventoryState
        let lots: [InventoryLot]
        let reservations: [InventoryReservation]
        let availability: InventoryProjection
        /// Legacy pickup edits describe the original source total. After a split or
        /// discard, only an explicit count of the current physical portion can replace it.
        func requiresPortionRecount(_ lot: InventoryLot) -> Bool {
            lot.splitFromLotID != nil || (lot.discardedTimes ?? 0) > 0 || lots.contains { $0.splitFromLotID == lot.id }
        }
        var receiptAcquiredLots: Set<UUID> = []
        var latestEstimates: [UUID: InventoryObservation] = [:]
        let singlePackageIntakes: Set<UUID>
        let loadedPayloadBytes: Int
        fileprivate let observationCount: Int
        fileprivate let lotPayloadBytes: [UUID: Int]
        fileprivate let reservationPayloadBytes: [UUID: Int]
    }

    struct Review {
        let command: InventoryCommand
        let before: Snapshot
        let proposedLot: InventoryLot
        let proposedAvailability: InventoryProjection
        var splitLot: InventoryLot? = nil

        /// Includes newly unresolved or shortfall-backed commitments, not just numeric changes.
        var affectedReservations: [InventoryReservationCoverage] {
            let previous = Dictionary(uniqueKeysWithValues: before.availability.reservations.map { ($0.id, $0) })
            let editedID: UUID?
            if case .reservation(let edit) = command.change { editedID = edit.id } else { editedID = nil }
            return proposedAvailability.reservations.filter { $0.id != editedID && previous[$0.id] != $0 }
        }
    }

    struct Result {
        let receipt: LocalStore.InventoryOperationReceipt
        let current: Snapshot
        let replayed: Bool
    }

    enum PendingRecovery {
        case waiting(PantryPendingStore.Entry, Snapshot)
        case committed(PantryPendingStore.Entry?, Result)
        case cleared(Snapshot)
    }

    /// Nil is supported for component fixtures/read-only adapters only. App-owned
    /// standalone editors must share a configured journal and mutation gate.
    let aliasPersonaID: UUID?
    private let receiptDraftStore: ProtectedReceiptDraftStore?
    private let receiptDraftOwner: UUID?
    let pendingStore: PantryPendingStore?
    let store: ComparisonStore
    private let archivedActions: (@MainActor (InventoryLot) async throws -> PantryArchivedActions)?
    private let authorize: () -> Bool
    let limits: ReadLimits
    private let mutationGate: PantryMutationGate?
    var originID: UUID { store.workspaceID }
    func observeErasure(_ observer: any PantryErasureObserver) { mutationGate?.observeErasure(observer) }

    init(store: ComparisonStore, limits: ReadLimits = .standard, mutationGate: PantryMutationGate? = nil,
         pendingStore: PantryPendingStore? = nil, aliasPersonaID: UUID? = nil,
         receiptDraftStore: ProtectedReceiptDraftStore? = nil, receiptDraftOwner: UUID? = nil,
         archivedActions: (@MainActor (InventoryLot) async throws -> PantryArchivedActions)? = nil,
         authorize: @escaping () -> Bool) {
        self.archivedActions = archivedActions
        self.store = store
        self.authorize = authorize
        self.limits = limits
        self.mutationGate = mutationGate
        self.aliasPersonaID = aliasPersonaID
        self.receiptDraftStore = receiptDraftStore; self.receiptDraftOwner = receiptDraftOwner
        self.pendingStore = pendingStore
    }

    /// Read every live claim, including other shops. Never publish partially read pages.
    func load(at now: Date) async throws -> Snapshot {
        try requireAccess()
        let initial = try await store.inventoryState()
        try requireAccess()
        guard initial.active else { throw Failure.inactive }
        // Bound the complete read and fetch history in pages, rather than doing
        // two actor/database round trips per lot. Capacity failure publishes no stock.
        var remainingBytes = limits.payloadBytes
        let lotRows = try await records(.lot, maximum: InventoryProjection.maximumLots, maximumBytes: remainingBytes)
        remainingBytes -= lotRows.reduce(0) { $0 + $1.payload.count }
        let claimRows = try await records(.reservation, maximum: InventoryProjection.maximumReservations, maximumBytes: remainingBytes)
        remainingBytes -= claimRows.reduce(0) { $0 + $1.payload.count }
        let sourceRows = try await records(.sourceLink, maximum: InventoryProjection.maximumLots, maximumBytes: remainingBytes)
        remainingBytes -= sourceRows.reduce(0) { $0 + $1.payload.count }
        let observationRows = try await records(.observation, maximum: limits.observations, maximumBytes: remainingBytes)
        let lots = try await Self.decodeLots(lotRows)
        try requireAccess()
        remainingBytes -= observationRows.reduce(0) { $0 + $1.payload.count }
        let acquiredLots = try await confirmedReceiptLots(lots, maximumBytes: remainingBytes)
        remainingBytes -= acquiredLots.bytes
        try requireAccess()
        let snapshot = try await Self.projectSnapshot(state: initial, lots: lots, lotRows: lotRows, claimRows: claimRows,
            sourceRows: sourceRows, observationRows: observationRows, receiptLotIDs: acquiredLots.ids,
            payloadBytes: limits.payloadBytes - remainingBytes, at: now)
        // The inventory can change while decoding. Check the entire read,
        // including the projection, before exposing it to the current shopper.
        try requireAccess()
        let final = try await store.inventoryState()
        try requireAccess()
        guard initial == final else { throw Failure.inconsistentSnapshot }
        return snapshot
    }

    @concurrent private static func decodeLots(_ rows: [InventoryRecord]) async throws -> [InventoryLot] {
        let lots = try rows.map(PantryPersistenceCodec.lot)
        _ = try InventoryLot.splitRoots(in: lots)
        return lots
    }

    @concurrent private static func projectSnapshot(state: InventoryState, lots: [InventoryLot], lotRows: [InventoryRecord],
        claimRows: [InventoryRecord], sourceRows: [InventoryRecord], observationRows: [InventoryRecord],
        receiptLotIDs: Set<UUID>, payloadBytes: Int, at now: Date) async throws -> Snapshot {
        let claims = try claimRows.map(PantryPersistenceCodec.reservation)
        let sourceLinks = try sourceRows.map(PantryPersistenceCodec.sourceLink)
        let observations = try observationRows.map(PantryPersistenceCodec.observation)
        let sources = Dictionary(uniqueKeysWithValues: sourceLinks.map { ($0.lotID, $0) })
        let histories = Dictionary(grouping: observations, by: \.lotID)
        let lotIDs = Set(lots.map(\.id))
        guard Set(sources.keys) == lotIDs, Set(histories.keys) == lotIDs else { throw Failure.invalidProvenance }
        var singlePackageIntakes = Set<UUID>()
        var latestEstimates: [UUID: InventoryObservation] = [:]
        for lot in lots {
            let history = (histories[lot.id] ?? []).sorted { $0.revision < $1.revision }
            var predecessor: InventoryObservation?
            for observation in history {
                guard observation.supersedesID == predecessor?.id,
                      observation.revision <= lot.revision,
                      predecessor.map({ $0.revision < observation.revision && $0.observedAt <= observation.observedAt }) ?? true else {
                    throw Failure.invalidProvenance
                }
                predecessor = observation
            }
            guard let latest = predecessor, latest.id == lot.observationID,
                  latest.count == lot.count, latest.countWording == lot.countWording, latest.observedAt == lot.confirmedAt,
                  sources[lot.id]?.source == lot.source else { throw Failure.invalidProvenance }
            if let estimate = history.last(where: { $0.count == .someLeft && $0.countWording != nil }) {
                latestEstimates[lot.id] = estimate
            }
            // This operation writes an unknown first observation only after the shopper
            // explicitly confirms one physical package with unknown usable contents.
            if let intake = history.first, intake.revision == 1, intake.count == .unknown,
               lot.source == .manual(originID: state.workspaceID, sourceID: lot.id),
               intake.operationID == PantryProductBatch.homeOperationID(for: lot.id) {
                singlePackageIntakes.insert(lot.id)
            }
        }
        return Snapshot(state: state, lots: lots, reservations: claims,
            availability: try InventoryProjection.build(originID: state.workspaceID, lots: lots, reservations: claims, at: now),
            receiptAcquiredLots: receiptLotIDs, latestEstimates: latestEstimates, singlePackageIntakes: singlePackageIntakes,
            loadedPayloadBytes: payloadBytes,
            observationCount: observationRows.count,
            lotPayloadBytes: Dictionary(uniqueKeysWithValues: lotRows.map { ($0.key.id, $0.payload.count) }),
            reservationPayloadBytes: Dictionary(uniqueKeysWithValues: claimRows.map { ($0.key.id, $0.payload.count) }))
    }

    /// A receipt captured directly in My Pantry has no delivered Pickup
    /// fragment. Only its verified original acquisition can establish that source.
    private func confirmedReceiptLots(_ lots: [InventoryLot], maximumBytes: Int) async throws -> (ids: Set<UUID>, bytes: Int) {
        var candidates: [UUID: InventoryLot] = [:]
        for lot in lots {
            guard case .receipt(_, let key) = lot.source,
                  key.sourceEventID.hasPrefix("receipt-acquisition/") else { continue }
            guard candidates.updateValue(lot, forKey: key.orderLineID) == nil else { throw Failure.invalidProvenance }
        }
        let ids = Array(candidates.keys), limit = InventoryPersistenceLimits.pageItems
        var confirmed = Set<UUID>(), bytes = 0
        for start in stride(from: 0, to: ids.count, by: limit) {
            let page = Array(ids[start..<min(start + limit, ids.count)])
            let rows = try await store.acquisitionRows(lineIDs: page, firstRevisionOnly: true, limit: page.count)
            try requireAccess()
            for row in rows {
                bytes += row.payload.count
                guard bytes <= maximumBytes else { throw InventoryError.capacity }
                let fact = try PantryAcquisitionCodec.record(row)
                try PantryAcquisitionCodec.validateLot(fact, lot: candidates[fact.lineID])
                if case .added = fact.stock { confirmed.insert(fact.lotID) }
            }
        }
        return (confirmed, bytes)
    }

    func review(_ command: InventoryCommand, at now: Date) async throws -> Review {
        try requireAccess()
        guard command.originID == store.workspaceID else { throw Failure.wrongWorkspace }
        let before = try await load(at: now)
        return try preparedChange(command, before: before, at: now).review
    }

    private func preparedChange(_ command: InventoryCommand, before: Snapshot, at now: Date) throws
        -> (review: Review, writes: [InventoryWrite]) {
        if case .create(let seed, _) = command.change, seed.splitFromLotID != nil {
            throw InventoryError.invalid("unpairedTransfer")
        }
        let lot: InventoryLot
        let after: InventoryProjection
        var writes: [InventoryWrite]
        var splitLot: InventoryLot?
        if case let .reservation(edit) = command.change {
            guard let current = before.lots.first(where: { $0.id == command.lotID }) else { throw InventoryError.stale }
            let (claim, projection) = try edit.prepare(command: command, lots: before.lots, reservations: before.reservations,
                                                       before: before.availability, at: now)
            lot = current
            after = projection
            writes = [try PantryPersistenceCodec.write(claim, expectedRevision: edit.previousRevision)]
        } else {
            let prepared = try InventoryEngine.prepare(command, current: before.lots.first { $0.id == command.lotID }, at: now)
            lot = prepared.lot
            writes = try PantryPersistenceCodec.writes(prepared)
            var lots = before.lots.filter { $0.id != command.lotID } + [lot]
            if case .revise(let revision) = command.change, let portion = revision.portion,
               case let .split(amount, destination, child, event, observation) = portion {
                guard let free = before.availability.lots.first(where: { $0.id == lot.id })?.free,
                      amount.unit.dimension == free.unit.dimension, let moved = try amount.converted(to: free.unit), moved <= free.amount else {
                    throw InventoryError.invalid("reservationExceedsFree")
                }
                let seed = InventoryLotSeed(foodID: lot.foodID, name: lot.name,
                    source: .manual(originID: command.originID, sourceID: child), location: destination,
                    unit: lot.unit, count: .exact(free.projectedBalance(moved, named: lot.name)),
                    useFirst: lot.useFirst, observedAt: lot.confirmedAt,
                    openedAt: lot.openedAt, splitFromLotID: lot.id)
                let childCommand = InventoryCommand(id: command.id, originID: command.originID, lotID: child,
                    eventID: event, expectedRevision: nil, occurredAt: command.occurredAt, change: .create(seed, observationID: observation))
                let creation = try InventoryEngine.prepare(childCommand, current: nil, at: now)
                splitLot = creation.lot
                lots.append(creation.lot)
                writes += try PantryPersistenceCodec.writes(creation)
            }
            after = try InventoryProjection.build(originID: before.state.workspaceID,
                lots: lots, reservations: before.reservations, at: now)
            if splitLot != nil, after.allocations != before.availability.allocations {
                throw InventoryError.invalid("reservationWouldMoveOtherFood")
            }
        }
        try validateCapacity(of: writes, replacing: before)
        return (Review(command: command, before: before, proposedLot: lot, proposedAvailability: after, splitLot: splitLot), writes)
    }

    /// The original command and reviewed global revision are the durable retry input.
    /// A stale review is never silently rebased. A successful old receipt reloads today's
    /// heads rather than restoring the old proposed count over intervening changes.
    func apply(_ command: InventoryCommand, reviewedInventoryRevision: Int64, at now: Date) async throws -> Result {
        try await apply(.init(command: command, reviewedInventoryRevision: reviewedInventoryRevision), at: now)
    }

    func reviewConsumption(_ selections: [PantryConsumptionSelection], basis: InventoryState, at now: Date) async throws -> PantryConsumptionReview {
        let current = try await loadForEditing(at: now)
        guard current.state == basis else { throw PantryConsumptionFailure.stale }
        let prepared = try PantryConsumptionReview.prepare(selections, before: current, at: now)
        try validateCapacity(of: prepared.writes, replacing: current)
        return prepared.review
    }

    func apply(_ entry: PantryPendingStore.Entry, at now: Date) async throws -> Result {
        try requireAccess()
        let lease = try mutationGate?.beginWrite()
        defer { if let lease { mutationGate?.endWrite(lease) } }
        return try await applyUnlocked(entry, at: now)
    }

    private func applyUnlocked(_ entry: PantryPendingStore.Entry, at now: Date,
                               checkPending: () throws -> Void = {}) async throws -> Result {
        try requireAccess()
        try checkPending()
        let command = entry.command, reviewedInventoryRevision = entry.reviewedInventoryRevision
        guard command.originID == store.workspaceID else { throw Failure.wrongWorkspace }
        if entry.consumption != nil { try PantryPendingStore.validateArchiveEntry(entry, inventoryWorkspaceID: store.workspaceID) }
        let request = try entry.requestBytes()
        if let prior = try await store.inventoryCommittedOperation(id: command.id, request: request) {
            try requireAccess()
            return Result(receipt: prior, current: try await load(at: now), replayed: true)
        }
        let current = try await load(at: now)
        guard current.state.revision == reviewedInventoryRevision else { throw ComparisonStoreError.staleInventory }
        let writes: [InventoryWrite]
        if let consumption = entry.consumption {
            do { writes = try PantryConsumptionReview.prepare(consumption.selections, before: current, at: now, replay: entry).writes }
            catch let failure as PantryConsumptionFailure {
                // A saved, valid review can become inapplicable if protected stock changes.
                if failure == .reserved || failure == .insufficientFree { throw InventoryError.stale }
                throw failure
            }
            try validateCapacity(of: writes, replacing: current)
        } else {
            writes = try preparedChange(command, before: current, at: now).writes
        }
        let batch = InventoryBatch(workspaceID: current.state.workspaceID, operationID: command.id,
            expectedRevision: reviewedInventoryRevision, request: request, writes: writes)
        try requireAccess()
        try checkPending()
        try await PantryDigestStore.shared.beforeLotCommit(batch)
        try requireAccess()
        try checkPending()
        let receipt = try await store.commitInventory(batch, at: now)
        try requireAccess()
        return Result(receipt: receipt, current: try await load(at: now), replayed: false)
    }

    /// An editor may publish an editable snapshot only after checking the journal
    /// under the same lease as this complete read. Competing confirmations fail
    /// closed and are restored on the next load.
    func loadForEditing(at now: @autoclosure () -> Date, waitForShelfRead: Bool = false) async throws -> Snapshot {
        try requireAccess()
        guard let pendingStore else { return try await load(at: now()) }
        guard let mutationGate, pendingStore.inventoryWorkspaceID == store.workspaceID else { throw Failure.pendingUnavailable }
        let lease = waitForShelfRead ? try await mutationGate.beginShelfRead() : try mutationGate.beginExclusiveWrite()
        defer { mutationGate.endExclusiveWrite(lease) }
        try requireAccess()
        guard try pendingStore.read() == nil else { throw PantryPendingStore.Failure.occupied }
        let current = try await load(at: now())
        try requireAccess()
        guard try pendingStore.read() == nil else { throw PantryPendingStore.Failure.occupied }
        return current
    }

    func readPending() throws -> PantryPendingStore.Entry? {
        try requireAccess()
        guard let pendingStore else { return nil }
        guard pendingStore.inventoryWorkspaceID == store.workspaceID, mutationGate != nil else { throw Failure.pendingUnavailable }
        return try pendingStore.read()
    }

    /// Persist reviewed identities before the first possible database mutation.
    /// A failed atomic-write/attribute step is reconciled by readPending; never
    /// replace a possibly written intent with a newly generated command.
    func stagePending(_ command: InventoryCommand, reviewedInventoryRevision: Int64) throws -> PantryPendingStore.Entry {
        try stagePending(.init(command: command, reviewedInventoryRevision: reviewedInventoryRevision))
    }

    func stagePending(_ entry: PantryPendingStore.Entry) throws -> PantryPendingStore.Entry {
        try requireAccess()
        guard let pendingStore, let mutationGate,
              pendingStore.inventoryWorkspaceID == store.workspaceID else { throw Failure.pendingUnavailable }
        let lease = try mutationGate.beginExclusiveWrite(); defer { mutationGate.endExclusiveWrite(lease) }
        return try pendingStore.save(entry)
    }

    /// Restore/recognize before editable state. A cached intent whose journal was
    /// cleared by another model is reconciled against SQLite, never recreated.
    /// Discard proves receipt absence while the same lease excludes resumed writers.
    func recoverPending(_ expected: PantryPendingStore.Entry, at now: Date,
                        commitIfUnapplied: Bool = false, discardIfUnapplied: Bool = false) async throws -> PendingRecovery {
        try requireAccess()
        guard let pendingStore, let mutationGate,
              pendingStore.inventoryWorkspaceID == store.workspaceID,
              expected.command.originID == store.workspaceID else { throw Failure.pendingUnavailable }
        let lease = try mutationGate.beginExclusiveWrite(); defer { mutationGate.endExclusiveWrite(lease) }
        let original = try pendingStore.read()
        if let original {
            guard original.hasSameOriginal(as: expected),
                  expected.acknowledgment == nil || expected.acknowledgment == original.acknowledgment else {
                throw PantryPendingStore.Failure.operationConflict
            }
            try pendingStore.ensureProtected(expected: original)
        }
        func unchanged() throws {
            try requireAccess()
            guard try pendingStore.read() == original else { throw PantryPendingStore.Failure.operationConflict }
        }
        let request = try expected.requestBytes()
        let receipt = try await store.inventoryCommittedOperation(id: expected.operationID, request: request)
        try unchanged()
        if let receipt {
            let current = try await load(at: now)
            try unchanged()
            return .committed(original, Result(receipt: receipt, current: current, replayed: true))
        }
        guard expected.acknowledgment == nil, original?.acknowledgment == nil else {
            throw PantryPendingStore.Failure.operationConflict
        }
        guard let original else {
            let current = try await load(at: now)
            try unchanged()
            return .cleared(current)
        }
        if discardIfUnapplied {
            try unchanged()
            try pendingStore.discardUnapplied(expected: original)
            let current = try await load(at: now)
            try requireAccess()
            guard try pendingStore.read() == nil else { throw PantryPendingStore.Failure.operationConflict }
            return .cleared(current)
        }
        if commitIfUnapplied {
            let result = try await applyUnlocked(original, at: now, checkPending: unchanged)
            try unchanged()
            return .committed(original, result)
        }
        let current = try await load(at: now)
        try unchanged()
        return .waiting(original, current)
    }

    /// Only after the model adopts current state, persist recognition before
    /// cleanup. A failed removal retains the acknowledged exact original intent.
    func finishPendingAdoption(_ expected: PantryPendingStore.Entry, result: Result) throws {
        try requireAccess()
        guard let pendingStore, let mutationGate,
              pendingStore.inventoryWorkspaceID == store.workspaceID else { throw Failure.pendingUnavailable }
        let lease = try mutationGate.beginExclusiveWrite(); defer { mutationGate.endExclusiveWrite(lease) }
        let acknowledged = try pendingStore.acknowledgeAdoption(expected: expected, receipt: result.receipt,
                                                              currentInventoryRevision: result.current.state.revision)
        try requireAccess()
        try pendingStore.clearAcknowledged(expected: acknowledged)
        try requireAccess()
    }

    /// Shared by single-food edits and atomic shopping deltas. Call after validating
    /// the proposed graph and before committing against this exact global revision.
    /// Observation/source rows are append-only; mutable heads replace their old bytes.
    func validateCapacity(of writes: [InventoryWrite], replacing snapshot: Snapshot, additionalPayloadBytes: Int = 0) throws {
        try requireAccess()
        guard snapshot.state.workspaceID == store.workspaceID else { throw Failure.wrongWorkspace }
        var seen = Set<InventoryRecordKey>()
        var bytes = snapshot.loadedPayloadBytes + additionalPayloadBytes
        var observations = snapshot.observationCount
        var lots = snapshot.lots.count
        var reservations = snapshot.reservations.count
        for write in writes {
            let record = write.record
            guard seen.insert(record.key).inserted else { throw InventoryError.duplicateIdentity }
            switch record.key.kind {
            case .lot:
                let old = snapshot.lotPayloadBytes[record.key.id]
                bytes += record.payload.count - (old ?? 0)
                if old == nil { lots += 1 }
            case .reservation:
                let old = snapshot.reservationPayloadBytes[record.key.id]
                bytes += record.payload.count - (old ?? 0)
                if old == nil { reservations += 1 }
            case .observation:
                guard write.expectedRevision == 0 else { throw Failure.invalidProvenance }
                observations += 1
                bytes += record.payload.count
            case .sourceLink:
                guard write.expectedRevision == 0 else { throw Failure.invalidProvenance }
                bytes += record.payload.count
            case .event, .intent: break
            }
        }
        guard observations <= limits.observations, bytes <= limits.payloadBytes,
              lots <= InventoryProjection.maximumLots,
              reservations <= InventoryProjection.maximumReservations else { throw InventoryError.capacity }
    }

    private func records(_ kind: InventoryRecordKind, maximum: Int, maximumBytes: Int) async throws -> [InventoryRecord] {
        var result: [InventoryRecord] = []
        var cursor: UUID?
        var bytes = 0
        while true {
            let page = try await store.inventoryRecords(kind: kind, after: cursor, limit: InventoryPersistenceLimits.pageItems)
            try requireAccess()
            bytes += page.reduce(0) { $0 + $1.payload.count }
            guard result.count + page.count <= maximum, bytes <= maximumBytes else { throw InventoryError.capacity }
            result.append(contentsOf: page)
            guard page.count == InventoryPersistenceLimits.pageItems else { return result }
            cursor = page.last?.key.id
        }
    }

    private func visitEvents(_ lot: InventoryLot, bytes: inout Int, count: inout Int,
                             visit: (InventoryEvent) throws -> Void) async throws {
        var cursor: UUID?
        while true {
            let page = try await store.inventoryRecords(kind: .event, lotID: lot.id, after: cursor, limit: InventoryPersistenceLimits.pageItems)
            try requireAccess()
            for record in page {
                bytes += record.payload.count
                count += 1
                guard bytes <= limits.payloadBytes, count <= limits.observations else { throw InventoryError.capacity }
                let event = try JSONDecoder().decode(InventoryEvent.self, from: record.payload)
                guard record.payloadVersion == 1, record.revision == 1, event.id == record.key.id, event.lotID == lot.id,
                      event.originID == originID, record.lotID == lot.id, (1...lot.revision).contains(event.revision),
                      event.occurredAt.timeIntervalSinceReferenceDate.isFinite else { throw Failure.invalidProvenance }
                try visit(event)
            }
            guard page.count == InventoryPersistenceLimits.pageItems else { break }
            cursor = page.last?.key.id
        }
    }

    struct InitialPlacement: Equatable {
        let location: InventoryLocation
        let addedAt: Date
        let observationID: UUID
        var namedPlace: InventoryNamedPlace? = nil
    }

    /// A migrated unknown baseline has an observation but may have no physical
    /// create event. A later move must not provide the original location.
    func initialPlacement(of lot: InventoryLot, basis: InventoryState) async throws -> InitialPlacement? {
        try requireAccess()
        guard lot.count == .unknown, basis.workspaceID == originID, basis.active,
              lot.source.originID == originID, try await store.inventoryState() == basis else { return nil }
        var bytes = 0, count = 0
        var placement: InitialPlacement?
        try await visitEvents(lot, bytes: &bytes, count: &count) { event in
            guard event.revision == 1, case .create(let seed, let observationID) = event.change,
                  observationID == lot.observationID, seed.count == .unknown, seed.source == lot.source else { return }
            placement = InitialPlacement(location: seed.location, addedAt: event.occurredAt, observationID: observationID, namedPlace: seed.namedPlace)
        }
        let final = try await store.inventoryState()
        try requireAccess()
        return final == basis ? placement : nil
    }

    func discardHistory(foodID: UUID, basis: InventoryState, at now: Date) async throws -> [PantryDiscardRow] {
        let current = try await loadForEditing(at: now)
        return try await discardHistory(foodIDs: [foodID], in: current, basis: basis)
    }

    /// Shopping already has a complete pantry read. Resolve all matching products
    /// together, with the same undo rules and read limits as the history screen.
    func discardHistory(foodIDs: Set<UUID>, in current: Snapshot, basis: InventoryState) async throws -> [PantryDiscardRow] {
        try requireAccess()
        guard current.state == basis, basis.active, basis.workspaceID == originID,
              try readPending() == nil, try await store.inventoryState() == basis else { throw PantryConsumptionFailure.stale }
        var rows: [PantryDiscardRow] = []
        var undone = Set<UUID>()
        var bytes = 0, count = 0
        for lot in current.lots where foodIDs.contains(lot.foodID) && (lot.discardedTimes ?? 0) > 0 {
            try Task.checkCancellation()
            try requireAccess()
            if let archived = try await archivedActions?(lot) {
                try requireAccess()
                guard count <= limits.observations - archived.discards.count else { throw InventoryError.capacity }
                count += archived.discards.count
                rows += archived.discards
            }
            try await visitEvents(lot, bytes: &bytes, count: &count) { event in
                guard case .revise(let edit) = event.change else { return }
                switch edit.portion {
                case let .discard(amount, reason):
                    rows.append(.init(id: event.id, lotID: lot.id, date: event.occurredAt, amount: amount, reason: reason))
                case .undoDiscard(let id): undone.insert(id)
                default: break
                }
            }
        }
        guard try await store.inventoryState() == basis, try readPending() == nil else { throw PantryConsumptionFailure.stale }
        try requireAccess()
        guard Set(rows.map(\.id)).count == rows.count else { throw Failure.invalidProvenance }
        return rows.filter { !undone.contains($0.id) }.sorted { ($0.date, $0.id.uuidString) > ($1.date, $1.id.uuidString) }
    }

    func usageHistory(lotID: UUID, basis: InventoryState) async throws -> [PantryUsageHistoryRow] {
        try requireAccess()
        guard basis.workspaceID == originID, basis.active, try await store.inventoryState() == basis else {
            throw PantryConsumptionFailure.stale
        }
        try requireAccess()
        guard let head = try await store.inventoryRecord(.init(.lot, lotID)) else { throw PantryConsumptionFailure.stale }
        try requireAccess()
        let lot = try PantryPersistenceCodec.lot(head)
        guard lot.source.originID == originID else { throw Failure.wrongWorkspace }
        let cooked = try await cookUsageHistory(lotID: lotID, basis: basis)
        var bytes = 0, count = 0
        let history = try await usageRows(for: lot, cooked: cooked[lotID] ?? [], bytes: &bytes, count: &count)
        let final = try await store.inventoryState()
        try requireAccess()
        guard final == basis else { throw PantryConsumptionFailure.stale }
        return history
    }

    /// Resolve the latest explicit use for each batch from the same evidence as
    /// its detail screen. Read cook corrections and undo once for the whole shelf.
    func latestUses(in snapshot: Snapshot) async throws -> [PantryBatchUse] {
        try requireAccess()
        let basis = snapshot.state
        guard basis.workspaceID == originID, basis.active, try await store.inventoryState() == basis else {
            throw PantryConsumptionFailure.stale
        }
        let cooked = try await cookUsageHistory(lotID: nil, basis: basis)
        var bytes = 0, count = 0
        var result: [PantryBatchUse] = []
        for lot in snapshot.lots {
            try Task.checkCancellation()
            let rows = try await usageRows(for: lot, cooked: cooked[lot.id] ?? [], bytes: &bytes, count: &count)
            if let latest = rows.first { result.append(.init(lot: lot, row: latest)) }
        }
        let final = try await store.inventoryState()
        try requireAccess()
        guard final == basis else { throw PantryConsumptionFailure.stale }
        return result.sorted { ($0.row.occurredAt, $0.row.id.uuidString) > ($1.row.occurredAt, $1.row.id.uuidString) }
    }

    private func usageRows(for lot: InventoryLot, cooked: [PantryUsageHistoryRow], bytes: inout Int, count: inout Int) async throws -> [PantryUsageHistoryRow] {
        try requireAccess()
        let archived = try await archivedActions?(lot).usage ?? []
        try requireAccess()
        var history = cooked + archived
        try await visitEvents(lot, bytes: &bytes, count: &count) { event in
            history += try PantryUsageHistoryRow.entries(from: event)
        }
        guard Set(history.map(\.id)).count == history.count else { throw Failure.invalidProvenance }
        return history.sorted { ($0.occurredAt, $0.id.uuidString) > ($1.occurredAt, $1.id.uuidString) }
    }

    func pricePage(after prior: PantryPricePage? = nil) async throws -> PantryPricePage {
        try requireAccess()
        try Task.checkCancellation()
        let state = try await store.inventoryState()
        try requireAccess()
        guard state.active, prior.map({ $0.state == state }) ?? true else { throw PantryReceiptError.stale }
        let limit = 25
        let prices = prior == nil || prior?.nextStandalone != nil
            ? try await store.priceRows(after: prior?.nextStandalone, limit: limit + 1) : []
        try requireAccess()
        let receipts = prior == nil || prior?.nextReceipt != nil
            ? try await store.acquisitionRows(currentOnly: true, after: prior?.nextReceipt, limit: limit + 1) : []
        try requireAccess()
        let pricePage = prices.prefix(limit)
        let receiptPage = receipts.prefix(limit)
        let decoded = try await Self.decodePriceRows(pricePage, receipts: receiptPage)
        // A correction or erasure can commit while the page is being decoded.
        try requireAccess()
        let current = try await store.inventoryState()
        try requireAccess()
        try Task.checkCancellation()
        guard current == state else { throw PantryReceiptError.stale }
        return .init(standalone: decoded.standalone, receipts: decoded.receipts,
                     nextStandalone: prices.count > limit ? pricePage.last : nil,
                     nextReceipt: receipts.count > limit ? receiptPage.last?.id : nil, state: state)
    }

    @concurrent private static func decodePriceRows(_ prices: ArraySlice<InventoryPriceRow>,
                                                    receipts: ArraySlice<InventoryAcquisitionRow>) async throws
        -> (standalone: [PrivatePriceEvidence], receipts: [PrivatePriceEvidence]) {
        let standalone = try prices.map { row in
            try Task.checkCancellation()
            return try PantryPriceCodec.evidence(row)
        }
        let paid = try receipts.map { row in
            try Task.checkCancellation()
            return try PrivatePriceEvidence(receipt: PantryAcquisitionCodec.record(row))
        }
        return (standalone, paid)
    }

    func verifyPriceSource(_ value: PrivatePriceEvidence, expected: InventoryState) async throws {
        try requireAccess()
        let current: PrivatePriceEvidence
        if case .paidReceipt = value.source {
            guard let row = try await store.acquisitionRows(lineIDs: [value.id], latestForLine: true, limit: 1).first else {
                throw PantryReceiptError.stale
            }
            current = try .init(receipt: PantryAcquisitionCodec.record(row))
        } else {
            guard let row = try await store.priceRows(id: value.id, limit: 1).first else { throw PantryReceiptError.stale }
            current = try PantryPriceCodec.evidence(row)
        }
        try requireAccess()
        guard current == value, try await store.inventoryState() == expected else { throw PantryReceiptError.stale }
        try requireAccess()
    }

    func recordedPriceRevision(_ current: PrivatePriceEvidence, revision: Int64, expected: InventoryState) async throws -> PrivatePriceEvidence {
        try requireAccess()
        guard expected.active, expected.workspaceID == originID, revision > 0, revision <= current.revision else {
            throw PantryReceiptError.stale
        }
        let result: PrivatePriceEvidence
        if case .paidReceipt(let receipt) = current.source {
            guard let row = try await store.acquisitionRows(receiptID: receipt.receiptID, lineIDs: [current.id], revision: revision, limit: 1).first else { throw PantryReceiptError.stale }
            result = try PrivatePriceEvidence(receipt: PantryAcquisitionCodec.record(row))
        } else {
            guard let row = try await store.priceRows(id: current.id, revision: revision, latestOnly: false, limit: 1).first else { throw PantryReceiptError.stale }
            result = try PantryPriceCodec.evidence(row)
        }
        guard try await store.inventoryState() == expected else { throw PantryReceiptError.stale }
        try requireAccess()
        return result
    }

    func priceAdjustments(for id: UUID, expected: InventoryState) async throws -> [PrivatePriceEvidence] {
        try requireAccess()
        var result: [PrivatePriceEvidence] = []
        var cursor: InventoryPriceRow?
        var bytes = 0
        repeat {
            let page = try await store.priceRows(adjustmentsFor: id, after: cursor)
            try requireAccess()
            for row in page {
                bytes += row.payload.count
                guard bytes <= limits.payloadBytes, result.count < limits.observations else { throw InventoryError.capacity }
                result.append(try PantryPriceCodec.evidence(row))
            }
            cursor = page.count == 100 ? page.last : nil
        } while cursor != nil
        guard try await store.inventoryState() == expected else { throw PantryReceiptError.stale }
        try requireAccess()
        return result
    }

    func savePrice(_ evidence: PrivatePriceEvidence, expected: InventoryState, at now: Date) async throws {
        try requireAccess()
        guard expected.active, expected.workspaceID == originID else { throw PantryReceiptError.stale }
        try evidence.validateForRecording()
        let row = try PantryPriceCodec.row(evidence)
        let existing = try await store.priceRows(id: row.id, limit: 1)
        try requireAccess()
        if let image = evidence.shelfImage, evidence.revision == 1, let saved = try existing.first.map(PantryPriceCodec.evidence),
           saved.shelfImage?.printed.shelfID == image.printed.shelfID { throw PantryPriceError.imageAlreadySaved }
        if existing.first == row { return }
        guard (existing.first?.revision ?? 0) < Int64.max, (existing.first?.revision ?? 0) + 1 == row.revision else { throw PantryReceiptError.stale }
        if let previous = try existing.first.map(PantryPriceCodec.evidence) {
            guard previous.source == evidence.source, previous.foodID == evidence.foodID,
                  previous.linkedLotID == evidence.linkedLotID else { throw PantryReceiptError.invalid }
            guard !evidence.hasSameRecordedDetails(as: previous) else { throw PantryPriceError.unchanged }
        }
        if case .adjustment(let target, _, let kind) = evidence.source {
            let paid: PrivatePriceEvidence
            if let standalone = try await store.priceRows(id: target, limit: 1).first {
                paid = try PantryPriceCodec.evidence(standalone)
            } else {
                try requireAccess()
                guard let receipt = try await store.acquisitionRows(lineIDs: [target], latestForLine: true, limit: 1).first else {
                    throw PantryReceiptError.stale
                }
                paid = try .init(receipt: PantryAcquisitionCodec.record(receipt))
            }
            try requireAccess()
            try evidence.validateAdjustmentTarget(paid)
            guard let paidAmount = paid.amountMinor else { throw PantryReceiptError.stale }
            if kind != .unallocatedCredit {
                let current = try await priceAdjustments(for: target, expected: expected)
                let net = try paid.netAmount(adjustments: current.filter { $0.id != evidence.id } + [evidence])
                guard let net, (0...paidAmount).contains(net) else { throw PantryReceiptError.invalid }
            }
        }
        let id = ReceiptAcquisition.identity(["price-evidence", originID.uuidString, row.id.uuidString, String(row.revision)])
        let batch = InventoryBatch(workspaceID: originID, operationID: id, expectedRevision: expected.revision,
                                   request: Data(SHA256.hash(data: row.payload)), price: row)
        try await commitReviewedBatch(batch, workspaceID: expected.workspaceID, revision: expected.revision, at: now)
    }

    func staplePreferences() async throws -> StaplePromptPreferences {
        try requireAccess()
        guard let persona = aliasPersonaID else { throw Failure.unauthorized }
        let value = try await store.staplePreferences(persona: persona)
        try requireAccess()
        return value
    }

    func setStaplePrompts(_ enabled: Bool, expected: UUID?) async throws {
        try requireAccess()
        guard let persona = aliasPersonaID else { throw Failure.unauthorized }
        try await store.setStaplePrompts(enabled, persona: persona, expectedRevision: expected)
        try requireAccess()
    }

    func answerStaple(_ answer: StaplePromptAnswer, prompt: StaplePrompt, revision: UUID, expected: InventoryState) async throws {
        try requireAccess()
        guard let persona = aliasPersonaID, expected.workspaceID == originID else { throw Failure.unauthorized }
        try await store.answerStaplePrompt(answer, foodID: prompt.id, sourceID: prompt.latestAcquisitionID,
            persona: persona, expectedRevision: revision, inventoryRevision: expected.revision)
        try requireAccess()
    }

    func staplePurchases(expected: InventoryState) async throws -> [ReceiptAcquisition] {
        try requireAccess()
        guard aliasPersonaID != nil, expected.workspaceID == originID,
              try await store.inventoryState() == expected else { throw Failure.inconsistentSnapshot }
        var purchases: [ReceiptAcquisition] = []
        var remainingBytes = limits.payloadBytes
        var cursor: UUID?
        repeat {
            try requireAccess()
            try Task.checkCancellation()
            let rows = try await store.acquisitionRows(firstRevisionOnly: true, after: cursor, limit: 200)
            remainingBytes -= rows.reduce(0) { $0 + $1.payload.count }
            guard remainingBytes >= 0, purchases.count + rows.count <= limits.observations else { throw InventoryError.capacity }
            let page = try await Self.decodeAcquisitions(rows)
            purchases.append(contentsOf: page)
            cursor = rows.count == 200 ? rows.last?.id : nil
        } while cursor != nil
        guard try await store.inventoryState() == expected else { throw Failure.inconsistentSnapshot }
        try requireAccess()
        return purchases
    }

    @concurrent private static func decodeAcquisitions(_ rows: [InventoryAcquisitionRow]) async throws -> [ReceiptAcquisition] {
        try Task.checkCancellation()
        return try rows.map { row in
            try Task.checkCancellation()
            return try PantryAcquisitionCodec.record(row)
        }
    }

    func weeklyPurchaseReview(_ baseline: WeeklyCostBaseline, pickup: ReceiptAcquisition.SavedPickup,
                              fragments: Set<ReceiptKey>, expected: InventoryState) async throws -> WeeklyPurchaseReview {
        try requireAccess()
        guard pickup.originID == originID, expected.workspaceID == originID,
              try await store.inventoryState() == expected else { throw Failure.inconsistentSnapshot }
        var purchases: [ReceiptAcquisition] = []
        var credits: [PrivatePriceEvidence] = []
        var cursor: UUID?
        var bytes = 0
        repeat {
            try Task.checkCancellation()
            let page = try await store.acquisitionRows(after: cursor, limit: 100)
            try requireAccess()
            for row in page {
                let acquisition = try PantryAcquisitionCodec.record(row)
                guard acquisition.savedPickup == pickup, acquisition.documentLine?.stage != .order else { continue }
                bytes += row.payload.count
                guard bytes <= limits.payloadBytes, purchases.count < limits.observations else { throw InventoryError.capacity }
                purchases.append(acquisition)

            }
            cursor = page.count == 100 ? page.last?.id : nil
        } while cursor != nil
        guard try await store.inventoryState() == expected else { throw Failure.inconsistentSnapshot }
        try requireAccess()
        for lineID in Set(purchases.map(\.lineID)) {
            try Task.checkCancellation()
            credits += try await priceAdjustments(for: lineID, expected: expected)
            guard credits.count <= limits.observations else { throw InventoryError.capacity }
        }
        return try WeeklyPurchaseReview(baseline: baseline, pickup: pickup, fragments: fragments, receipts: purchases, adjustments: credits)
    }

    func acquisitionHistory(receiptID: UUID? = nil, after: UUID? = nil, limit: Int = 30) async throws -> [ReceiptAcquisition] {
        try requireAccess()
        try Task.checkCancellation()
        let rows = try await store.acquisitionRows(receiptID: receiptID, after: after, limit: limit)
        try requireAccess()
        let page = try await Self.decodeAcquisitions(rows)
        try requireAccess()
        try Task.checkCancellation()
        return page
    }

    func reviewReceipt(_ draft: ReceiptImportDraft, expected: InventoryState, at now: Date) async throws -> PantryReceiptReview {
        let before = try await loadForEditing(at: now)
        guard before.state == expected else { throw PantryReceiptError.stale }
        guard draft.workspaceID == originID, draft.dateConfirmed, draft.purchaseDate <= now,
              draft.purchaseTimeZone == nil || draft.purchaseDay != nil,
              !draft.merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw PantryReceiptError.invalid }
        let selected = draft.selectedLines
        guard (1...ReceiptImportDraft.selectionLimit).contains(selected.count), Set(selected.map(\.ordinal)).count == selected.count else { throw PantryReceiptError.selection }
        if let issue = draft.firstAmountCorrection { throw issue }
        var matched = Set<UUID>()
        for identity in draft.evidenceIdentities {
            if let id = try await store.acquisitionReceiptID(for: identity) { matched.insert(id) }
            try requireAccess()
        }
        guard matched.count < 2 else { throw PantryReceiptError.changedEvidence }
        let recognition = ReceiptRecognition(draft: draft, persona: aliasPersonaID, revision: expected.revision)
        let plan = try await rescanPlan(draft, recognition: recognition, exact: matched.first)
        try requireAccess()
        let receiptID = plan.receipt
        if draft.lines.contains(where: { $0.treatment != .skip && $0.appliedAlias != nil }) {
            let allowed = try await receiptAliases(merchant: draft.merchant, language: draft.language)
            for line in draft.lines where line.treatment != .skip {
                guard let alias = line.appliedAlias else { continue }
                guard allowed.contains(alias), alias.product == line.name,
                      ReceiptImportDraft.containsWording(alias.wording, in: line.original) else { throw PantryReceiptError.stale }
            }
        }
        var prior: [UUID: ReceiptAcquisition] = [:], cursor: UUID?
        repeat {
            let page = try await acquisitionHistory(receiptID: receiptID, after: cursor, limit: 200)
            for value in page where value.revision == 1 {
                prior[value.lineID] = value
            }
            cursor = page.count == 200 ? page.last?.id : nil
        } while cursor != nil
        var source = draft
        if let old = prior.values.first {
            if plan.document != nil {
                guard ReceiptRecognition.normalize(old.merchant) == ReceiptRecognition.normalize(draft.merchant) else { throw PantryReceiptError.changedEvidence }
                source.merchant = old.merchant
            }
            // Exact document/reference identification precedes this comparison.
            // Legacy rows retain their original instant and unknown local day.
            let linkedLegacyDocument = old.purchaseDay == nil && plan.document != nil
            guard linkedLegacyDocument || old.matchesPurchaseDate(draft.purchaseDate, day: draft.purchaseDay) else {
                throw PantryReceiptError.changedEvidence
            }
            source.purchaseDate = old.purchaseDate
            source.purchaseTimeZone = old.purchaseDay.flatMap { TimeZone(identifier: $0.timeZoneIdentifier) }
        }
        var facts = try source.facts(receiptID: receiptID, snapshot: before, at: now, lineDocumentID: plan.document)
        for value in prior.values {
            guard value.currency == source.currency, value.merchant == source.merchant.trimmingCharacters(in: .whitespacesAndNewlines), value.purchaseDate == source.purchaseDate, value.purchaseDay == source.purchaseDay else { throw PantryReceiptError.changedEvidence }
            if let old = value.transactionReference, let new = facts.first?.transactionReference, old != new { throw PantryReceiptError.changedEvidence }
        }
        let priorByID = Dictionary(uniqueKeysWithValues: prior.values.map { ($0.id,$0) })
        var bindings: [InventoryReceiptBinding] = []
        var writes: [InventoryWrite] = [], rows: [InventoryAcquisitionRow] = []
        var existing = Set<UUID>(), acquisitionBytes = 0
        var newPlaces: [UUID: InventoryNamedPlace] = [:]
        for (index, line) in draft.stockLines.enumerated() {
            let fact = facts[index]
            let mapped = plan.originals[line.ordinal]
            if let mapped, priorByID[mapped] == nil { throw PantryReceiptError.stale }
            if let old = mapped.flatMap({ priorByID[$0] }) ?? prior[fact.lineID] {
                // Another image of the same confirmed transaction can differ.
                // Never silently replace the original evidence or increase stock.
                let sourceName = line.sourceName?.trimmingCharacters(in: .whitespacesAndNewlines)
                // A reimport can omit an earlier spelling choice. Show the saved identity
                // and name unless this review explicitly selects a different one.
                let preservedName = line.appliedAlias == nil && sourceName == fact.name && old.foodID != old.lotID
                guard line.appliedAlias == nil || old.foodID == fact.foodID,
                      old.name == fact.name || preservedName,
                      old.originalLine == fact.originalLine || (mapped != nil && ReceiptRecognition.normalize(old.originalLine) == ReceiptRecognition.normalize(fact.originalLine)),
                      fact.orderMatch == nil || (old.orderMatch == fact.orderMatch && old.savedPickup == fact.savedPickup),
                      old.received == fact.received,
                      old.usable == fact.usable, old.currency == fact.currency, old.paidLineTotal == fact.paidLineTotal, old.stock == fact.stock,
                      old.purchaseDate == fact.purchaseDate, old.purchaseDay == fact.purchaseDay, old.merchant == fact.merchant else { throw PantryReceiptError.changedEvidence }
                if case .added = old.stock, let selected = line.namedPlace {
                    // Match the original intake. A later move never changes the earlier receipt.
                    guard let lot = before.lots.first(where: { $0.id == old.lotID }) else { throw PantryReceiptError.stale }
                    var bytes = 0, count = 0
                    var original: InventoryNamedPlace?
                    try await visitEvents(lot, bytes: &bytes, count: &count) { event in
                        if event.revision == 1, case .create(let seed, _) = event.change { original = seed.namedPlace }
                    }
                    guard original == selected else { throw PantryReceiptError.changedEvidence }
                }
                if let recognition, !plan.bound.contains(line.ordinal), plan.authorizedRows.contains(old.id) {
                    bindings.append(recognition.binding(old, ordinal: line.ordinal, additionalDocument: plan.document != nil))
                }
                facts[index] = old
                existing.insert(old.lineID)
                continue
            }
            if case .added(let location) = fact.stock {
                newPlaces[fact.lineID] = line.namedPlace
                let key = ReceiptKey(sourceEventID: "receipt-acquisition/" + fact.receiptID.uuidString, orderLineID: fact.lineID,
                    branchID: fact.merchant, segmentID: String(fact.ordinal))
                let command = InventoryCommand(id: ReceiptAcquisition.identity(["create", fact.lineID.uuidString]),
                    originID: originID, lotID: fact.lotID, eventID: ReceiptAcquisition.identity(["event", fact.lineID.uuidString]),
                    expectedRevision: nil, occurredAt: now, change: .create(.init(foodID: fact.foodID, name: fact.name,
                        source: .receipt(originID: originID, key: key), location: location, unit: fact.usable.unit,
                        count: .exact(fact.usable), observedAt: now, packageCode: line.packageCode, intakeOrdinal: line.packageCode == nil ? nil : line.ordinal,
                        namedPlace: line.namedPlace), observationID: ReceiptAcquisition.identity(["count", fact.lineID.uuidString])))
                writes += try PantryPersistenceCodec.writes(InventoryEngine.prepare(command, current: nil, at: now))
            }
            let row = try PantryAcquisitionCodec.row(fact)
            if case .added = fact.stock { acquisitionBytes += row.payload.count }
            rows.append(row)
            if let recognition { bindings.append(recognition.binding(fact, ordinal: line.ordinal, additionalDocument: plan.document != nil)) }
        }
        let putaway = try await preparePutaway(source, receiptID: receiptID, documentID: plan.document, facts: facts)
        try validateCapacity(of: writes, replacing: before, additionalPayloadBytes: acquisitionBytes)
        try requireAccess()
        guard try await store.inventoryState() == before.state else { throw PantryReceiptError.stale }
        try requireAccess()
        let id = UUID()
        let batch = rows.isEmpty && bindings.isEmpty && !putaway.changed ? nil : try InventoryBatch(workspaceID: originID, operationID: id,
            expectedRevision: expected.revision, request: Data(SHA256.hash(data: PantryAcquisitionCodec.data(
                ReceiptPutawayRequest(acquisitions: rows, bindings: bindings, review: putaway.value,
                    newPlaces: newPlaces.isEmpty ? nil : Dictionary(uniqueKeysWithValues: newPlaces.map { ($0.key.uuidString, $0.value) }))))),
            writes: writes, acquisitions: rows, receiptBindings: bindings, reviewedReceipt: putaway.changed ? putaway.value : nil)
        return .init(id: id, workspaceID: originID, revision: expected.revision, facts: facts, existing: existing, batch: batch, putaway: putaway.value, sourceDraftID: draft.draftID, newPlaces: newPlaces)
    }

    func applyReceipt(_ review: PantryReceiptReview, at now: Date) async throws {
        try requireAccess()
        if let putaway = review.putaway, putaway.header.owner != (aliasPersonaID ?? originID) {
            throw Failure.unauthorized
        }
        try await commitReviewedBatch(review.batch, workspaceID: review.workspaceID, revision: review.revision, at: now)
    }

    private func commitReviewedBatch(_ batch: InventoryBatch?, workspaceID: UUID, revision: Int64, at now: Date) async throws {
        try requireAccess()
        guard workspaceID == originID else { throw PantryReceiptError.stale }
        let lease = try mutationGate?.beginExclusiveWrite()
        defer { if let lease { mutationGate?.endExclusiveWrite(lease) } }
        try await commitReceiptHoldingLease(batch, revision: revision, at: now)
    }

    private func commitReceiptHoldingLease(_ batch: InventoryBatch?, revision: Int64, at now: Date) async throws {
        if let pendingStore, try pendingStore.read() != nil { throw Failure.pendingUnavailable }
        guard let batch else {
            guard try await store.inventoryState().revision == revision else { throw PantryReceiptError.stale }
            try requireAccess()
            return
        }
        _ = try await store.commitInventory(batch, at: now)
        try requireAccess()
    }

    var permitsPrivateReceiptDraft: Bool {
        receiptDraftOwner != nil && receiptDraftStore != nil && mutationGate != nil && (try? requireDraftAccess()) != nil
    }

    private func requireDraftAccess() throws {
        try requireAccess()
        guard UIApplication.shared.isProtectedDataAvailable else { throw Failure.unauthorized }
    }

    private func withDraftAccess<T>(_ operation: (ProtectedReceiptDraftStore, ProtectedReceiptDraftStore.Scope) async throws -> T) async throws -> T {
        try requireDraftAccess()
        guard let receiptDraftStore, let receiptDraftOwner, let mutationGate else { throw Failure.unauthorized }
        let lease = try mutationGate.beginExclusiveWrite()
        defer { mutationGate.endExclusiveWrite(lease) }
        let value = try await operation(receiptDraftStore, .init(origin: originID, owner: receiptDraftOwner))
        try requireDraftAccess()
        return value
    }

    /// A journal marker is written only after the shopper presses final Confirm.
    /// On recovery an exact SQLite receipt clears it; an unapplied operation returns
    /// the editable draft, with no automatic stock or paid mutation.
    private func reconcileDraft(_ drafts: ProtectedReceiptDraftStore, scope: ProtectedReceiptDraftStore.Scope) async throws -> SavedReceiptDraft? {
        guard let entry = try drafts.read(scope) else { return nil }
        guard let pending = entry.finishing else { return entry.draft }
        let committed = try await store.inventoryCommittedOperation(id: pending.operation, request: pending.request)
        try requireDraftAccess()
        if committed != nil {
            try drafts.remove(scope, revision: entry.draft.revision, finishing: pending)
            return nil
        }
        try drafts.mark(scope, revision: entry.draft.revision, expected: pending, next: nil)
        return entry.draft
    }

    func savedReceiptDraft() async throws -> SavedReceiptDraft? {
        try await withDraftAccess { drafts, scope in try await reconcileDraft(drafts, scope: scope) }
    }

    func saveReceiptDraft(_ payload: SavedReceiptDraft.Payload, replacing revision: UUID?) async throws -> SavedReceiptDraft {
        try await withDraftAccess { drafts, scope in
            _ = try await reconcileDraft(drafts, scope: scope)
            try requireDraftAccess()
            return try drafts.replace(payload, expected: revision, scope: scope)
        }
    }

    func discardReceiptDraft(revision: UUID) async throws {
        try await withDraftAccess { drafts, scope in
            guard let current = try await reconcileDraft(drafts, scope: scope), current.revision == revision else { throw ProtectedReceiptDraftStore.Failure.changed }
            try requireDraftAccess()
            try drafts.remove(scope, revision: revision)
        }
    }

    func applyReceipt(_ review: PantryReceiptReview, finishingDraft revision: UUID, at now: Date) async throws {
        try await withDraftAccess { drafts, scope in
            guard review.workspaceID == scope.origin, review.sourceDraftID != nil,
                  review.putaway.map({ $0.header.owner == (aliasPersonaID ?? originID) }) ?? true else { throw Failure.unauthorized }
            if let batch = review.batch,
               try await store.inventoryCommittedOperation(id: batch.operationID, request: batch.request) != nil {
                try requireDraftAccess()
                let pending = ProtectedReceiptDraftStore.Pending(operation: batch.operationID, request: batch.request)
                if let entry = try drafts.read(scope), entry.draft.revision == revision, entry.finishing == pending {
                    try drafts.remove(scope, revision: revision, finishing: pending)
                }
                return
            }
            try requireDraftAccess()
            guard let saved = try await reconcileDraft(drafts, scope: scope), saved.revision == revision,
                  saved.payload.sourceID == review.sourceDraftID else { throw ProtectedReceiptDraftStore.Failure.changed }
            try requireDraftAccess()
            let pending = review.batch.map { ProtectedReceiptDraftStore.Pending(operation: $0.operationID, request: $0.request) }
            if let pending { try drafts.mark(scope, revision: revision, expected: nil, next: pending) }
            try await commitReceiptHoldingLease(review.batch, revision: review.revision, at: now)
            try requireDraftAccess()
            try drafts.remove(scope, revision: revision, finishing: pending)
        }
    }

    func receiptAliases(merchant: String? = nil, language: String? = nil) async throws -> [InventoryReceiptAlias] {
        try requireAccess()
        guard let aliasPersonaID else { throw Failure.unauthorized }
        let aliases = try await store.receiptAliases(personaID: aliasPersonaID, merchant: merchant, language: language)
        try requireAccess()
        return aliases
    }

    func rememberReceiptAlias(_ source: ReceiptAcquisition, wording: String, language: String, expected: InventoryState, at now: Date) async throws {
        try requireAccess()
        guard let aliasPersonaID, expected.workspaceID == originID else { throw Failure.unauthorized }
        let records = try await store.acquisitionRows(receiptID: source.receiptID, lineIDs: [source.lineID], firstRevisionOnly: true, limit: 1)
        try requireAccess()
        guard let row = records.first else { throw PantryReceiptError.stale }
        let original = try PantryAcquisitionCodec.record(row)
        let trimmed = wording.trimmingCharacters(in: .whitespacesAndNewlines)
        guard source.lotID == original.lotID, source.foodID == original.foodID, source.name == original.name,
              source.originalLine == original.originalLine, original.merchant == source.merchant,
              trimmed.unicodeScalars.contains(where: CharacterSet.letters.contains),
              ReceiptImportDraft.containsWording(trimmed, in: original.originalLine) else { throw PantryReceiptError.invalid }
        let alias = InventoryReceiptAlias(personaID: aliasPersonaID, merchant: original.merchant, language: language, wording: trimmed,
            product: original.name, foodID: original.foodID, sourceID: original.id, lotID: original.lotID)
        let prior = try await receiptAliases(merchant: original.merchant, language: language)
        if let existing = prior.first(where: { InventoryReceiptAlias.key($0.wording) == InventoryReceiptAlias.key(trimmed) }) {
            guard try await store.inventoryState() == expected else { throw PantryReceiptError.stale }
            try requireAccess()
            guard existing.foodID == alias.foodID, existing.product == alias.product else { throw PantryReceiptError.changedEvidence }
            return
        }
        try await editReceiptAlias(.remember(alias), expected: expected, at: now)
    }

    func forgetReceiptAliases(_ aliases: [InventoryReceiptAlias], expected: InventoryState, at now: Date) async throws {
        try requireAccess()
        guard let aliasPersonaID, aliases.allSatisfy({ $0.personaID == aliasPersonaID }) else { throw Failure.unauthorized }
        try await editReceiptAlias(.forget(personaID: aliasPersonaID, ids: aliases.map(\.id)), expected: expected, at: now)
    }

    private func editReceiptAlias(_ edit: InventoryReceiptAliasEdit, expected: InventoryState, at now: Date) async throws {
        let id = UUID()
        let request = try Data(SHA256.hash(data: PantryAcquisitionCodec.data(edit)))
        let batch = InventoryBatch(workspaceID: originID, operationID: id, expectedRevision: expected.revision, request: request, aliasEdit: edit)
        try await commitReviewedBatch(batch, workspaceID: expected.workspaceID, revision: expected.revision, at: now)
    }

    func latestReceiptRevision(_ original: ReceiptAcquisition) async throws -> ReceiptAcquisition {
        try requireAccess()
        let rows = try await store.acquisitionRows(receiptID: original.receiptID, lineIDs: [original.lineID], latestForLine: true, limit: 1)
        try requireAccess()
        guard let row = rows.first else { throw PantryReceiptError.stale }
        return try PantryAcquisitionCodec.record(row)
    }

    func correctPaidTotal(_ original: ReceiptAcquisition, total: Money?, state: InventoryState, at now: Date) async throws {
        try requireAccess()
        let corrected = try original.correctingPaidTotal(total)
        let latest = try await latestReceiptRevision(original)
        guard latest == original || latest == corrected else { throw PantryReceiptError.stale }
        let row = try PantryAcquisitionCodec.row(corrected)
        let batch = try InventoryBatch(workspaceID: state.workspaceID, operationID: corrected.id,
            expectedRevision: state.revision, request: PantryAcquisitionCodec.data(corrected), writes: [], acquisitions: [row])
        try await applyReceipt(.init(id: corrected.id, workspaceID: state.workspaceID, revision: state.revision,
            facts: [corrected], existing: [], batch: batch), at: now)
    }

    var permitsReceiptSource: Bool { authorize() }

    func withSharedReceiptScope<T>(waitForShelfRead: Bool = false, _ operation: (SharedCaptureInbox, SharedReceiptScope) async throws -> T) async throws -> T {
        try requireAccess()
        guard let aliasPersonaID, let gate = mutationGate else { throw Failure.unauthorized }
        let lease = waitForShelfRead ? try await gate.beginShelfRead() : try gate.beginExclusiveWrite()
        defer { gate.endExclusiveWrite(lease) }
        try Task.checkCancellation()
        try requireAccess()
        guard try await store.inventoryOriginRetirement() == nil, try await store.inventoryState().active else { throw Failure.inactive }
        try requireAccess()
        let inbox = try PrivateReceiptInbox.open()
        let result = try await operation(inbox, .init(origin: originID, persona: aliasPersonaID))
        try requireAccess()
        return result
    }

    func withPrivateDeliveryScope<T>(_ action: (ComparisonStore, UUID) async throws -> T) async throws -> T {
        try requireAccess()
        guard let aliasPersonaID, let gate = mutationGate else { throw Failure.unauthorized }
        let lease = try gate.beginExclusiveWrite()
        defer { gate.endExclusiveWrite(lease) }
        let result = try await action(store, aliasPersonaID)
        try requireAccess()
        return result
    }

    func requireAccess() throws {
        guard authorize() else { throw Failure.unauthorized }
        guard (1...ReadLimits.standard.payloadBytes).contains(limits.payloadBytes),
              (1...ReadLimits.standard.observations).contains(limits.observations) else {
            throw InventoryError.invalid("readLimits")
        }
    }
}

extension PantryRepository {
    func applyOrganization(_ edits: [PantryOrganizationEdit], basis: InventoryState, at now: Date) async throws {
        let before = try await loadForEditing(at: now)
        guard before.state == basis, !edits.isEmpty, edits.count <= 64,
              Set(edits.map(\.id)).count == edits.count else { throw InventoryError.stale }
        let lots = Dictionary(uniqueKeysWithValues: before.lots.map { ($0.id, $0) })
        var writes: [InventoryWrite] = []
        for edit in edits {
            try edit.validate(origin: originID)
            let command = InventoryCommand(id: UUID(), originID: originID, lotID: edit.id, eventID: UUID(),
                expectedRevision: edit.revision, occurredAt: now, change: edit.change)
            writes += try PantryPersistenceCodec.writes(InventoryEngine.prepare(command, current: lots[edit.id], at: now))
        }
        try validateCapacity(of: writes, replacing: before)
        let id = UUID()
        let batch = InventoryBatch(workspaceID: originID, operationID: id, expectedRevision: basis.revision,
            request: Data(SHA256.hash(data: try PantryAcquisitionCodec.data(writes))), writes: writes)
        try await commitReviewedBatch(batch, workspaceID: originID, revision: basis.revision, at: now)
    }
}
