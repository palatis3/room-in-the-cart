import XCTest
import StoreKit
import StoreKitTest
@testable import RoomInTheCart

/// Opt-in, serial integration suite. Never pointed at a service or an App Store Connect product.
@MainActor final class StoreKitScenarioTests: XCTestCase {
    private let productID = "local.testing.household.annual"
    private let accountToken = UUID()
    private var session: SKTestSession!
    // Hosted StoreKit has taken over 32 seconds to return from a deferred purchase.
    private let askToBuyResponseTimeout: Duration = .seconds(60)
    private var cancellationTraceStart: ContinuousClock.Instant?
    private var cancellationTraceCount = 0

    // Temporary diagnostic: fixed stage labels only, persisted before the next await.
    // No identities, tokens, receipts, error descriptions, or transaction payloads.
    private func traceCancellation(_ stage: StaticString) {
        guard let start = cancellationTraceStart, cancellationTraceCount < 96 else { return }
        cancellationTraceCount += 1
        let line = "StoreKitCancellationTrace seq=\(cancellationTraceCount) elapsed=\(start.duration(to: .now)) stage=\(stage)"
        FileHandle.standardError.write(Data((line + "\n").utf8))
        let attachment = XCTAttachment(string: line)
        attachment.name = "StoreKitCancellation-stage-\(cancellationTraceCount)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    override func setUp() async throws {
        if name.contains("testSimulatedPurchaseCancellationGrantsNothing") {
            cancellationTraceStart = .now
            cancellationTraceCount = 0
        }
        traceCancellation("setup.super.begin")
        try await super.setUp()
        traceCancellation("setup.super.end")
        guard ProcessInfo.processInfo.environment["RITC_LOCAL_STOREKIT_TESTS"] == "1" else {
            throw XCTSkip("Run the serial LocalStoreKit test plan to enable the isolated StoreKit environment.")
        }
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "HouseholdLocalTesting", withExtension: "storekit"),
                                "Add HouseholdLocalTesting.storekit to the test target's resources only.")
        traceCancellation("setup.session-and-configuration.begin")
        session = try SKTestSession(contentsOf: url)
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        // Configure the accelerated clock before the pre-purchase sync and
        // quiet interval. A previous billing-retry scenario must not affect it.
        if name.contains("testRenewalKeepsOriginalPurchaseAndNoLocalUnlock") {
            session.shouldEnterBillingRetryOnRenewal = false
            session.timeRate = .oneRenewalEveryThirtySeconds
        } else {
            session.timeRate = .realTime
        }
        session.storefront = "USA"
        let requestedLocale = ProcessInfo.processInfo.environment["RITC_STOREKIT_LOCALE"] ?? "en_US"
        session.locale = Locale(identifier: requestedLocale)
        traceCancellation("setup.session-and-configuration.end")
        traceCancellation("setup.sync.begin")
        try await AppStore.sync()
        traceCancellation("setup.sync.end")
        // The compatibility runtime can also surface the previous fixture
        // account after clearTransactions() returns. Verify both histories.
        try await waitForReset()
        XCTAssertEqual(session.locale.identifier.replacingOccurrences(of: "-", with: "_"), requestedLocale,
                       "Use the explicit supported product-metadata locale from the plan; never silently change it.")
    }

    // The reset can return before storekitd processes its queued history and
    // subscription pushes. A single empty read lets those pushes collide with
    // the next purchase. Check both stores over a quiet interval before use.
    private func waitForReset() async throws {
        var emptySince: ContinuousClock.Instant?
        var refreshedLateHistory = false
        var repeatedReset = false
        let recheckAfter = ContinuousClock.now.advanced(by: .seconds(2))
        try await eventually("The local StoreKit customer has a stable empty history") {
            let empty = await self.hasEmptyHistory()
            guard empty else {
                emptySince = nil
                // A billing retry from the previous scenario can arrive after
                // clearTransactions(), including in the test session itself.
                // Only setUp calls this method, before any purchase. Reconcile
                // that late delivery once, then require a fresh quiet interval.
                if !repeatedReset && ContinuousClock.now >= recheckAfter {
                    repeatedReset = true
                    self.session.clearTransactions()
                    try await AppStore.sync()
                } else if !refreshedLateHistory && self.session.allTransactions().isEmpty {
                    refreshedLateHistory = true
                    try await AppStore.sync()
                }
                return false
            }
            if let emptySince { return emptySince.duration(to: .now) >= .seconds(2) }
            emptySince = .now
            return false
        }
    }

    private func hasEmptyHistory() async -> Bool {
        guard session.allTransactions().isEmpty else { return false }
        for await _ in StoreKit.Transaction.all { return false }
        for await _ in StoreKit.Transaction.unfinished { return false }
        return true
    }

    override func tearDown() async throws {
        traceCancellation("teardown.begin")
        if let session {
            traceCancellation("teardown.reset.begin")
            session.resetToDefaultState()
            session.disableDialogs = true
            traceCancellation("teardown.reset.end")
            traceCancellation("teardown.unfinished.begin")
            for await result in StoreKit.Transaction.unfinished {
                if case .verified(let transaction) = result,
                   transaction.environment == .xcode && transaction.productID == productID {
                    traceCancellation("teardown.finish.begin")
                    await transaction.finish()
                    traceCancellation("teardown.finish.end")
                }
            }
            traceCancellation("teardown.unfinished.end")
            traceCancellation("teardown.clear.begin")
            session.clearTransactions()
            traceCancellation("teardown.clear.end")
            traceCancellation("teardown.sync.begin")
            try await AppStore.sync()
            traceCancellation("teardown.sync.end")
            traceCancellation("teardown.final-reset.begin")
            session.resetToDefaultState()
            traceCancellation("teardown.final-reset.end")
        }
        session = nil
        traceCancellation("teardown.super.begin")
        try await super.tearDown()
        traceCancellation("teardown.super.end")
        traceCancellation("teardown.end")
    }

    func testLocalAnnualOfferUsesStoreKitPriceAndLocale() async throws {
        let appLanguage = ProcessInfo.processInfo.environment["RITC_APP_LANGUAGE"] ?? "en-US"
        XCTAssertEqual(Locale.current.region?.identifier, "US")
        XCTAssertEqual(Locale.current.language.languageCode?.identifier, String(appLanguage.prefix(2)))

        let spanishOffer = "Household (prueba local)"
        let offerName = session.locale.language.languageCode?.identifier == "es" ? spanishOffer : "Household (local test)"
        try await assertAnnualOffer(country: "USA", currency: "USD", amount: 24.99, name: offerName)

        let previousStore = StoreKitMembershipStorefront()
        let previousOffer = try await previousStore.load(productID: productID)
        let offerLocale = session.locale
        let mexico = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "HouseholdMexicoTesting", withExtension: "storekit"))
        session = try SKTestSession(contentsOf: mexico)
        // This catalog owns a new test session. Isolate its transaction history
        // just like the US session in setUp, before exercising the stale quote.
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        session.timeRate = .realTime
        session.storefront = "MEX"
        session.locale = offerLocale
        try await AppStore.sync()
        let mexicoProducts = try await Product.products(for: [productID])
        let mexicoProduct = try XCTUnwrap(mexicoProducts.first)
        XCTAssertEqual(mexicoProduct.priceFormatStyle.currencyCode, "MXN")
        XCTAssertEqual(mexicoProduct.price, 499)
        XCTAssertEqual(mexicoProduct.displayName, offerName)
        if await Storefront.current?.countryCode == "MEX" {
            try await assertAnnualOffer(country: "MEX", currency: "MXN", amount: 499, name: offerName)
        } else {
            // Some SDK versions retain the original storefront after changing SKTestSession catalogs.
            // A live MXN catalog paired with that stale country must never become a purchasable US offer.
            do {
                _ = try await StoreKitMembershipStorefront().load(productID: productID)
                XCTFail("An MXN quote with a conflicting storefront must be unavailable.")
            } catch {
                XCTAssertEqual(error as? MembershipFailure, .unavailable)
            }
        }
        // Changing the catalog and syncing can replay history from a prior
        // scenario even after reset. Establish the empty precondition only
        // once the new catalog is live. Never clear after attempting payment.
        if !session.allTransactions().isEmpty {
            session.clearTransactions()
        }
        try await eventually("The Mexican test catalog starts without any transactions") {
            self.session.allTransactions().isEmpty
        }
        do {
            _ = try await previousStore.purchase(appAccountToken: accountToken, quotedStorefront: previousOffer.storefrontCountryCode, sandboxOnly: false) {
                XCTFail("A stale US quote must be rejected before the final payment authorization check.")
                return true
            }
            XCTFail("A US offer must be refreshed before the Mexican storefront can present a purchase.")
        } catch {
            XCTAssertEqual(error as? MembershipFailure, .unavailable)
        }
        XCTAssertTrue(session.allTransactions().isEmpty)
    }

    private func assertAnnualOffer(country: String, currency: String, amount: Decimal, name: String) async throws {
        try await eventually("StoreKit reports the \(country) storefront") {
            await Storefront.current?.countryCode == country
        }
        let offer = try await StoreKitMembershipStorefront().load(productID: productID)
        XCTAssertEqual(offer.storefrontCountryCode, country)
        XCTAssertEqual(offer.productID, productID)
        XCTAssertEqual(offer.periodValue, 1)
        XCTAssertEqual(offer.periodUnit, .year)
        XCTAssertEqual(offer.displayName, name)
        let products = try await Product.products(for: [productID])
        let product = try XCTUnwrap(products.first)
        XCTAssertFalse(product.isFamilyShareable)
        XCTAssertEqual(product.priceFormatStyle.currencyCode, currency)
        XCTAssertFalse(offer.displayPrice.isEmpty)
        XCTAssertEqual(offer.displayPrice, product.displayPrice)
        XCTAssertEqual(product.price, amount)
    }

    func testVerifiedPurchaseUnlocksNamedSeatsAndSurvivesRestore() async throws {
        let service = LocalDurablePurchaseContext(productID: productID, accountToken: accountToken)
        let configuration = MembershipConfiguration(productID: productID,
            privacyURL: URL(string: "https://example.invalid/privacy"), termsURL: URL(string: "https://example.invalid/terms"))
        let purchaser = service.context(for: service.purchaser, accountToken: accountToken)
        let secondAdult = service.context(for: service.secondAdult, accountToken: nil)
        func model(for context: MembershipContext, storefront: StoreKitMembershipStorefront? = nil) -> MembershipModel {
            MembershipModel(configuration: configuration, context: context, service: service,
                            storefront: storefront ?? StoreKitMembershipStorefront())
        }

        let storefront = StoreKitMembershipStorefront()
        let first = model(for: purchaser, storefront: storefront)
        defer { first.stop() }
        await first.start()
        XCTAssertEqual(first.state.snapshot?.status, .free)
        XCTAssertTrue(first.state.freeManualPlanningAvailable)
        XCTAssertFalse(first.hasPaidAccess)
        XCTAssertFalse(first.canManageSeats)
        let freeRevision = try XCTUnwrap(first.state.snapshot?.revision)
        await first.replaceSeat(userID: secondAdult.purchaserID, replacingUserID: nil, reviewedRevision: freeRevision)
        XCTAssertEqual(service.seatWrites, 0)

        try await eventually("The fresh customer has no local StoreKit purchase or entitlement") {
            guard self.session.allTransactions().isEmpty else { return false }
            guard await storefront.currentTransactions().isEmpty else { return false }
            return await storefront.unfinishedTransactions().isEmpty
        }
        XCTAssertEqual(first.offer?.storefrontCountryCode, "USA")
        XCTAssertEqual(first.offer?.periodUnit, .year)
        await first.purchase()
        try await eventually("The matching durable acknowledgment unlocks the purchaser's seat") { first.hasPaidAccess }
        try await eventually("The acknowledged StoreKit transaction finishes") { await storefront.unfinishedTransactions().isEmpty }
        XCTAssertTrue(first.canManageSeats)
        XCTAssertEqual(first.state.snapshot?.seats, [service.purchaser])
        let purchase = try XCTUnwrap(session.allTransactions().first)
        let current = await storefront.currentTransactions()
        let verifiedPurchase = try verified(XCTUnwrap(current.first))
        XCTAssertEqual(current.count, 1)
        XCTAssertEqual(verifiedPurchase.transactionID, String(purchase.identifier))
        XCTAssertEqual(service.originalTransactionID, verifiedPurchase.originalTransactionID)
        XCTAssertEqual(first.deliveryOutcomes[verifiedPurchase.transactionID], .delivered)

        let other = model(for: secondAdult)
        defer { other.stop() }
        await other.start()
        XCTAssertFalse(other.hasPaidAccess)
        XCTAssertNil(other.offer)
        let activeRevision = try XCTUnwrap(first.state.snapshot?.revision)
        await first.replaceSeat(userID: secondAdult.purchaserID, replacingUserID: nil, reviewedRevision: activeRevision)
        await other.restore()
        XCTAssertEqual(other.notice, .restored)
        XCTAssertTrue(other.hasPaidAccess)
        XCTAssertFalse(other.canManageSeats)
        XCTAssertFalse(other.state.grantsShopperAuthority)
        XCTAssertEqual(first.state.snapshot?.seats, [service.purchaser, service.secondAdult])
        XCTAssertEqual(service.seatWrites, 1)

        first.stop()
        let relaunched = model(for: purchaser)
        defer { relaunched.stop() }
        await relaunched.loadOffer()
        await relaunched.restore()
        XCTAssertEqual(relaunched.notice, .restored)
        XCTAssertTrue(relaunched.hasPaidAccess)
        XCTAssertEqual(relaunched.state.snapshot?.seats, [service.purchaser, service.secondAdult])
        XCTAssertEqual(service.activationWrites, 1)
        XCTAssertEqual(service.seatWrites, 1)
        XCTAssertEqual(session.allTransactions().map(\.identifier), [purchase.identifier])
    }

    func testPurchaseDoesNotFinishOrGrantAccessWithoutDurableServiceDelivery() async throws {
        let (storefront, model) = try await loadedModel()
        defer { model.stop() }
        // A fresh purchase requires the session reset to have reached StoreKit, too.
        // An unfinished purchase would exercise account reconciliation instead.
        try await eventually("The reset customer has no StoreKit history, entitlement or unfinished purchase") {
            guard self.session.allTransactions().isEmpty else { return false }
            guard await storefront.currentTransactions().isEmpty else { return false }
            return await storefront.unfinishedTransactions().isEmpty
        }
        await model.purchase()
        XCTAssertEqual(model.notice, .failed(.notConfigured))
        let purchases = await storefront.currentTransactions()
        let transaction = try verified(try XCTUnwrap(purchases.first))
        XCTAssertEqual(model.purchaseReport, .verified(transactionID: transaction.transactionID))
        XCTAssertTrue(transaction.appAccountToken == accountToken, "The purchase must belong to this fixture account")
        XCTAssertEqual(transaction.productID, productID)
        XCTAssertFalse(transaction.signedTransactionInfo.isEmpty)
        assertFree(model)
        try await eventually("The undelivered purchase is queued before the customer tries again") {
            await storefront.unfinishedTransactions().contains { self.id($0) == transaction.transactionID }
        }
        let purchaseIDs = session.allTransactions().map(\.identifier)
        await model.purchase()
        XCTAssertEqual(session.allTransactions().map(\.identifier), purchaseIDs)
        XCTAssertEqual(model.notice, .failed(.notConfigured))
        let stillUnfinished = await storefront.unfinishedTransactions()
        XCTAssertTrue(stillUnfinished.contains { id($0) == transaction.transactionID })
        assertFree(model)
    }

    func testRealTransactionObserverAttemptsDeliveryWithoutUnlock() async throws {
        let storefront = StoreKitMembershipStorefront()
        let model = makeModel(storefront: storefront)
        defer { model.stop() }
        await model.start()
        let purchased = try await session.buyProduct(identifier: productID, options: [.appAccountToken(accountToken)])
        do {
            try await eventually("The app-scoped StoreKit observer attempts delivery") {
                model.deliveryOutcomes[String(purchased.id)] == .failed(.notConfigured)
                    && model.notice == .failed(.notConfigured)
            }
        } catch {
            // Capture the failed boundary before another await. Keep the original
            // failure; these fixed flags contain no identities or transaction data.
            let delivery = model.deliveryOutcomes[String(purchased.id)]
            let rejections = model.callbackRejections
            let state = XCTAttachment(string: """
            phase=after-delivery-predicate-failure-before-raw-read
            offerLoaded=\(model.offer != nil) stopped=\(model.isStopped) busy=\(model.isBusy)
            noticePresent=\(model.notice != nil) noticeNotConfigured=\(model.notice == .failed(.notConfigured))
            issuePresent=\(model.state.issue != nil) issueNotConfigured=\(model.state.issue == .notConfigured)
            deliveryCount=\(model.deliveryOutcomes.count) purchasedDeliveryAbsent=\(delivery == nil)
            purchasedDeliveryInFlight=\(delivery == .inFlight) purchasedDeliverySaved=\(delivery == .delivered)
            purchasedDeliveryNotConfigured=\(delivery == .failed(.notConfigured))
            callbackCount=\(rejections.count) callbackUnverified=\(rejections.contains(.unverified))
            callbackAccountMismatch=\(rejections.contains(.accountMismatch)) callbackNotPurchaser=\(rejections.contains(.notPurchaser))
            callbackSignInRequired=\(rejections.contains(.signInRequired)) paidAccess=\(model.hasPaidAccess)
            """)
            state.name = "Observer-failure-model-before-raw-read"
            state.lifetime = .keepAlways; add(state)

            // One sample-limited read after failure, without adapter conversion, refresh,
            // sync or finish. It cannot turn the failed predicate into a pass.
            var sampled = 0, verified = 0, unverified = 0
            var purchasedVerified = 0, purchasedUnverified = 0
            var purchasedProductMatches = 0, purchasedTokenMatches = 0, purchasedTokenNil = 0
            var truncated = false
            for await result in StoreKit.Transaction.unfinished {
                guard sampled < 8 else { truncated = true; break }
                sampled += 1
                let transaction: StoreKit.Transaction
                switch result {
                case .verified(let value):
                    transaction = value; verified += 1
                    if value.id == purchased.id { purchasedVerified += 1 }
                case .unverified(let value, _):
                    transaction = value; unverified += 1
                    if value.id == purchased.id { purchasedUnverified += 1 }
                }
                if transaction.id == purchased.id {
                    if transaction.productID == productID { purchasedProductMatches += 1 }
                    if transaction.appAccountToken == accountToken { purchasedTokenMatches += 1 }
                    if transaction.appAccountToken == nil { purchasedTokenNil += 1 }
                }
            }
            let raw = XCTAttachment(string: """
            phase=raw-unfinished-snapshot-after-failed-predicate sampleLimit=8
            sampled=\(sampled) truncated=\(truncated) verified=\(verified) unverified=\(unverified)
            purchasedVerified=\(purchasedVerified) purchasedUnverified=\(purchasedUnverified)
            purchasedProductMatches=\(purchasedProductMatches) purchasedTokenMatches=\(purchasedTokenMatches) purchasedTokenNil=\(purchasedTokenNil)
            """)
            raw.name = "Observer-failure-raw-unfinished-after-predicate"
            raw.lifetime = .keepAlways; add(raw)
            throw error
        }
        assertFree(model)
        try await eventually("The observed transaction remains unfinished") {
            await storefront.unfinishedTransactions().contains { self.id($0) == String(purchased.id) }
        }
        // Exercise the recovery branch with a real transaction. Only the
        // update's failure classification is supplied by this fixture.
        let recovered = await storefront.verifiedCurrentTransaction(after: .unverified(purchased, .invalidCertificateChain))
        guard case .verified(let checked) = recovered else {
            return XCTFail("An independent StoreKit read must verify the same active purchase")
        }
        XCTAssertEqual(checked.transactionID, String(purchased.id))
        XCTAssertEqual(checked.appAccountToken, accountToken)
        let badSignature = await storefront.verifiedCurrentTransaction(after: .unverified(purchased, .invalidSignature))
        XCTAssertNil(badSignature)
    }

    func testRelaunchAndExplicitRestoreReplayUnfinishedWithoutUnlock() async throws {
        let transaction = try await session.buyProduct(identifier: productID, options: [.appAccountToken(accountToken)])
        let (storefront, model) = try await loadedModel()
        defer { model.stop() }
        try await eventually("The local purchase becomes unfinished before restore") {
            await storefront.unfinishedTransactions().contains { self.id($0) == String(transaction.id) }
        }
        await model.restore()
        XCTAssertEqual(model.notice, .failed(.notConfigured))
        assertFree(model)
        try await eventually("The same undelivered purchase stays unfinished after restore") {
            await storefront.unfinishedTransactions().contains { self.id($0) == String(transaction.id) }
        }
        // A new adapter/model represents relaunch; no entitlement snapshot is restored from local defaults.
        let (_, relaunched) = try await loadedModel()
        defer { relaunched.stop() }
        await relaunched.refresh()
        assertFree(relaunched)
    }

    func testAskToBuyApprovalRemainsUndelivered() async throws {
        session.askToBuyEnabled = true
        let (storefront, model) = try await loadedModel()
        let purchase = beginPurchase(model)
        defer { model.stop() }
        do {
            try await eventually("A real Ask to Buy request reaches pending approval", timeout: askToBuyResponseTimeout) {
                model.purchaseReport == .pending
                    && self.session.allTransactions().contains { $0.pendingAskToBuyConfirmation }
            }
        } catch {
            // Observe only after the original predicate fails, before teardown.
            // Retain fixed state labels/counts, never purchase identities or payloads.
            let report: String
            switch model.purchaseReport {
            case .some(.awaitingResult): report = "awaiting-result"
            case .some(.pending): report = "pending"
            case .some(.cancelled): report = "cancelled"
            case .some(.unverified): report = "unverified"
            case .some(.verified): report = "verified"
            case .some(.failed): report = "failed"
            case .none: report = "none"
            }
            let state = "finished=\(purchase.finished) busy=\(model.isBusy) stopped=\(model.isStopped) report=\(report)"
            let transactions = session.allTransactions()
            let sample = transactions.prefix(8)
            let attachment = XCTAttachment(string: "phase=initial-pending-predicate-failed \(state) sessionTotal=\(transactions.count) sampleLimit=8 sampleCount=\(sample.count) pendingInSample=\(sample.filter { $0.pendingAskToBuyConfirmation }.count) truncated=\(transactions.count > 8)")
            attachment.name = "AskToBuy-initial-pending-failure"
            attachment.lifetime = .keepAlways; add(attachment)
            throw error
        }
        let request = try XCTUnwrap(session.allTransactions().first { $0.pendingAskToBuyConfirmation })
        // StoreKit has reported pending. The model may still be checking unfinished
        // transactions when the parent responds to the request.
        XCTAssertEqual(model.notice, .pending)
        assertFree(model)
        XCTAssertEqual(session.allTransactions().count, 1, "The fresh approval fixture contains only its pending request")
        // Bounded structural diagnostics only. No transaction identity, token,
        // signature, payload, or arbitrary error description enters this log.
        // Observation work can affect scheduling; this is an instrumented run.
        let observationStart = ContinuousClock.now
        let sampleLimit = 128
        let collectionLimit = 8
        var observations: [String] = []
        var droppedSamples = 0
        func failureLabel(_ issue: MembershipFailure) -> String {
            switch issue {
            case .checkoutPending: return "checkout-pending"
            case .notConfigured: return "not-configured"
            case .signInRequired: return "sign-in-required"
            case .unavailable: return "unavailable"
            case .unverified: return "unverified"
            case .wrongHousehold: return "wrong-household"
            case .invalidSnapshot: return "invalid-snapshot"
            case .invalidReceipt: return "invalid-receipt"
            case .deliveryPending: return "delivery-pending"
            case .serverRejected: return "server-rejected"
            case .accountMismatch: return "account-mismatch"
            case .refreshRequired: return "refresh-required"
            case .notPurchaser: return "not-purchaser"
            case .membershipInactive: return "membership-inactive"
            }
        }
        func deliveryLabel(_ outcome: MembershipModel.DeliveryOutcome) -> String {
            switch outcome {
            case .inFlight: return "in-flight"
            case .delivered: return "delivered"
            case .failed(let issue): return "failed." + failureLabel(issue)
            }
        }
        func observe(_ stage: String, current: [MembershipPurchaseOutcome]? = nil,
                     approved: [SignedMembershipTransaction]? = nil) {
            guard observations.count < sampleLimit else { droppedSamples += 1; return }
            let report: String
            switch model.purchaseReport {
            case .some(.awaitingResult): report = "awaiting-result"
            case .some(.pending): report = "pending"
            case .some(.cancelled): report = "cancelled"
            case .some(.unverified): report = "unverified"
            case .some(.verified): report = "verified"
            case .some(.failed(let issue)): report = "failed." + failureLabel(issue)
            case .none: report = "none"
            }
            let currentEvidence: String
            if let current, let approved {
                let sample = current.prefix(collectionLimit)
                let verified = sample.compactMap { outcome -> SignedMembershipTransaction? in
                    if case .verified(let value) = outcome { return value }; return nil
                }
                let matchingOutcome = approved.count == 1
                    ? model.deliveryOutcomes[approved[0].transactionID].map(deliveryLabel) ?? "absent"
                    : "non-unique"
                let unverifiedCount = sample.filter { if case .unverified = $0 { return true }; return false }.count
                currentEvidence = "currentRead=true currentTotal=\(current.count) sampleCount=\(sample.count) sampleTruncated=\(current.count > collectionLimit) sampleVerified=\(verified.count) sampleProductMatches=\(verified.filter { $0.productID == self.productID }.count) sampleTokenMatches=\(verified.filter { $0.appAccountToken == self.accountToken }.count) sampleNilTokens=\(verified.filter { $0.appAccountToken == nil }.count) sampleUnverified=\(unverifiedCount) approvedCount=\(approved.count) matchingOutcome=\(matchingOutcome)"
            } else {
                currentEvidence = "currentRead=false currentCounts=not-read approvedCount=not-read matchingOutcome=not-read"
            }
            let delivery = model.deliveryOutcomes.values.prefix(collectionLimit).map(deliveryLabel).sorted().joined(separator: ",")
            let callbacks = model.callbackRejections.prefix(collectionLimit).map(failureLabel).sorted().joined(separator: ",")
            observations.append("\(observationStart.duration(to: .now)) stage=\(stage) finished=\(purchase.finished) busy=\(model.isBusy) report=\(report) deliveryTotal=\(model.deliveryOutcomes.count) deliverySample=[\(delivery)] deliveryTruncated=\(model.deliveryOutcomes.count > collectionLimit) callbackTotal=\(model.callbackRejections.count) callbackSample=[\(callbacks)] callbacksTruncated=\(model.callbackRejections.count > collectionLimit) \(currentEvidence)")
        }
        defer {
            observe("test-exit")
            let header = "sampleLimit=\(sampleLimit) collectionLimit=\(collectionLimit) droppedSamples=\(droppedSamples)"
            let attachment = XCTAttachment(string: ([header] + observations).joined(separator: "\n"))
            attachment.name = "AskToBuy-predicate-observations"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        observe("before-approval")
        try session.approveAskToBuyTransaction(identifier: request.identifier)
        observe("after-approval")
        // The hosted first current-entitlements read alone has taken 11 seconds.
        try await eventually("Approval completes the purchase flow and attempts durable delivery", timeout: askToBuyResponseTimeout) {
            guard purchase.finished else { observe("purchase-open"); return false }
            // Read the identity from StoreKit 2 itself; do not assume that an
            // SKTestTransaction.identifier equals a StoreKit.Transaction.id.
            let current = await storefront.currentTransactions()
            let approved = current.compactMap { outcome -> SignedMembershipTransaction? in
                guard case .verified(let transaction) = outcome,
                      transaction.productID == self.productID,
                      transaction.appAccountToken == self.accountToken else { return nil }
                return transaction
            }
            observe("current-read", current: current, approved: approved)
            guard approved.count == 1, let transaction = approved.first else { return false }
            return model.deliveryOutcomes[transaction.transactionID] == .failed(.notConfigured)
        }
        XCTAssertFalse(model.isBusy)
        XCTAssertTrue(model.statusMessages.contains(.deliveryFailure(.notConfigured)),
                      "The exact verified transaction's service-delivery failure remains visible")
        try await eventually("Approved transaction appears in current entitlements") {
            await storefront.currentTransactions().contains { self.id($0) != nil }
        }
        assertFree(model)
        try await eventually("The approved purchase remains unfinished") {
            await storefront.unfinishedTransactions().contains {
                if case .verified(let transaction) = $0 { return transaction.appAccountToken == self.accountToken }
                return false
            }
        }
    }

    func testAskToBuyDeclineGrantsNothing() async throws {
        let (storefront, model) = try await loadedModel()
        defer { model.stop() }
        let before = await storefront.currentTransactions()
        XCTAssertTrue(before.isEmpty, "The fresh customer has no prior entitlement")
        try await declineNewPurchase(storefront: storefront, model: model)
    }

    func testRestoredSubscriptionThenCancelledAndDeclinedRepurchasesStayFree() async throws {
        let original = try await session.buyProduct(identifier: productID, options: [.appAccountToken(accountToken)])
        // Seed a previously completed local purchase. An unfinished purchase would
        // be replayed by StoreKit when this customer later attempts to repurchase.
        try await requireEnqueuedPurchase(String(original.id), productID: productID, accountToken: accountToken)
        await original.finish()
        let trace = TracingStorefront(trace: { _ in })
        let (storefront, model) = try await loadedModel(tracing: trace)
        defer { model.stop() }
        await model.restore()
        try await eventually("Restore sees the same previously completed subscription") {
            await storefront.currentTransactions().contains { self.id($0) == String(original.id) }
        }
        XCTAssertEqual(model.notice, .failed(.notConfigured))
        assertFree(model)

        // End the original term, then attempt two new purchases with this same
        // model, account and annual SKU.
        try session.expireSubscription(productIdentifier: productID)
        try await AppStore.sync()
        try await eventually("The restored subscription expires before repurchase") {
            await storefront.currentTransactions().isEmpty
        }
        let latest = await StoreKit.Transaction.latest(for: productID)
        guard case .verified(let ended) = try XCTUnwrap(latest) else { return XCTFail("Unverified fixture expiry") }
        XCTAssertEqual(ended.id, original.id)
        XCTAssertLessThanOrEqual(try XCTUnwrap(ended.expirationDate), Date())
        // SKTestSession emits the forced expiry as an unfinished update for the same
        // transaction. Complete that fixture update before testing a new purchase.
        await ended.finish()
        try await eventually("The expired fixture update is complete before repurchase") {
            await storefront.unfinishedTransactions().isEmpty
        }
        try await session.setSimulatedError(.generic(.userCancelled), forAPI: .purchase)
        await model.purchase()
        XCTAssertTrue(model.notice == .cancelled || model.notice == .failed(.unavailable))
        let afterCancel = await storefront.currentTransactions()
        XCTAssertTrue(afterCancel.isEmpty)
        assertFree(model)
        try await session.setSimulatedError(nil, forAPI: .purchase)
        // StoreKit can queue the new payment behind the cancelled repurchase before marking it pending.
        trace.purchaseStage = .beforeStorefront
        try await declineNewPurchase(storefront: storefront, model: model, pendingTimeout: .seconds(30), trace: trace)
    }

    private func declineNewPurchase(storefront: StoreKitMembershipStorefront, model: MembershipModel,
                                    pendingTimeout: Duration = .seconds(10), trace: TracingStorefront? = nil) async throws {
        session.askToBuyEnabled = true
        let purchase = beginPurchase(model)
        do {
            try await eventually("A real Ask to Buy request reaches pending approval", timeout: pendingTimeout) {
                self.session.allTransactions().contains { $0.pendingAskToBuyConfirmation }
            }
        } catch {
            if let trace {
                // Snapshot this attempt before teardown. Reports can still describe the earlier cancellation.
                let records = session.allTransactions()
                let diagnostic = [
                    "stage=\(trace.purchaseStage.rawValue)", "modelReturned=\(purchase.finished)",
                    "busy=\(model.isBusy)", "paid=\(model.hasPaidAccess)",
                    "reportPending=\(model.purchaseReport == .pending)", "reportCancelled=\(model.purchaseReport == .cancelled)",
                    "reportUnavailable=\(model.purchaseReport == .failed(.unavailable))",
                    "total=\(records.count)", "pending=\(records.filter { $0.pendingAskToBuyConfirmation }.count)",
                    "deferred=\(records.filter { $0.state == .deferred }.count)", "failed=\(records.filter { $0.state == .failed }.count)",
                    "purchased=\(records.filter { $0.state == .purchased }.count)"
                ].joined(separator: " ")
                FileHandle.standardError.write(Data(("StoreKitRepurchasePendingTimeout " + diagnostic + "\n").utf8))
                let attachment = XCTAttachment(string: diagnostic)
                attachment.name = "Restored repurchase pending timeout"; attachment.lifetime = .keepAlways; add(attachment)
            }
            throw error
        }
        let request = try XCTUnwrap(session.allTransactions().first { $0.pendingAskToBuyConfirmation })
        let pendingEntitlements = await storefront.currentTransactions()
        XCTAssertTrue(pendingEntitlements.isEmpty, "The pending request has no current entitlement")
        if purchase.finished { XCTAssertEqual(model.purchaseReport, .pending) }
        else { XCTAssertTrue(model.isBusy) }
        assertFree(model)
        try session.declineAskToBuyTransaction(identifier: request.identifier)
        try await AppStore.sync()
        // The session can reconcile the decline before the purchase API returns.
        let responseDeadline = ContinuousClock.now.advanced(by: askToBuyResponseTimeout)
        do {
            try await eventually("The decline clears the pending flag and grants no entitlement") {
                guard self.session.allTransactions().contains(where: {
                    $0.identifier == request.identifier && !$0.pendingAskToBuyConfirmation
                        && ($0.state == .failed || $0.state == .deferred)
                }) else { return false }
                return await storefront.currentTransactions().isEmpty
            }
        } catch {
            // Preserve the failure. Diagnose only after the original predicate has timed out.
            let pending = session.allTransactions().contains {
                $0.identifier == request.identifier && $0.pendingAskToBuyConfirmation
            }
            let current = await storefront.currentTransactions()
            let exactDeclined = await hasVerifiedCurrentEntitlement(UInt64(request.identifier))
            let diagnostic = "pending=\(pending) current=\(current.count) verifiedUnexpiredXcodeDecline=\(exactDeclined) appPaid=\(model.hasPaidAccess) purchaseFinished=\(purchase.finished)"
            FileHandle.standardError.write(Data(("StoreKitDeclineTimeout " + diagnostic + "\n").utf8))
            let attachment = XCTAttachment(string: diagnostic)
            attachment.name = "Ask to Buy decline timeout — structural state only"
            attachment.lifetime = .keepAlways
            add(attachment)
            throw error
        }
        while !purchase.finished && ContinuousClock.now < responseDeadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        let transactions = session.allTransactions().filter { $0.identifier == request.identifier }
        let pendingCount = transactions.filter { $0.pendingAskToBuyConfirmation }.count
        let purchasedCount = transactions.filter { $0.state == .purchased }.count
        let failedCount = transactions.filter { $0.state == .failed }.count
        let deferredCount = transactions.filter { $0.state == .deferred }.count
        let current = await storefront.currentTransactions()
        let currentCount = current.count
        let verifiedCount = current.filter { if case .verified = $0 { return true }; return false }.count
        let unverifiedCount = current.filter { if case .unverified = $0 { return true }; return false }.count
        let returnedDeclinedRequest = await hasVerifiedCurrentEntitlement(UInt64(request.identifier))
        let diagnostic = "purchaseFinished=\(purchase.finished); modelBusy=\(model.isBusy); pendingFlags=\(pendingCount); purchased=\(purchasedCount); failed=\(failedCount); deferred=\(deferredCount); currentWhilePending=\(pendingEntitlements.count); current=\(currentCount); verified=\(verifiedCount); unverified=\(unverifiedCount); verifiedUnexpiredDeclinedRequest=\(returnedDeclinedRequest); notice=\(String(describing: model.notice))"
        let attachment = XCTAttachment(string: diagnostic)
        attachment.name = "Ask to Buy decline — structural state only"; attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertTrue(purchase.finished, "Purchase call did not finish after decline. " + diagnostic)
        XCTAssertEqual(pendingCount, 0, "Declined request still carries a pending flag. " + diagnostic)
        // iOS 26 retains a deferred row with its pending flag cleared. iOS 27 marks it failed.
        XCTAssertEqual(failedCount + deferredCount, 1, "The parent declined this exact request. " + diagnostic)
        XCTAssertEqual(purchasedCount, 0, "The declined request cannot become a purchase. " + diagnostic)
        XCTAssertEqual(currentCount, 0, "Declined request must not be a current entitlement. " + diagnostic)
        if #available(iOS 27, *), returnedDeclinedRequest {
            XCTAssertEqual(failedCount, 1, diagnostic)
            try await assertInvalidSubscriptionReplay(UInt64(request.identifier))
        } else {
            XCTAssertFalse(returnedDeclinedRequest, diagnostic)
        }
        let unfinished = await storefront.unfinishedTransactions()
        XCTAssertFalse(unfinished.contains { self.id($0) == String(request.identifier) }, diagnostic)
        await model.refresh()
        XCTAssertNil(model.deliveryOutcomes[String(request.identifier)], "A decline must never reach delivery. " + diagnostic)
        // A callback for the expired purchase can update the separate delivery notice.
        // Check what this purchase reported and what the shopper can see.
        switch model.purchaseReport {
        case .pending: XCTAssertTrue(model.statusMessages.contains(.pendingReport))
        case .cancelled: XCTAssertTrue(model.statusMessages.contains(.cancelledReport))
        case .failed(.unavailable): XCTAssertTrue(model.statusMessages.contains(.purchaseFailure(.unavailable)))
        default: XCTFail("Unexpected declined purchase report: \(String(describing: model.purchaseReport)). " + diagnostic)
        }
        assertFree(model)
    }

    private func assertInvalidSubscriptionReplay(_ identifier: UInt64) async throws {
        let products = try await Product.products(for: [productID])
        let subscription = try XCTUnwrap(products.first?.subscription)
        let statuses = try await subscription.status
        XCTAssertEqual(statuses.count, 1)
        let status = try XCTUnwrap(statuses.first)
        XCTAssertEqual(status.state.rawValue, 0, "A declined request must never have a valid subscription state.")
        guard case .verified(let replay) = status.transaction else { return XCTFail("Unverified replay") }
        XCTAssertTrue(replay.id == identifier, "The replay must be the exact declined request.")
        XCTAssertEqual(replay.environment, .xcode)
        XCTAssertEqual(replay.productID, productID)
        XCTAssertTrue(replay.appAccountToken == accountToken, "The replay must belong to the same test customer.")
    }

    private func hasVerifiedCurrentEntitlement(_ identifier: UInt64) async -> Bool {
        var found = false
        for await result in StoreKit.Transaction.currentEntitlements {
            if case .verified(let transaction) = result, transaction.id == identifier,
               transaction.productID == productID, transaction.appAccountToken == accountToken,
               transaction.environment == .xcode, transaction.revocationDate == nil,
               let expiration = transaction.expirationDate, expiration > Date() {
                found = true
            }
        }
        return found
    }

    func testSimulatedPurchaseCancellationGrantsNothing() async throws {
        traceCancellation("body.begin")
        let storefront = TracingStorefront(trace: traceCancellation)
        let model = makeModel(storefront: storefront)
        traceCancellation("model.start.begin")
        await model.start()
        traceCancellation("model.start.end")
        traceCancellation("observer-yield.begin")
        await Task.yield()
        traceCancellation("observer-yield.end")
        _ = try XCTUnwrap(model.offer, "The local fixture must load before checking transaction state")
        defer {
            traceCancellation("model.stop.begin")
            model.stop()
            traceCancellation("model.stop.end")
        }
        traceCancellation("simulated-error.begin")
        try await session.setSimulatedError(.generic(.userCancelled), forAPI: .purchase)
        traceCancellation("simulated-error.end")
        traceCancellation("model.purchase.begin")
        await model.purchase()
        traceCancellation("model.purchase.end")
        // StoreKit may deliver a cancellation result or throw its simulated cancellation error.
        XCTAssertTrue(model.notice == .cancelled || model.notice == .failed(.unavailable))
        // Some StoreKitTest runtimes retain a failed transaction for the cancelled attempt.
        traceCancellation("history.begin")
        let history = session.allTransactions()
        traceCancellation("history.end")
        XCTAssertTrue(history.allSatisfy { $0.state == .failed && !$0.pendingAskToBuyConfirmation },
                      "Unexpected cancellation history states: \(history.map { $0.state.rawValue })")
        let current = await storefront.currentTransactions()
        let unfinished = await storefront.unfinishedTransactions()
        XCTAssertTrue(current.isEmpty, "Cancellation must not create an entitlement")
        XCTAssertTrue(unfinished.isEmpty, "Cancellation must not create an unfinished purchase")
        let summary = XCTAttachment(string: "historyStates=\(history.map { $0.state.rawValue }); current=\(current.count); unfinished=\(unfinished.count)")
        summary.name = "Cancelled purchase — structural state only"
        summary.lifetime = .keepAlways
        add(summary)
        assertFree(model)
        traceCancellation("body.end")
    }

    func testUnverifiedLocalTransactionGrantsNothing() async throws {
        let (storefront, model) = try await loadedModel()
        defer { model.stop() }
        try await session.setSimulatedError(.verification(.invalidSignature), forAPI: .verification)
        let quotedStorefront = try XCTUnwrap(model.offer?.storefrontCountryCode)
        let outcome = try await storefront.purchase(appAccountToken: accountToken, quotedStorefront: quotedStorefront, sandboxOnly: false) { true }
        guard case .unverified = outcome else { return XCTFail("Simulated signature failure must remain unverified") }
        let failure = await model.receive(outcome)
        XCTAssertEqual(failure, .unverified)
        XCTAssertEqual(model.notice, .failed(.unverified))
        assertFree(model)
    }

    func testUnavailableProductKeepsFreeRoute() async throws {
        let model = makeModel(storefront: StoreKitMembershipStorefront())
        defer { model.stop() }
        try await session.setSimulatedError(.generic(.networkError(URLError(.notConnectedToInternet))), forAPI: .loadProducts)
        await model.loadOffer()
        XCTAssertNil(model.offer)
        XCTAssertFalse(model.canPurchase)
        XCTAssertFalse(model.isLoadingOffer)
        assertFree(model)

        try await session.setSimulatedError(nil, forAPI: .loadProducts)
        await model.loadOffer()
        XCTAssertEqual(model.offer?.productID, productID)
        XCTAssertTrue(model.canPurchase)
        XCTAssertTrue(model.statusMessages.isEmpty)
        assertFree(model)
    }

    func testRenewalKeepsOriginalPurchaseAndNoLocalUnlock() async throws {
        let (storefront, model) = try await loadedModel()
        defer { model.stop() }
        // A scheduled renewal can outlive clearTransactions() and reach the next test.
        // Stop this subscription while its original transaction still identifies it.
        addTeardownBlock { @MainActor in
            let purchases = self.session.allTransactions().filter { $0.productIdentifier == self.productID }
            guard let last = purchases.max(by: { $0.identifier < $1.identifier }) else { return }
            // A renewal already in progress can commit after we turn off the
            // previous term. Stop each new term once, within the same deadline.
            var stopped: Set<UInt> = []
            try await self.eventually("The accelerated subscription has stopped renewing and expired before reset",
                                      timeout: .seconds(45)) {
                let history = self.session.allTransactions()
                guard let latest = history.filter({ $0.originalTransactionIdentifier == last.originalTransactionIdentifier })
                    .max(by: { $0.identifier < $1.identifier }) else { return false }
                if latest.autoRenewingEnabled {
                    if stopped.insert(latest.identifier).inserted {
                        try self.session.disableAutoRenewForTransaction(identifier: latest.identifier)
                    }
                    return false
                }
                guard let expiry = latest.expirationDate, expiry <= Date() else { return false }
                return await storefront.currentTransactions().isEmpty
            }
        }
        XCTAssertEqual(session.timeRate, .oneRenewalEveryThirtySeconds)
        XCTAssertFalse(session.shouldEnterBillingRetryOnRenewal)
        // Issuance and current entitlements are separate StoreKit deliveries.
        // Share one deadline from purchase across both, allowing two 30-second
        // clock ticks plus propagation, within CI's 120-second test limit.
        let renewalDeadline = ContinuousClock.now.advanced(by: .seconds(72))
        let original = try await session.buyProduct(identifier: productID, options: [.appAccountToken(accountToken)])
        guard original.environment == .xcode else { throw ScenarioFailure.unexpectedPurchase }
        let originalID = String(original.id)
        // Finish only this fixture purchase once the app sees it in both
        // places. The renewal still goes through normal delivery rules.
        try await eventually("The first term is current and queued for this account before finishing") {
            let current = await storefront.currentTransactions()
            guard current.contains(where: { self.id($0) == originalID }) else { return false }
            let unfinished = await storefront.unfinishedTransactions()
            return unfinished.contains {
                guard case .verified(let purchase) = $0 else { return false }
                return purchase.transactionID == originalID && purchase.productID == self.productID
                    && purchase.appAccountToken == self.accountToken
            }
        }
        await original.finish()
        try await eventually("The previous term is current and its purchase is complete") {
            let current = await storefront.currentTransactions()
            let unfinished = await storefront.unfinishedTransactions()
            return current.contains { self.id($0) == originalID }
                && !unfinished.contains { self.id($0) == originalID }
        }
        // Let the StoreKit test clock issue the second term. Reading the
        // app's entitlements hundreds of times during the first term cannot
        // prove issuance. No forced renewal, restore or sync in this check.
        try await eventually("StoreKitTest issued an automatic second term for the original purchase",
                             timeout: ContinuousClock.now.duration(to: renewalDeadline), poll: .milliseconds(500)) {
            self.session.allTransactions().contains {
                $0.productIdentifier == self.productID &&
                    String($0.originalTransactionIdentifier) == String(original.originalID) &&
                    String($0.identifier) != originalID
            }
        }
        try await eventually("The renewal is current with the original purchase identity and the prior term is no longer current",
                             timeout: ContinuousClock.now.duration(to: renewalDeadline), poll: .milliseconds(500)) {
            let current = await storefront.currentTransactions()
            // A visible renewal alone does not establish that StoreKit has retired
            // the prior entitlement. Check both facts in this same completed read.
            guard !current.contains(where: { self.id($0) == originalID }) else { return false }
            return current.contains {
                guard case .verified(let transaction) = $0 else { return false }
                return transaction.originalTransactionID == String(original.originalID)
                    && transaction.transactionID != originalID
                    && transaction.appAccountToken == self.accountToken
                    && self.session.allTransactions().contains { String($0.identifier) == transaction.transactionID }
            }
        }
        let recovered = await storefront.verifiedCurrentTransaction(after: .unverified(original, .invalidCertificateChain))
        XCTAssertNil(recovered, "A verified renewal cannot stand in for a different transaction on the same account and SKU")
        await model.refresh()
        assertFree(model)
    }

    func testExpirationRemovesCurrentEntitlementAndPreservesFree() async throws {
        _ = try await session.buyProduct(identifier: productID, options: [.appAccountToken(accountToken)])
        try session.expireSubscription(productIdentifier: productID)
        let (storefront, model) = try await loadedModel()
        defer { model.stop() }
        try await eventually("Expired product has no current entitlement") { await storefront.currentTransactions().isEmpty }
        await model.refresh()
        assertFree(model)
    }

    func testRefundRevokesTransactionAndPreservesFree() async throws {
        let purchased = try await session.buyProduct(identifier: productID, options: [.appAccountToken(accountToken)])
        // The session can return before the purchase is visible to the app.
        // Establish the exact active term before issuing its one refund.
        try await requireEnqueuedPurchase(String(purchased.id), productID: productID, accountToken: accountToken)
        try await eventually("The purchase to refund is current for this test customer") {
            guard let result = await StoreKit.Transaction.latest(for: self.productID),
                  case .verified(let transaction) = result, transaction.id == purchased.id,
                  transaction.revocationDate == nil else { return false }
            return await self.hasVerifiedCurrentEntitlement(purchased.id)
        }
        try session.refundTransaction(identifier: UInt(purchased.id))
        try await AppStore.sync()
        try await eventually("The same purchase is revoked and no longer current") {
            guard let result = await StoreKit.Transaction.latest(for: self.productID),
                  case .verified(let transaction) = result, transaction.id == purchased.id,
                  transaction.environment == .xcode, transaction.revocationDate != nil else { return false }
            return await !self.hasVerifiedCurrentEntitlement(purchased.id)
        }
        let (storefront, model) = try await loadedModel()
        defer { model.stop() }
        let current = await storefront.currentTransactions()
        XCTAssertTrue(current.isEmpty)
        let recovered = await storefront.verifiedCurrentTransaction(after: .unverified(purchased, .invalidCertificateChain))
        XCTAssertNil(recovered, "A revoked purchase cannot be recovered from its rejected update")
        await model.refresh()
        assertFree(model)
    }

    func testBillingRetryWithoutGraceDoesNotGrantPaidAccess() async throws {
        try await checkBillingFailure(graceEnabled: false, expected: .inBillingRetryPeriod)
    }

    func testBillingGraceStillRequiresServiceVerification() async throws {
        try await checkBillingFailure(graceEnabled: true, expected: .inGracePeriod)
    }

    private func checkBillingFailure(graceEnabled: Bool, expected: Product.SubscriptionInfo.RenewalState) async throws {
        session.billingGracePeriodIsEnabled = graceEnabled
        _ = try await session.buyProduct(identifier: productID, options: [.appAccountToken(accountToken)])
        session.shouldEnterBillingRetryOnRenewal = true
        try session.forceRenewalOfSubscription(productIdentifier: productID)
        let products = try await Product.products(for: [productID])
        let product = try XCTUnwrap(products.first)
        let subscription = try XCTUnwrap(product.subscription)
        try await eventually("Configured billing failure reaches the expected StoreKit state") {
            try await subscription.status.contains { $0.state == expected }
        }
        let (_, model) = try await loadedModel()
        defer { model.stop() }
        await model.refresh()
        assertFree(model)
    }

    private func loadedModel(tracing: TracingStorefront? = nil) async throws -> (StoreKitMembershipStorefront, MembershipModel) {
        let storefront = tracing?.base ?? StoreKitMembershipStorefront()
        let adapter: any MembershipStorefront = if let tracing { tracing } else { storefront }
        let model = makeModel(storefront: adapter)
        await model.start() // Production coordinator starts observation before the user can purchase.
        await Task.yield() // Let the observer enter Transaction.updates before initiating a purchase.
        _ = try XCTUnwrap(model.offer, "The local fixture must load before checking transaction state")
        return (storefront, model)
    }

    // One forwarding call in the original task for each StoreKit operation.
    // Returning the original update stream avoids adding a consumer/task/retry.
    @MainActor private final class TracingStorefront: MembershipStorefront {
        enum PurchaseStage: String { case beforeStorefront, checkingOffer, authorizationRejected, authorizedForStoreKit }
        var purchaseStage = PurchaseStage.beforeStorefront
        let base = StoreKitMembershipStorefront()
        private let trace: (StaticString) -> Void
        init(trace: @escaping (StaticString) -> Void) { self.trace = trace }

        func load(productID: String) async throws -> MembershipOffer {
            trace("storefront.load.begin")
            defer { trace("storefront.load.end") }
            return try await base.load(productID: productID)
        }
        func isVerifiedSandboxApp() async -> Bool { await base.isVerifiedSandboxApp() }
        func purchase(appAccountToken: UUID, quotedStorefront: String, sandboxOnly: Bool,
                      stillAuthorized: @MainActor () -> Bool) async throws -> MembershipPurchaseOutcome {
            trace("storefront.purchase.begin")
            defer { trace("storefront.purchase.end") }
            purchaseStage = .checkingOffer
            return try await base.purchase(appAccountToken: appAccountToken, quotedStorefront: quotedStorefront,
                                           sandboxOnly: sandboxOnly) {
                let allowed = stillAuthorized()
                self.purchaseStage = allowed ? .authorizedForStoreKit : .authorizationRejected
                return allowed
            }
        }
        func currentTransactions() async -> [MembershipPurchaseOutcome] {
            trace("storefront.current.begin")
            defer { trace("storefront.current.end") }
            return await base.currentTransactions()
        }
        func unfinishedTransactions() async -> [MembershipPurchaseOutcome] {
            trace("storefront.unfinished.begin")
            defer { trace("storefront.unfinished.end") }
            return await base.unfinishedTransactions()
        }
        func updates(for productID: String) -> AsyncStream<MembershipPurchaseOutcome> {
            trace("storefront.updates.begin")
            defer { trace("storefront.updates.end") }
            return base.updates(for: productID)
        }
        func finish(transactionID: String) async {
            trace("storefront.finish.begin")
            defer { trace("storefront.finish.end") }
            await base.finish(transactionID: transactionID)
        }
        func sync() async throws {
            trace("storefront.sync.begin")
            defer { trace("storefront.sync.end") }
            try await base.sync()
        }
    }

    private final class PurchaseProbe {
        var finished = false
    }
    private func beginPurchase(_ model: MembershipModel) -> PurchaseProbe {
        let probe = PurchaseProbe()
        let completion = XCTestExpectation(description: "This case's StoreKit purchase returned")
        let task = Task { @MainActor in
            await model.purchase()
            probe.finished = true
            completion.fulfill()
        }
        addTeardownBlock { @MainActor in
            guard !probe.finished else { return }
            // A timed-out Ask to Buy call held the hosted payment queue for another 40s.
            // Keep this session's settings until its call returns, before tearDown resets them.
            if await XCTWaiter.fulfillment(of: [completion], timeout: 45) != .completed {
                task.cancel()
                XCTFail("The StoreKit purchase was still open at teardown. Payment queue cleanup is unconfirmed.")
            }
        }
        return probe
    }

    private func makeModel(storefront: any MembershipStorefront) -> MembershipModel {
        MembershipModel(configuration: MembershipConfiguration(productID: productID,
            privacyURL: URL(string: "https://example.invalid/privacy"), termsURL: URL(string: "https://example.invalid/terms")),
            context: MembershipContext(purchaserID: "local-test-adult", purchaserName: "Local test adult",
                householdID: "local-test-household", householdName: "Local test household", appAccountToken: accountToken),
            service: LocalPurchaseContext(accountToken: accountToken), storefront: storefront)
    }

    private func assertFree(_ model: MembershipModel, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(model.hasPaidAccess, file: file, line: line)
        XCTAssertNil(model.state.snapshot, file: file, line: line)
        XCTAssertTrue(model.state.freeRecordsAndExportAvailable, file: file, line: line)
        XCTAssertTrue(model.state.freeManualPlanningAvailable, file: file, line: line)
        XCTAssertFalse(model.state.grantsShopperAuthority, file: file, line: line)
        XCTAssertFalse(model.canManageSeats, file: file, line: line)
    }

    private func verified(_ outcome: MembershipPurchaseOutcome) throws -> SignedMembershipTransaction {
        if case .verified(let transaction) = outcome { return transaction }
        XCTFail("Expected a verified local StoreKit transaction")
        throw ScenarioFailure.unexpectedPurchase
    }
    private func id(_ outcome: MembershipPurchaseOutcome) -> String? {
        if case .verified(let transaction) = outcome { return transaction.transactionID }; return nil
    }
    private func eventually(_ description: String, timeout: Duration = .seconds(10),
                            poll: Duration = .milliseconds(100), condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        repeat {
            if try await condition() { return }
            try await Task.sleep(for: poll)
        } while ContinuousClock.now < deadline
        XCTFail(description)
        throw ScenarioFailure.timeout
    }
    private enum ScenarioFailure: Error { case unexpectedPurchase, timeout }
}


// On iOS 27 a purchase can return before the first write to Transaction.unfinished.
// An immediate fixture finish or in-memory acknowledgment can race that write
// and leave a completed purchase in the queue.
@MainActor private func requireEnqueuedPurchase(_ id: String, productID: String, accountToken: UUID) async throws {
    guard #available(iOS 27, *) else { return }
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    repeat {
        for await result in StoreKit.Transaction.unfinished {
            if case .verified(let transaction) = result, transaction.environment == .xcode,
               transaction.productID == productID, transaction.appAccountToken == accountToken,
               String(transaction.id) == id { return }
        }
        try await Task.sleep(for: .milliseconds(100))
    } while ContinuousClock.now < deadline
    XCTFail("StoreKit must enqueue the verified purchase before acknowledgment.")
    throw MembershipFailure.unverified
}

// StoreKit supplies real local transactions while the household delivery service is unavailable.
@MainActor private struct LocalPurchaseContext: MembershipEntitlementService {
    let accountToken: UUID
    func renewalNoticeContact(householdID: String, settingEnabledTo enabled: Bool?) async throws -> RenewalNoticeContact { throw MembershipFailure.notConfigured }
    func purchaseContext(householdID: String) async throws -> MembershipBillingIdentity { .init(appAccountToken: accountToken) }
    func claimCheckout(householdID: String, requestID: UUID, storefront: String) async throws -> MembershipCheckoutClaim {
        .init(requestID: requestID, appAccountToken: accountToken, purchaseToken: accountToken)
    }
    func admitSheet(householdID: String, requestID: UUID) async throws {}
    func cancelCheckout(householdID: String, requestID: UUID, unopenedOnly: Bool, confirmedFor: UUID?) async throws {}
    func submit(_ transaction: SignedMembershipTransaction, context: MembershipContext) async throws -> MembershipDeliveryReceipt { throw MembershipFailure.notConfigured }
    func fetch(context: MembershipContext) async throws -> MembershipSnapshot { throw MembershipFailure.notConfigured }
    func seatCandidates(context: MembershipContext) async throws -> [MembershipSeat] { throw MembershipFailure.notConfigured }
    func replaceSeat(userID: String?, replacingUserID: String?, context: MembershipContext, revision: Int) async throws -> MembershipSnapshot { throw MembershipFailure.notConfigured }
}

/// The local Apple purchase must match this household before the test service acknowledges delivery.
@MainActor private final class LocalDurablePurchaseContext: MembershipEntitlementService {
    let purchaser = MembershipSeat(userID: "local-purchaser", displayName: "Test purchaser", isAdult: true)
    let secondAdult = MembershipSeat(userID: "local-planner", displayName: "Test planner", isAdult: true)
    private let householdID = "local-test-household"
    private let productID: String
    private let accountToken: UUID
    private let expiry = Date().addingTimeInterval(3600)
    private var seats: [MembershipSeat] = []
    private var revision = 0
    private(set) var originalTransactionID: String?
    private(set) var activationWrites = 0
    private(set) var seatWrites = 0

    init(productID: String, accountToken: UUID) {
        self.productID = productID
        self.accountToken = accountToken
    }

    func context(for member: MembershipSeat, accountToken: UUID?) -> MembershipContext {
        MembershipContext(purchaserID: member.userID, purchaserName: member.displayName,
            householdID: householdID, householdName: "Test household", appAccountToken: accountToken)
    }

    func renewalNoticeContact(householdID: String, settingEnabledTo enabled: Bool?) async throws -> RenewalNoticeContact {
        throw MembershipFailure.notConfigured
    }

    func purchaseContext(householdID: String) async throws -> MembershipBillingIdentity {
        guard householdID == self.householdID else { throw MembershipFailure.unavailable }
        return .init(appAccountToken: accountToken)
    }

    func claimCheckout(householdID: String, requestID: UUID, storefront: String) async throws -> MembershipCheckoutClaim {
        guard householdID == self.householdID, storefront == "USA" else { throw MembershipFailure.unavailable }
        return .init(requestID: requestID, appAccountToken: accountToken, purchaseToken: accountToken)
    }
    func admitSheet(householdID: String, requestID: UUID) async throws {}
    func cancelCheckout(householdID: String, requestID: UUID, unopenedOnly: Bool, confirmedFor: UUID?) async throws {}

    func submit(_ transaction: SignedMembershipTransaction, context: MembershipContext) async throws -> MembershipDeliveryReceipt {
        guard context.householdID == householdID, context.purchaserID == purchaser.userID else { throw MembershipFailure.wrongHousehold }
        guard transaction.appAccountToken == accountToken, transaction.productID == productID,
              !transaction.originalTransactionID.isEmpty, !transaction.signedTransactionInfo.isEmpty else { throw MembershipFailure.unverified }
        if originalTransactionID == nil {
            try await requireEnqueuedPurchase(transaction.transactionID, productID: productID, accountToken: accountToken)
        }
        if let originalTransactionID {
            guard originalTransactionID == transaction.originalTransactionID else { throw MembershipFailure.accountMismatch }
        } else {
            originalTransactionID = transaction.originalTransactionID
            activationWrites += 1
            revision += 1
            seats = [purchaser]
        }
        return .init(acceptedTransactionID: transaction.transactionID, durable: true, snapshot: snapshot(for: context))
    }

    func fetch(context: MembershipContext) async throws -> MembershipSnapshot {
        guard context.householdID == householdID else { throw MembershipFailure.wrongHousehold }
        return snapshot(for: context)
    }

    func seatCandidates(context: MembershipContext) async throws -> [MembershipSeat] {
        guard context.purchaserID == purchaser.userID else { throw MembershipFailure.notPurchaser }
        return [purchaser, secondAdult]
    }

    func replaceSeat(userID: String?, replacingUserID: String?, context: MembershipContext, revision reviewedRevision: Int) async throws -> MembershipSnapshot {
        guard context.householdID == householdID, context.purchaserID == purchaser.userID else { throw MembershipFailure.notPurchaser }
        guard reviewedRevision == revision, seats == [purchaser], userID == secondAdult.userID, replacingUserID == nil else {
            throw MembershipFailure.refreshRequired
        }
        seats.append(secondAdult)
        seatWrites += 1
        revision += 1
        return snapshot(for: context)
    }

    private func snapshot(for context: MembershipContext) -> MembershipSnapshot {
        let now = Date()
        let active = seats.contains { $0.userID == context.purchaserID }
        return .init(householdID: householdID, purchaserID: active ? purchaser.userID : context.purchaserID,
            revision: active ? revision : 0, status: active ? .active : .free,
            expiresAt: active ? expiry : nil, graceExpiresAt: nil, verifiedAt: now, validUntil: now.addingTimeInterval(60),
            seats: active ? seats : [])
    }
}
