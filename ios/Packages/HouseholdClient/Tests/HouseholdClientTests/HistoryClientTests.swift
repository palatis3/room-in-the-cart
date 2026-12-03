import XCTest
@testable import HouseholdClient

extension HouseholdClientTests {
    private var historyShop: String { "00000000-0000-4000-8000-000000000041" }
    private var historyPeriod: String { "00000000-0000-4000-8000-000000000042" }
    private var historyDate: String { "2026-11-03T00:00:00.000Z" }
    private func historyObservation(id: String = UUID().uuidString.lowercased()) throws -> HistoryPriceObservation {
        try .init(id: id, shopId: historyShop, itemName: "  Rice  ", packLabel: "2 × 500 g", usablePack: nil,
                  price: .bounded(lowerMinor: 200, upperMinor: 300, reason: "  Entered estimate  "), store: "Store", branch: "Branch",
                  channel: .warehouse, mode: .inStore, eligibility: "", observedAt: historyDate, sourceText: "Entered shelf text", sourceLocale: "en-US")
    }
    private func historyPlan(reservations: [HistoryFutureReservation] = []) throws -> HistoryBudgetPeriod {
        try .init(id: historyPeriod, title: "  November plan  ", startsAt: "2026-11-01T00:00:00Z", endsAt: "2026-11-15T00:00:00Z", timeZoneId: "America/New_York",
                  shopBudgetMinor: 10_000, alreadyExcludedReserveMinor: 1000, shopIds: [historyShop], reservations: reservations, reviewedCompleteAt: nil)
    }
    private func historySubtotal(includesShop: Bool = true) -> HistoryPermittedSubtotal {
        let value = includesShop ? 100 : 0
        let range = HistoryMoneyRange(lowerMinor: value, upperMinor: value)
        let zero = HistoryMoneyRange(lowerMinor: 0, upperMinor: 0)
        let shop = HistoryShopBudgetSummary(shopId: historyShop, sourceVersion: .init(shopRevision: 3, authorityEpoch: 2, financialRevision: 4),
            postedNetMinor: 100, pendingCreditsMinor: 0, includedCreditsMinor: 0, paymentHoldsMinor: 0, expectedUnpaid: zero, projectedCommitment: range, reconciledEntered: true)
        return .init(shops: includesShop ? [shop] : [], postedNetMinor: value, pendingCreditsMinor: 0, includedCreditsMinor: 0, paymentHoldsMinor: 0, expectedUnpaid: zero, projectedCommitment: range)
    }
    private func historyComplete(revision: Int = 1) throws -> HistoryPeriodResponse {
        .complete(.init(periodId: historyPeriod, revision: revision, period: try historyPlan(), permitted: historySubtotal(), futureReservedMinor: 0,
                        remaining: .init(minimumMinor: 9900, maximumMinor: 9900), reconciledEnteredPeriod: false))
    }
    private func historyBootstrap() throws -> Data {
        // Owning a past shop does not require being the currently selected active shopper.
        try JSONSerialization.data(withJSONObject: ["household": ["id": household, "label": "Home"], "memberId": member,
            "role": "contributor", "shopId": NSNull(), "enrolled": true, "queueConsent": false, "capabilities": ["own_requests"]])
    }
    private func historyFixtureResponse(_ request: URLRequest) throws -> (Int, Data)? {
        if let response = authResponse(request) { return response }
        if request.url!.path.hasSuffix("/devices") { return (200, Data(#"{"deviceId":"device","deviceToken":"device-token"}"#.utf8)) }
        if request.url!.path.hasSuffix("/bootstrap") { return (200, try historyBootstrap()) }
        return nil
    }
    private func historyRequestBytes(_ request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }; var data = Data(); var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; data.append(buffer, count: count) }
        return data
    }
    private func historyObject<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: encoded(value)) }
    private func historySourceBytes() throws -> Data {
        try JSONSerialization.data(withJSONObject: ["shopId": historyShop, "sourceVersion": ["shopRevision": 3, "authorityEpoch": 2, "financialRevision": 4], "evidenceSource": "shopper_reported", "entries": [], "nextCursor": NSNull()])
    }
    private func historyOwnedBytes(_ ids: [String], next: String? = nil) throws -> Data {
        let shops = ids.map { HistoryOwnedShop(shopId: $0, createdAt: historyDate, phase: "closed", revision: 1, authorityEpoch: 1) }
        return try encoded(HistoryOwnedShopPage(shops: shops, nextCursor: next))
    }
    func testHistoryWirePreservesExactTextNullsAndDistinctPackDimensions() throws {
        var observation = try historyObservation()
        let intent = try PriceObservationIntent(subject: "account", householdID: household, memberID: member, deviceID: "device", observation: observation)
        try intent.validate()
        let payload = try XCTUnwrap(historyObject(JSONDecoder().decode(JSONValue.self, from: intent.bytes)) as? [String: Any])
        XCTAssertEqual(Set(payload.keys), ["clientKey", "observation"])
        let entry = try XCTUnwrap(payload["observation"] as? [String: Any])
        XCTAssertTrue(entry["usablePack"] is NSNull); XCTAssertEqual(entry["itemName"] as? String, "  Rice  ")
        XCTAssertEqual(entry["channel"] as? String, "warehouse"); XCTAssertEqual(entry["eligibility"] as? String, "")
        for unit in [HistoryUnit.ounce, .fluidOunce, .count] {
            observation.usablePack = try .init(amount: .init(numerator: 1, denominator: 2), unit: unit, originalLiteral: "½ pack")
            XCTAssertEqual(try JSONDecoder().decode(HistoryPriceObservation.self, from: encoded(observation)).usablePack?.unit, unit)
        }
        observation.itemName = String(repeating: "😀", count: 129)
        XCTAssertThrowsError(try observation.validate())
        observation = try historyObservation(); observation.currency = "EUR"
        XCTAssertThrowsError(try observation.validate())
        XCTAssertThrowsError(try HistoryCostEvidence.bounded(lowerMinor: 300, upperMinor: 200, reason: "Bad range").validate())
        let period = try historyPlan()
        let periodJSON = try XCTUnwrap(historyObject(period) as? [String: Any])
        XCTAssertTrue(periodJSON["reviewedCompleteAt"] is NSNull)
        XCTAssertEqual(periodJSON["alreadyExcludedReserveMinor"] as? Int, 1000)
        let restored = try JSONDecoder().decode(PriceObservationIntent.self, from: encoded(intent)); XCTAssertEqual(restored.bytes, intent.bytes)
        var tampered = try XCTUnwrap(historyObject(intent) as? [String: Any]); tampered["bytes"] = Data("{}".utf8).base64EncodedString()
        XCTAssertThrowsError(try JSONDecoder().decode(PriceObservationIntent.self, from: JSONSerialization.data(withJSONObject: tampered)).validate())
    }
    func testHistoryPeriodValidatesIdentityDatesReservationsAndScopeWithoutDoubleSubtractingReserve() throws {
        var period = try historyPlan()
        try period.validate()
        period.shopIds.append(historyShop.uppercased()); XCTAssertThrowsError(try period.validate())
        period = try historyPlan(); period.timeZoneId = "Not/A_Timezone"; XCTAssertThrowsError(try period.validate())
        period = try historyPlan(); period.endsAt = period.startsAt; XCTAssertThrowsError(try period.validate())
        let applied = try HistoryFutureReservation(originalText: "Future shop", amountMinor: 2000, plannedAt: historyDate, state: .applied(shopID: UUID().uuidString))
        XCTAssertThrowsError(try historyPlan(reservations: [applied]))
        let reserved = try HistoryFutureReservation(originalText: "Future shop", amountMinor: 2000, plannedAt: historyDate, state: .reserved)
        period = try historyPlan(reservations: [reserved]); period.reviewedCompleteAt = "2026-11-16T00:00:00Z"; XCTAssertThrowsError(try period.validate())
        if case .complete(let complete) = try historyComplete() { try complete.validate(id: historyPeriod); XCTAssertEqual(complete.remaining.maximumMinor, 9900) }
    }
    func testHistoryPartialPeriodRejectsEnvelopeAndHiddenSourceMetadata() throws {
        let partial = HistoryPeriodResponse.permittedOnly(historySubtotal(includesShop: false))
        let data = try encoded(partial)
        XCTAssertEqual(try JSONDecoder().decode(HistoryPeriodResponse.self, from: data), partial)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for field in ["periodId", "hiddenShopCount", "remaining", "period", "title", "funding"] {
            var bad = object; bad[field] = "must never reach UI"
            XCTAssertThrowsError(try JSONDecoder().decode(HistoryPeriodResponse.self, from: JSONSerialization.data(withJSONObject: bad)), field)
        }
        object["permitted"] = try historyObject(historySubtotal())
        let response = try JSONDecoder().decode(HistoryPeriodResponse.self, from: JSONSerialization.data(withJSONObject: object))
        guard case .permittedOnly = response else { return XCTFail("Partial scope became full") }
    }
    func testHistoryPaidLapseKeepsFreeSavedRecordsAndOwnedShopsAvailable() async throws {
        let auth = try auth(); let service = HouseholdService(configuration: try .init(baseURL: URL(string: "https://service.test")!), auth: auth, deviceVault: MemoryVault(), transport: transport())
        let observation = try historyObservation()
        var paths: [String] = []
        let stateLock = NSLock()
        MockURLProtocol.handler = { request in
            if let response = try self.historyFixtureResponse(request) { return response }
            stateLock.lock()
            defer { stateLock.unlock() }
            let path = request.url!.path; paths.append(path)
            if path.hasSuffix("/price-observations") { return (403, Data(#"{"error":{"code":"membership_inactive","correlationId":"paid-lapse"}}"#.utf8)) }
            if path.hasSuffix("/price-observations/\(observation.id)") { return (200, try JSONSerialization.data(withJSONObject: ["observation": self.historyObject(observation)])) }
            if path.hasSuffix("/budget-periods") {
                let plan = try self.historyPlan()
                let heading = HistoryBudgetPeriodReference.Heading(plan)
                return (200, try encoded(HistoryBudgetPeriodPage(periods: [.init(periodId: self.historyPeriod, revision: 1, updatedAt: self.historyDate, heading: heading)], nextCursor: nil)))
            }
            if path.hasSuffix("/financial-evidence") { return (200, try self.historySourceBytes()) }
            if path.hasSuffix("/record") { return (200, try encoded(HistorySavedBudgetPeriod(periodId: self.historyPeriod, revision: 1, period: self.historyPlan()))) }
            XCTAssertEqual(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems, [.init(name: "scope", value: "history-owned")])
            return (200, try encoded(HistoryOwnedShopPage(shops: [.init(shopId: self.historyShop, createdAt: self.historyDate, phase: "closed", revision: 3, authorityEpoch: 2)], nextCursor: nil)))
        }
        _ = try await auth.verifyEmailCode(email: "adult@example.test", code: "123456"); _ = try await service.enroll(householdID: household)
        do { _ = try await service.priceObservations(); XCTFail("Paid lapse accepted") }
        catch { XCTAssertEqual(error as? ClientError, .service(status: 403, code: "membership_inactive", correlationID: "paid-lapse", retryAfter: nil)) }
        let saved = try await service.priceObservation(observationID: observation.id); XCTAssertEqual(saved, observation)
        let periods = try await service.budgetPeriods(); XCTAssertEqual(periods.periods.first?.periodId, historyPeriod)
        XCTAssertEqual(periods.periods.first?.heading?.title, try historyPlan().title)
        let source = try await service.historyFinancialRecord(shopID: historyShop)
        XCTAssertEqual(source.shopID, UUID(uuidString: historyShop))
        XCTAssertEqual(source.version.financialRevision, 4)
        let raw = try await service.savedBudgetPeriod(periodID: historyPeriod); XCTAssertEqual(raw.period, try historyPlan())
        let shops = try await service.historyOwnedShops(); XCTAssertEqual(shops.shops.first?.phase, "closed")
        XCTAssertEqual(stateLock.withLock { paths.count }, 6)
    }
    func testReadableHistoryShopDiscoveryUsesContributorSessionAndValidatesSeparateCursor() async throws {
        let auth = try auth(); let service = HouseholdService(configuration: try .init(baseURL: URL(string: "https://service.test")!), auth: auth, deviceVault: MemoryVault(), transport: transport())
        let ids = (1...50).map { String(format: "00000000-0000-4000-9000-%012d", $0) }
        var malformed = false
        let stateLock = NSLock()
        MockURLProtocol.handler = { request in
            if let response = try self.historyFixtureResponse(request) { return response }
            stateLock.lock()
            defer { stateLock.unlock() }
            XCTAssertTrue(request.url!.path.hasSuffix("/history-readable-shops"))
            if malformed { return (200, try encoded(HistoryReadableShopPage(shopIds: [self.historyShop, self.historyShop], nextCursor: nil))) }
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "cursor" })?.value
            if let cursor { XCTAssertEqual(cursor, ids.last); return (200, try encoded(HistoryReadableShopPage(shopIds: [self.historyShop], nextCursor: nil))) }
            return (200, try encoded(HistoryReadableShopPage(shopIds: ids, nextCursor: ids.last)))
        }
        _ = try await auth.verifyEmailCode(email: "adult@example.test", code: "123456"); _ = try await service.enroll(householdID: household)
        let first = try await service.historyReadableShops(); XCTAssertEqual(first.shopIds, ids)
        let second = try await service.historyReadableShops(cursor: first.nextCursor); XCTAssertEqual(second.shopIds, [historyShop]); XCTAssertNil(second.nextCursor)
        stateLock.withLock { malformed = true }
        do { _ = try await service.historyReadableShops(); XCTFail("Duplicate read scopes accepted") }
        catch { XCTAssertEqual(error as? ClientError, .invalidResponse) }
    }
    func testHistoryObservationRetryKeepsOriginalBytesAndStopsAfterSourceAuthorityLoss() async throws {
        let auth = try auth(); let service = HouseholdService(configuration: try .init(baseURL: URL(string: "https://service.test")!), auth: auth, deviceVault: MemoryVault(), transport: transport())
        let observation = try historyObservation(); var bodies: [Data] = []; var denied = false
        let stateLock = NSLock()
        MockURLProtocol.handler = { request in
            if let response = try self.historyFixtureResponse(request) { return response }
            stateLock.lock()
            defer { stateLock.unlock() }
            if request.url!.path.hasSuffix("/financial-evidence") { return (200, try self.historySourceBytes()) }
            if request.url!.path.hasSuffix("/shops") { return (200, try self.historyOwnedBytes(denied ? [] : [self.historyShop])) }
            XCTAssertEqual(request.url!.path, "/v1/households/\(self.household)/price-observations")
            bodies.append(self.historyRequestBytes(request))
            if bodies.count == 1 { throw URLError(.networkConnectionLost) }
            return (200, try encoded(PriceObservationReceipt(observationId: observation.id, shopId: observation.shopId)))
        }
        _ = try await auth.verifyEmailCode(email: "adult@example.test", code: "123456"); _ = try await service.enroll(householdID: household)
        let intent = try await service.preparePriceObservation(observation)
        do { _ = try await service.executePriceObservation(intent); XCTFail("Lost response") } catch { XCTAssertEqual(error as? ClientError, .transport) }
        let receipt = try await service.executePriceObservation(intent); XCTAssertTrue(receipt.recorded)
        XCTAssertEqual(stateLock.withLock { bodies }, [intent.bytes, intent.bytes])
        stateLock.withLock { denied = true }
        do { try await service.authorizePriceObservation(intent); XCTFail("Restored revoked private record") } catch {}
        do { _ = try await service.executePriceObservation(intent); XCTFail("Sent after source transfer") } catch {}
        XCTAssertEqual(stateLock.withLock { bodies.count }, 2)
    }
    func testHistoryPeriodRetryDoesNotRebaseAfterLostReceiptAndPaidScopeLossStopsSend() async throws {
        let auth = try auth(); let service = HouseholdService(configuration: try .init(baseURL: URL(string: "https://service.test")!), auth: auth, deviceVault: MemoryVault(), transport: transport())
        var bodies: [Data] = []; var revision = 1; var denied = false; var partial = false; var ownsShop = true
        let stateLock = NSLock()
        MockURLProtocol.handler = { request in
            if let response = try self.historyFixtureResponse(request) { return response }
            stateLock.lock()
            defer { stateLock.unlock() }
            let path = request.url!.path
            if path.hasSuffix("/shops") { return (200, try self.historyOwnedBytes(ownsShop ? [self.historyShop] : [])) }
            if path.hasSuffix("/budget-history") {
                if denied { return (403, Data(#"{"error":{"code":"membership_inactive"}}"#.utf8)) }
                return (200, try JSONSerialization.data(withJSONObject: ["permitted": self.historyObject(self.historySubtotal())]))
            }
            if path.hasSuffix("/record") { return (200, try encoded(HistorySavedBudgetPeriod(periodId: self.historyPeriod, revision: revision, period: self.historyPlan()))) }
            if path.hasSuffix("/budget-periods/\(self.historyPeriod)") { return (200, try encoded(partial ? HistoryPeriodResponse.permittedOnly(self.historySubtotal(includesShop: false)) : self.historyComplete(revision: revision))) }
            XCTAssertTrue(path.hasSuffix("/budget-periods")); bodies.append(self.historyRequestBytes(request))
            if bodies.count == 1 { revision = 2; throw URLError(.networkConnectionLost) }
            return (200, try encoded(BudgetPeriodReceipt(periodId: self.historyPeriod, revision: 2)))
        }
        _ = try await auth.verifyEmailCode(email: "adult@example.test", code: "123456"); _ = try await service.enroll(householdID: household)
        let intent = try await service.prepareBudgetPeriod(historyPlan(), baseRevision: 1)
        do { _ = try await service.executeBudgetPeriod(intent); XCTFail("Lost response") } catch { XCTAssertEqual(error as? ClientError, .transport) }
        let receipt = try await service.executeBudgetPeriod(intent); XCTAssertEqual(receipt.revision, 2); XCTAssertEqual(stateLock.withLock { bodies }, [intent.bytes, intent.bytes])
        stateLock.withLock { partial = true }
        do { try await service.authorizeBudgetPeriod(intent); XCTFail("Partial current scope restored cached envelope") } catch { XCTAssertEqual(error as? ClientError, .service(status: 404, code: "unavailable", correlationID: nil, retryAfter: nil)) }
        XCTAssertEqual(stateLock.withLock { bodies.count }, 2)
        stateLock.withLock {
            partial = false
            ownsShop = false
        }
        do { try await service.authorizeBudgetPeriod(intent); XCTFail("A read grant exposed a pending write") }
        catch { XCTAssertEqual(error as? ClientError, .service(status: 404, code: "unavailable", correlationID: nil, retryAfter: nil)) }
        do { _ = try await service.executeBudgetPeriod(intent); XCTFail("A read grant sent a pending write") } catch {}
        XCTAssertEqual(stateLock.withLock { bodies.count }, 2)
        stateLock.withLock {
            ownsShop = true
            partial = false
            denied = true
        }
        do { _ = try await service.executeBudgetPeriod(intent); XCTFail("Paid lapse sent") } catch {}
        XCTAssertEqual(stateLock.withLock { bodies.count }, 2)
    }
    func testPeriodRetryChecksOwnedSourcesOnLaterPagesIncludingRemovedSources() async throws {
        let auth = try auth()
        let service = HouseholdService(configuration: try .init(baseURL: URL(string: "https://service.test")!), auth: auth, deviceVault: MemoryVault(), transport: transport())
        let earlier = (0..<50).map { _ in UUID().uuidString.lowercased() }
        let cursor = try XCTUnwrap(earlier.last)
        var ownsSavedSource = true
        var lastPageReads = 0
        let stateLock = NSLock()
        MockURLProtocol.handler = { request in
            if let response = try self.historyFixtureResponse(request) { return response }
            stateLock.lock()
            defer { stateLock.unlock() }
            let path = request.url!.path
            if path.hasSuffix("/shops") {
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                if query.contains(.init(name: "cursor", value: cursor)) {
                    lastPageReads += 1
                    return (200, try self.historyOwnedBytes(ownsSavedSource ? [self.historyShop] : []))
                }
                return (200, try self.historyOwnedBytes(earlier, next: cursor))
            }
            if path.hasSuffix("/budget-history") {
                return (200, try JSONSerialization.data(withJSONObject: ["permitted": self.historyObject(self.historySubtotal(includesShop: false))]))
            }
            if path.hasSuffix("/record") { return (200, try encoded(HistorySavedBudgetPeriod(periodId: self.historyPeriod, revision: 1, period: self.historyPlan()))) }
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertTrue(path.hasSuffix("/budget-periods/\(self.historyPeriod)"))
            return (200, try encoded(self.historyComplete()))
        }
        _ = try await auth.verifyEmailCode(email: "adult@example.test", code: "123456")
        _ = try await service.enroll(householdID: household)
        var replacement = try historyPlan()
        replacement.shopIds = []
        let intent = try await service.prepareBudgetPeriod(replacement, baseRevision: 1)
        try await service.authorizeBudgetPeriod(intent)
        XCTAssertEqual(stateLock.withLock { lastPageReads }, 2)
        stateLock.withLock { ownsSavedSource = false }
        do { try await service.authorizeBudgetPeriod(intent); XCTFail("Omitting a transferred source restored a private retry") }
        catch { XCTAssertEqual(error as? ClientError, .service(status: 404, code: "unavailable", correlationID: nil, retryAfter: nil)) }
        do { _ = try await service.prepareBudgetPeriod(replacement, baseRevision: 1); XCTFail("Prepared a replacement after source transfer") }
        catch { XCTAssertEqual(error as? ClientError, .service(status: 404, code: "unavailable", correlationID: nil, retryAfter: nil)) }
        XCTAssertEqual(stateLock.withLock { lastPageReads }, 4)
    }
    func testHistoryPagesRejectDuplicateIdentityAndInvalidCursorWithoutBroadeningQuery() async throws {
        let auth = try auth(); let service = HouseholdService(configuration: try .init(baseURL: URL(string: "https://service.test")!), auth: auth, deviceVault: MemoryVault(), transport: transport())
        let cursor = UUID().uuidString.lowercased(); let observation = try historyObservation(); var duplicate = false
        let stateLock = NSLock()
        MockURLProtocol.handler = { request in
            if let response = try self.historyFixtureResponse(request) { return response }
            stateLock.lock()
            defer { stateLock.unlock() }
            XCTAssertEqual(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems, [.init(name: "cursor", value: cursor)])
            return (200, try encoded(HistoryPriceObservationPage(observations: duplicate ? [observation, observation] : [observation], nextCursor: nil)))
        }
        _ = try await auth.verifyEmailCode(email: "adult@example.test", code: "123456"); _ = try await service.enroll(householdID: household)
        let page = try await service.priceObservations(cursor: cursor); XCTAssertEqual(page.observations, [observation])
        stateLock.withLock { duplicate = true }
        do { _ = try await service.priceObservations(cursor: cursor); XCTFail("Duplicate source identity") } catch { XCTAssertEqual(error as? ClientError, .invalidResponse) }
        do { _ = try await service.priceObservations(cursor: "../budget-periods"); XCTFail("Invalid cursor") } catch { XCTAssertEqual(error as? ClientError, .configuration) }
    }
    func testHistoryWrongEnrollmentCannotRestoreOrSendPersistedIntents() async throws {
        let auth = try auth(); let service = HouseholdService(configuration: try .init(baseURL: URL(string: "https://service.test")!), auth: auth, deviceVault: MemoryVault(), transport: transport())
        let observation = try PriceObservationIntent(subject: "another-account", householdID: household, memberID: member, deviceID: "device", observation: historyObservation())
        let period = try BudgetPeriodIntent(subject: "account", householdID: household, memberID: member, deviceID: "another-device", baseRevision: 0, period: historyPlan())
        var calls = 0
        let stateLock = NSLock()
        MockURLProtocol.handler = { request in
            if let response = try self.historyFixtureResponse(request) { return response }
            stateLock.lock()
            defer { stateLock.unlock() }
            calls += 1; return (500, Data())
        }
        _ = try await auth.verifyEmailCode(email: "adult@example.test", code: "123456"); _ = try await service.enroll(householdID: household)
        do { try await service.authorizePriceObservation(observation); XCTFail("Wrong account restored") } catch { XCTAssertEqual(error as? ClientError, .accessEnded) }
        do { _ = try await service.executeBudgetPeriod(period); XCTFail("Wrong device sent") } catch { XCTAssertEqual(error as? ClientError, .accessEnded) }
        XCTAssertEqual(stateLock.withLock { calls }, 0)
    }
}
