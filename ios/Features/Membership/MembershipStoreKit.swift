import Foundation
import StoreKit

struct MembershipOffer: Equatable, Sendable {
    let productID: String
    let storefrontCountryCode: String
    let displayName: String
    let displayPrice: String
    let periodValue: Int
    let periodUnit: PeriodUnit
    enum PeriodUnit: String, Sendable { case day, week, month, year }

    func canQuoteNewSubscription(contact: RenewalNoticeContact? = nil, verifiedSandbox: Bool = false) -> Bool {
        switch storefrontCountryCode {
        case "USA": return true
        case "MEX": return contact?.canEnroll(verifiedSandbox: verifiedSandbox) == true
        default: return false
        }
    }

    var localizedPeriod: String {
        var components = DateComponents()
        switch periodUnit {
        case .day: components.day = periodValue
        case .week: components.weekOfMonth = periodValue
        case .month: components.month = periodValue
        case .year: components.year = periodValue
        }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 1
        return formatter.string(from: components) ?? String(periodValue)
    }
}

enum MembershipPurchaseOutcome: Sendable {
    case verified(SignedMembershipTransaction), pending, cancelled, unverified
}

@MainActor protocol MembershipStorefront {
    func load(productID: String) async throws -> MembershipOffer
    func isVerifiedSandboxApp() async -> Bool
    func purchase(appAccountToken: UUID, quotedStorefront: String, sandboxOnly: Bool,
                  stillAuthorized: @MainActor () -> Bool) async throws -> MembershipPurchaseOutcome
    func currentTransactions() async -> [MembershipPurchaseOutcome]
    func unfinishedTransactions() async -> [MembershipPurchaseOutcome]
    func updates(for productID: String) -> AsyncStream<MembershipPurchaseOutcome>
    func finish(transactionID: String) async
    func sync() async throws
}

/// StoreKit verifies on-device first. Shared access is still only granted by the server.
@MainActor final class StoreKitMembershipStorefront: MembershipStorefront {
    private var product: Product?
    private var offerCountry: String?
    private var transactions: [String: StoreKit.Transaction] = [:]
    private var productID: String?

    static func matchesMexicanStorefront(country: String, currency: String) -> Bool {
        (country == "MEX") == (currency == "MXN")
    }

    func load(productID: String) async throws -> MembershipOffer {
        self.productID = productID
        product = nil
        offerCountry = nil
        guard let country = await Storefront.current?.countryCode, !country.isEmpty,
              let loaded = try await Product.products(for: [productID]).first(where: { $0.id == productID }),
              loaded.type == .autoRenewable, let subscription = loaded.subscription,
              subscription.subscriptionPeriod.unit == .year, subscription.subscriptionPeriod.value == 1,
              subscription.introductoryOffer == nil, !loaded.isFamilyShareable,
              Self.matchesMexicanStorefront(country: country, currency: loaded.priceFormatStyle.currencyCode),
              await Storefront.current?.countryCode == country else {
            throw MembershipFailure.unavailable
        }
        product = loaded
        offerCountry = country
        return MembershipOffer(productID: loaded.id, storefrontCountryCode: country, displayName: loaded.displayName,
                               displayPrice: loaded.displayPrice, periodValue: subscription.subscriptionPeriod.value,
                               periodUnit: .year)
    }

    func isVerifiedSandboxApp() async -> Bool {
        guard case .verified(let app) = try? await AppTransaction.shared else { return false }
        return app.environment == .sandbox
    }

    func purchase(appAccountToken: UUID, quotedStorefront: String, sandboxOnly: Bool,
                  stillAuthorized: @MainActor () -> Bool) async throws -> MembershipPurchaseOutcome {
        if sandboxOnly {
            guard await isVerifiedSandboxApp() else { throw MembershipFailure.unavailable }
        }
        guard ["USA", "MEX"].contains(quotedStorefront), let quoted = product, offerCountry == quotedStorefront else { throw MembershipFailure.unavailable }
        // StoreKit can update its product catalog before its storefront changes.
        // Compare a fresh product with the exact offer shown before opening payment.
        let fresh = try await load(productID: quoted.id)
        guard fresh.storefrontCountryCode == quotedStorefront, let product,
              product.price == quoted.price, fresh.displayPrice == quoted.displayPrice,
              product.priceFormatStyle.currencyCode == quoted.priceFormatStyle.currencyCode,
              stillAuthorized() else { throw MembershipFailure.unavailable }
        switch try await product.purchase(options: [.appAccountToken(appAccountToken)]) {
        case .success(let result): return await convert(result) ?? .unverified
        case .pending: return .pending
        case .userCancelled: return .cancelled
        @unknown default: return .unverified
        }
    }

    func currentTransactions() async -> [MembershipPurchaseOutcome] {
        var outcomes: [MembershipPurchaseOutcome] = []
        for await result in StoreKit.Transaction.currentEntitlements {
            if let value = await convert(result) { outcomes.append(value) }
        }
        return outcomes
    }

    func unfinishedTransactions() async -> [MembershipPurchaseOutcome] {
        var outcomes: [MembershipPurchaseOutcome] = []
        for await result in StoreKit.Transaction.unfinished {
            if let value = await convert(result) { outcomes.append(value) }
        }
        return outcomes
    }

    func updates(for productID: String) -> AsyncStream<MembershipPurchaseOutcome> {
        self.productID = productID
        return AsyncStream { continuation in
            let task = Task { @MainActor [weak self] in
                for await result in StoreKit.Transaction.updates {
                    guard !Task.isCancelled, let self else { break }
                    guard let value = await self.convert(result) else { continue }
                    continuation.yield(value)
                    if case .unverified = value,
                       let recovered = await self.verifiedCurrentTransaction(after: result) {
                        continuation.yield(recovered)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func verifiedCurrentTransaction(after update: VerificationResult<StoreKit.Transaction>) async -> MembershipPurchaseOutcome? {
        guard case .unverified(let rejected, .invalidCertificateChain) = update,
              rejected.productID == productID else { return nil }
        // The rejected update only identifies what to look up. Submit a signed
        // transaction only if StoreKit separately verifies that exact purchase.
        for await result in StoreKit.Transaction.currentEntitlements {
            guard !Task.isCancelled else { break }
            if case .verified(let current) = result,
               current.id == rejected.id, current.productID == productID,
               current.environment == rejected.environment, current.appAccountToken == rejected.appAccountToken,
               current.revocationDate == nil, !current.isUpgraded,
               let expiry = current.expirationDate, expiry > Date() {
                return await convert(result)
            }
        }
        return nil
    }

    func finish(transactionID: String) async {
        guard let transaction = transactions[transactionID] else { return }
        await transaction.finish()
        transactions.removeValue(forKey: transactionID)
    }

    func sync() async throws { try await AppStore.sync() }

    private func convert(_ result: VerificationResult<StoreKit.Transaction>) async -> MembershipPurchaseOutcome? {
        switch result {
        case .verified(let transaction):
            guard transaction.productID == productID else { return nil }
            // iOS 27 StoreKitTest can replay a declined Ask to Buy request as a
            // signed purchase in every queue. Its matching subscription has
            // state 0. Never submit or finish that synthetic record.
            if #available(iOS 27, *), transaction.environment == .xcode,
               transaction.productType == .autoRenewable,
               let status = await transaction.subscriptionStatus, status.state.rawValue == 0,
               case .verified(let reported) = status.transaction, reported.id == transaction.id {
                return nil
            }
            transactions[String(transaction.id)] = transaction
            return .verified(SignedMembershipTransaction(transactionID: String(transaction.id),
                originalTransactionID: String(transaction.originalID), productID: transaction.productID,
                signedTransactionInfo: result.jwsRepresentation, appAccountToken: transaction.appAccountToken))
        case .unverified(let transaction, _):
            return transaction.productID == productID ? .unverified : nil
        }
    }
}
