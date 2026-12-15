import Foundation

/// The shopper's private record of a service request. Neither a requested amount nor a
/// later credit is a discount printed on the receipt or a change to a checkout payment.
public struct CouponRecovery: Codable, Equatable, Sendable {
    public enum Status: Codable, Equatable, Sendable {
        case open(followUp: MealDay?)
        case closedWithoutCredit
        case credited(amount: Money, postedOn: MealDay, confirmedOn: MealDay)
    }

    public enum Action: Sendable {
        case save(expected: Money, followUp: MealDay?)
        case closeWithoutCredit
        case confirmPostedCredit(amount: Money, postedOn: MealDay)
        case reopen
    }

    public let expected: Money
    public let status: Status

    public var isOpen: Bool {
        if case .open = status { return true }
        return false
    }

    public var followUp: MealDay? {
        if case .open(let day) = status { return day }
        return nil
    }

    public func isDue(at date: Date) -> Bool {
        guard let followUp, let today = try? MealDay(date: date, timeZoneIdentifier: followUp.timeZoneIdentifier)
        else { return false }
        return followUp.iso8601 <= today.iso8601
    }

    static func validAmount(_ value: Money, currency: Currency) -> Bool {
        value.currency == currency && (1...1_000_000_000).contains(value.minorUnits)
    }

    func validate(currency: Currency, purchase: MealDay) throws {
        guard Self.validAmount(expected, currency: currency) else { throw LedgerError.invalid("couponExpected") }
        func validateDate(_ day: MealDay) throws {
            try day.validate()
            guard day.timeZoneIdentifier == purchase.timeZoneIdentifier, day.iso8601 >= purchase.iso8601
            else { throw LedgerError.invalid("couponRecoveryDate") }
        }
        switch status {
        case .open(let followUp):
            if let followUp { try validateDate(followUp) }
        case .closedWithoutCredit: break
        case let .credited(amount, postedOn, confirmedOn):
            try validateDate(postedOn)
            try validateDate(confirmedOn)
            guard Self.validAmount(amount, currency: currency), postedOn.iso8601 <= confirmedOn.iso8601
            else { throw LedgerError.invalid("couponPostedCredit") }
        }
    }
}

extension PinnedShopCoupon {
    mutating func applyRecovery(_ action: CouponRecovery.Action, currency: Currency, at date: Date) throws {
        guard missingQualifyingDiscount, let receipt else { throw LedgerError.stalePreview }
        let today = try MealDay(date: date, timeZoneIdentifier: receipt.day.timeZoneIdentifier)
        let next: CouponRecovery
        switch action {
        case let .save(expected, followUp):
            guard recovery?.isOpen != false else { throw LedgerError.stalePreview }
            if let followUp, followUp != recovery?.followUp, followUp.iso8601 < today.iso8601 {
                throw LedgerError.invalid("couponRecoveryDate")
            }
            next = CouponRecovery(expected: expected, status: .open(followUp: followUp))
        case .closeWithoutCredit:
            guard let recovery, recovery.isOpen else { throw LedgerError.stalePreview }
            next = CouponRecovery(expected: recovery.expected, status: .closedWithoutCredit)
        case let .confirmPostedCredit(amount, postedOn):
            guard let recovery, recovery.isOpen else { throw LedgerError.stalePreview }
            next = CouponRecovery(expected: recovery.expected,
                                  status: .credited(amount: amount, postedOn: postedOn, confirmedOn: today))
        case .reopen:
            guard let recovery, !recovery.isOpen else { throw LedgerError.stalePreview }
            next = CouponRecovery(expected: recovery.expected, status: .open(followUp: nil))
        }
        try next.validate(currency: currency, purchase: receipt.day)
        recovery = next
    }
}

/// Allowlist for the customer-facing display. No other receipt rows, shopping list
/// fields, retailer URLs, identifiers, totals or private case history cross this boundary.
public struct CouponStoreNote: Equatable, Sendable {
    public let item: String
    public let purchasedOn: String
    public let packs: Int
    public let qualifyingSize: String
    public let minimumPacks: Int
    public let validThrough: String
    public let expected: Money

    public init?(_ coupon: PinnedShopCoupon) {
        guard coupon.missingQualifyingDiscount, let receipt = coupon.receipt,
              let packs = receipt.check.packCount, let recovery = coupon.recovery, recovery.isOpen else { return nil }
        // OCR can span several lines. Never continue onto an adjacent purchase.
        func firstLine(_ text: String) -> String {
            text.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        }
        item = firstLine(receipt.itemWording)
        guard !item.isEmpty else { return nil }
        purchasedOn = receipt.day.iso8601
        self.packs = packs
        qualifyingSize = firstLine(coupon.terms.qualifyingSize)
        minimumPacks = coupon.terms.minimumPacks
        validThrough = coupon.terms.validThrough.iso8601
        expected = recovery.expected
    }
}

/// Count each saved request once. A closed request is not proof of a credit.
public struct CouponRecoverySummary: Equatable, Sendable {
    public private(set) var open = 0
    public private(set) var closedWithoutCredit = 0
    public private(set) var credited = 0
    public private(set) var nextFollowUp: CouponRecovery?

    public init(_ workspace: LedgerWorkspace) {
        for shop in workspace.shops {
            for line in shop.lines where !line.isTrashed {
                guard let request = line.pinnedCoupon?.recovery else { continue }
                switch request.status {
                case .closedWithoutCredit: closedWithoutCredit += 1
                case .credited: credited += 1
                case .open(let day):
                    open += 1
                    guard let day else { continue }
                    if let earliest = nextFollowUp?.followUp, earliest.iso8601 <= day.iso8601 { continue }
                    nextFollowUp = request
                }
            }
        }
    }
}
