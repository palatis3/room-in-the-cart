import Foundation

public enum LedgerError: Error, Equatable, Sendable {
    case invalid(String)
    case notFound(UUID)
    case duplicateDecisionRequired(UUID)
    case incompatibleMatch
    case excludedIngredient(String)
    case allocationExceedsQuantity
    case stalePreview
    case alreadyUndone
}

public enum FulfillmentMode: String, Codable, CaseIterable, Sendable { case pickup, delivery, inStore }
public enum BudgetScope: String, Codable, CaseIterable, Sendable { case wholeShop, dinnersOnly, selectedItems }
public enum CapFirmness: String, Codable, CaseIterable, Sendable { case firm, flexible }

/// Manually entered retailer evidence. This is not a calculated checkout quote.
public struct LedgerRetailerPreview: Codable, Equatable, Sendable {
    public var total: Money?
    public var source: String
    public var capturedAt: Date
    public var includedCharges: [String]
    public var screenshot: ReviewedCheckoutImage?
    public init(total: Money? = nil, source: String, capturedAt: Date, includedCharges: [String] = [], screenshot: ReviewedCheckoutImage? = nil) {
        self.total = total; self.source = source; self.capturedAt = capturedAt; self.includedCharges = includedCharges; self.screenshot = screenshot
    }
    public func validate() throws {
        try ledgerText(source, nonempty: true, maximum: 2048); try ledgerDate(capturedAt)
        guard total.map({ $0.minorUnits >= 0 }) ?? true, includedCharges.count <= 100 else { throw LedgerError.invalid("retailerPreview") }
        if let screenshot { try screenshot.validate(); guard screenshot.displayedTotal == total else { throw LedgerError.invalid("checkoutImageTotal") } }
        for charge in includedCharges { try ledgerText(charge, nonempty: true, maximum: 512) }
    }
}

public struct ShopBasis: Codable, Equatable, Sendable {
    public var branch: String
    public var mode: FulfillmentMode
    public var slot: Date?
    public var timeZoneIdentifier: String
    public var cap: Money?
    public var capScope: BudgetScope
    public var currency: Currency
    public var capFirmness: CapFirmness
    public var fixedReserve: Money?
    public var knownFees: Money?
    public var retailerPreview: LedgerRetailerPreview?

    public init(branch: String = "", mode: FulfillmentMode = .pickup, slot: Date? = nil,
                timeZoneIdentifier: String = TimeZone.current.identifier, cap: Money? = nil,
                capScope: BudgetScope = .wholeShop, currency: Currency = .usd,
                capFirmness: CapFirmness = .firm, fixedReserve: Money? = nil, knownFees: Money? = nil,
                retailerPreview: LedgerRetailerPreview? = nil) {
        self.branch = branch; self.mode = mode; self.slot = slot
        self.timeZoneIdentifier = timeZoneIdentifier; self.cap = cap; self.capScope = capScope
        self.currency = currency; self.capFirmness = capFirmness
        self.fixedReserve = fixedReserve; self.knownFees = knownFees; self.retailerPreview = retailerPreview
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        branch = try values.decode(String.self, forKey: .branch)
        mode = try values.decode(FulfillmentMode.self, forKey: .mode)
        slot = try values.decodeIfPresent(Date.self, forKey: .slot)
        timeZoneIdentifier = try values.decode(String.self, forKey: .timeZoneIdentifier)
        cap = try values.decodeIfPresent(Money.self, forKey: .cap)
        capScope = try values.decode(BudgetScope.self, forKey: .capScope)
        currency = try values.decodeIfPresent(Currency.self, forKey: .currency) ?? .usd
        capFirmness = try values.decode(CapFirmness.self, forKey: .capFirmness)
        fixedReserve = try values.decodeIfPresent(Money.self, forKey: .fixedReserve)
        knownFees = try values.decodeIfPresent(Money.self, forKey: .knownFees)
        retailerPreview = try values.decodeIfPresent(LedgerRetailerPreview.self, forKey: .retailerPreview)
    }

    public struct RetailerTerms: Equatable, Sendable {
        let branch: String
        let mode: FulfillmentMode
        let slot: Date?
        let timeZoneIdentifier: String
        let scope: BudgetScope
        let currency: Currency
    }

    public var retailerTerms: RetailerTerms {
        RetailerTerms(branch: branch, mode: mode, slot: slot, timeZoneIdentifier: timeZoneIdentifier,
                      scope: capScope, currency: currency)
    }

    public func validate() throws {
        try ledgerText(branch, maximum: 512)
        guard TimeZone(identifier: timeZoneIdentifier) != nil else { throw LedgerError.invalid("timeZone") }
        try ledgerDate(slot); try retailerPreview?.validate()
        if let screenshot = retailerPreview?.screenshot {
            guard screenshot.charges.compactMap(\.amount).allSatisfy({ $0.currency == currency }) else {
                throw LedgerError.invalid("checkoutImageCurrency")
            }
        }
        for amount in [cap, fixedReserve, knownFees, retailerPreview?.total].compactMap({ $0 }) {
            guard amount.minorUnits >= 0, amount.currency == currency else { throw LedgerError.invalid("money") }
        }
    }
}

/// A meal night is a civil day in an explicit zone, not a UTC instant.
public struct MealDay: Codable, Equatable, Hashable, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int
    public let timeZoneIdentifier: String

    public init(year: Int, month: Int, day: Int, timeZoneIdentifier: String) throws {
        self.year = year; self.month = month; self.day = day; self.timeZoneIdentifier = timeZoneIdentifier
        try validate()
    }

    public init(date: Date, timeZoneIdentifier: String) throws {
        try ledgerDate(date)
        guard let zone = TimeZone(identifier: timeZoneIdentifier) else { throw LedgerError.invalid("timeZone") }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        try self.init(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0,
                      timeZoneIdentifier: timeZoneIdentifier)
    }

    public init?(iso8601: String, timeZoneIdentifier: String) {
        let parts = iso8601.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              let saved = try? Self(year: year, month: month, day: day, timeZoneIdentifier: timeZoneIdentifier),
              saved.iso8601 == iso8601 else { return nil }
        self = saved
    }

    public var date: Date? {
        guard let zone = TimeZone(identifier: timeZoneIdentifier) else { return nil }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
    }

    public var iso8601: String { String(format: "%04d-%02d-%02d", year, month, day) }

    /// Calendar grouping preserves the saved day label across pickup time-zone changes.
    public func hasSameCivilDate(as other: MealDay) -> Bool {
        year == other.year && month == other.month && day == other.day
    }

    public func validate() throws {
        guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day),
              let zone = TimeZone(identifier: timeZoneIdentifier), let date else {
            throw LedgerError.invalid("mealDay")
        }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard parts.year == year, parts.month == month, parts.day == day else { throw LedgerError.invalid("mealDay") }
    }
}

public struct ServingGroup: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public var servings: Rational
    public var isProtected: Bool
    public init(id: UUID = UUID(), name: String, servings: Rational, isProtected: Bool = false) {
        self.id = id; self.name = name; self.servings = servings; self.isProtected = isProtected
    }
}

public struct MealIngredient: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public var quantity: Quantity?
    public var notes: String
    public var exclusions: [String]
    /// Alternate names for the same ingredient form, such as cooked rice / arroz cocido.
    /// These are names only. They cannot establish the contents of a packaged food.
    public var formNames: [String]? = nil
    /// Verbatim ingredient line in an imported recipe, including any unconfirmed package or range.
    public var originalWording: String?
    /// Older blank amounts remain unresolved. Only an explicit review can set this flag.
    public var checkedWithoutAmount: Bool?
    var contributionWording: String {
        if let originalWording, originalWording.utf8.count <= StagedListImport.maximumOriginalLineBytes { return originalWording }
        return quantity?.originalLiteral ?? name
    }
    public init(id: UUID = UUID(), name: String, quantity: Quantity?, notes: String = "", exclusions: [String] = [],
                originalWording: String? = nil, checkedWithoutAmount: Bool = false) {
        self.originalWording = originalWording
        self.checkedWithoutAmount = checkedWithoutAmount ? true : nil
        self.id = id; self.name = name; self.quantity = quantity; self.notes = notes; self.exclusions = exclusions
    }
}

public struct MealTemplate: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var revision: Int
    public var title: String
    public var servings: Rational
    public var ingredients: [MealIngredient]
    public var notes: String
    public var sourceURL: String?
    public var eligibilityEvidence: MealEligibilityEvidence? = nil
    public var sourceEvidence: RecipeSourceEvidence? = nil
    public var recipeSteps: [RecipeStep]? = nil
    public var exclusions: [String]
    public var servingGroups: [ServingGroup]
    public var leadTimeMinutes: Int?
    public var completedSteps: [String]

    public init(id: UUID = UUID(), title: String, servings: Rational = .one,
                ingredients: [MealIngredient] = [], notes: String = "", sourceURL: String? = nil,
                exclusions: [String] = [], revision: Int = 0, servingGroups: [ServingGroup] = [],
                leadTimeMinutes: Int? = nil, completedSteps: [String] = [], sourceEvidence: RecipeSourceEvidence? = nil, recipeSteps: [RecipeStep]? = nil) {
        self.id = id; self.revision = revision; self.title = title; self.servings = servings
        self.ingredients = ingredients; self.notes = notes; self.sourceURL = sourceURL
        self.exclusions = exclusions; self.servingGroups = servingGroups
        self.leadTimeMinutes = leadTimeMinutes; self.completedSteps = completedSteps
        self.sourceEvidence = sourceEvidence
        self.recipeSteps = recipeSteps
    }

    public func validate() throws {
        try ledgerText(title, nonempty: true, maximum: 512); try ledgerText(notes)
        if let sourceURL { try ledgerText(sourceURL, maximum: 2048) }
        try eligibilityEvidence?.validate()
        try sourceEvidence?.validate()
        if let recipeSteps { try RecipeStep.validate(recipeSteps, ingredientCount: ingredients.count) }
        try validateExclusions(exclusions)
        guard revision >= 0, servings > .zero, ingredients.count <= 200,
              servingGroups.count <= 100, completedSteps.count <= 100,
              leadTimeMinutes.map({ (0...525_600).contains($0) }) ?? true else { throw LedgerError.invalid("mealTemplate") }
        try uniqueIDs(ingredients.map(\.id)); try uniqueIDs(servingGroups.map(\.id))
        for ingredient in ingredients {
            try ledgerText(ingredient.name, nonempty: true, maximum: 512)
            if let names = ingredient.formNames {
                guard names.count <= 16 else { throw LedgerError.invalid("ingredientNames") }
                try MealEligibilityPolicy.validateTerms(names)
            }
            if let original = ingredient.originalWording { try ledgerText(original, maximum: 32768) }
            guard ingredient.checkedWithoutAmount != true || ingredient.quantity == nil else { throw LedgerError.invalid("ingredientReview") }
            try ledgerText(ingredient.notes); try ingredient.quantity?.validate(); try validateExclusions(ingredient.exclusions)
            try permittedProduct(ingredient.name, exclusions: exclusions + ingredient.exclusions)
        }
        for group in servingGroups {
            try ledgerText(group.name, nonempty: true, maximum: 512)
            guard group.servings > .zero else { throw LedgerError.invalid("servingGroup") }
        }
        for step in completedSteps { try ledgerText(step) }
    }
}

public struct MealOccurrence: Codable, Equatable, Sendable, Identifiable {
    public internal(set) var repeatedFrom: RepeatWeek.Source? = nil
    public var carryover: DinnerCarryoverLink? = nil
    public let id: UUID
    public let templateID: UUID?
    public let templateRevision: Int?
    public var title: String
    public var servings: Rational
    public var notes: String
    public var sourceURL: String?
    public var sourceEvidence: RecipeSourceEvidence? = nil
    public var recipeSteps: [RecipeStep]? = nil
    public var exclusions: [String]
    public var servingGroups: [ServingGroup]
    public var leadTimeMinutes: Int?
    public var completedSteps: [String]
    public var ingredientContributionIDs: [UUID]
    public var scheduledDay: MealDay?
    public var isHidden: Bool
    public var removedAt: Date?
}

public enum ContributionSource: Codable, Equatable, Sendable {
    case manual
    case imported(batchID: UUID)
    case meal(occurrenceID: UUID)
    case protectedNeed(purpose: String)

    public var isProtected: Bool { if case .protectedNeed = self { return true }; return false }
    public var isMeal: Bool { if case .meal = self { return true }; return false }
    public var canSupplyExistingQuantity: Bool { !isProtected && !isMeal }
}

/// A shopper-entered number of containers with unknown contents.
public struct GroceryPackageCount: Codable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case carton, bag, bottle, can, box, pack
    }

    public let count: Int64
    public let kind: Kind

    public init(count: Int64, kind: Kind) {
        self.count = count
        self.kind = kind
    }

    /// Active sources must all describe the same reviewed container kind.
    public init?(reviewedSources: [LedgerContribution]) {
        guard let kind = reviewedSources.first?.reviewedPackages?.kind else { return nil }
        var count: Int64 = 0
        for source in reviewedSources {
            guard let packages = source.reviewedPackages, packages.count > 0, packages.kind == kind else { return nil }
            let sum = count.addingReportingOverflow(packages.count)
            guard !sum.overflow else { return nil }
            count = sum.partialValue
        }
        self.init(count: count, kind: kind)
    }

    public func remaining(after pick: GroceryPackagePick?) -> Self? {
        guard count > 0 else { return nil }
        guard let pick else { return self }
        guard pick.packages.kind == kind, pick.packages.count > 0 else { return nil }
        return Self(count: max(0, count - pick.packages.count), kind: kind)
    }
}

public struct LedgerContribution: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var lineID: UUID
    public var source: ContributionSource
    public var productName: String
    public var quantity: Quantity?
    public var originalText: String
    public var notes: String
    public var exclusions: [String]
    public var removedAt: Date?
    public var capture: CaptureImportMetadata? = nil
    public var originalPack: ListQuantityParser.PackLabel? = nil
    public var checkedWithoutAmount: Bool? = nil
    public var reviewedPackages: GroceryPackageCount? = nil
    /// Reserved identifier for a cooking input, with no shopping demand.
    public internal(set) var cookingOnly: Bool? = nil

    public var canEditPackageCount: Bool {
        source.canSupplyExistingQuantity && capture == nil && originalPack == nil
    }

    public var isHandCheckedUnmeasuredIngredient: Bool {
        source.isMeal && checkedWithoutAmount == true && quantity == nil
    }
}

public enum AllocationKind: String, Codable, Sendable { case duplicate, withinExisting }

/// Duplicate edges retain provenance; withinExisting edges reserve a finite part
/// of a manual/import source for a meal or protected need. Neither is a stock lot.
public struct AllocationEdge: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var demandContributionID: UUID
    public var supplyContributionID: UUID
    public var quantity: Quantity
    public var kind: AllocationKind
}

public struct ShoppingLine: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public var notes: String
    public var aisle: String
    public let originalOrder: Int
    public var checkedAt: Date?
    public var handledBy: String?
    public var handledAt: Date?
    public internal(set) var dinnerAtHomeAt: Date? = nil
    public var trashedAt: Date?
    public internal(set) var pickedPrice: PickedLinePrice? = nil
    public internal(set) var flexiblePick: Bool? = nil
    public internal(set) var pinnedCoupon: PinnedShopCoupon? = nil
    public internal(set) var tripPick: PhysicalGroceryPick?
    public internal(set) var packagePick: GroceryPackagePick?
    public internal(set) var stopObservation: ShoppingStopObservation?
    public internal(set) var tripUndo: GroceryTripUndo?
    public internal(set) var preferredStores: [String]?
    public internal(set) var emptyJug: EmptyJugReminder?
    public var stapleApproval: StapleApproval?
    public var isChecked: Bool { checkedAt != nil }
    public var isHandled: Bool { handledAt != nil || dinnerAtHomeAt != nil }
    public var isTrashed: Bool { trashedAt != nil }
}

public enum ImportSource: String, Codable, CaseIterable, Sendable { case typed, paste, selectedText, voice, assistedVoice, photoOCR, csv }
public enum ImportResolution: Codable, Hashable, Sendable {
    case addNew
    case addToLine(UUID)
    case mergeDuplicate(UUID)
    case skip
}

public struct ImportMatchOption: Equatable, Sendable {
    public let lineID: UUID
    public let canMerge: Bool
    public let canAdd: Bool
}

public struct StagedImportLine: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let proposedLineID: UUID
    public let originalText: String
    public var name: String
    public var quantity: Quantity?
    public var unresolvedReason: String?
    public var duplicateLineIDs: [UUID]
    public var exclusions: [String]
    public var capture: CaptureImportMetadata?
    public internal(set) var csvRecord: ShoppingCSVRecord?
    /// Opaque private product reference from an explicitly reviewed pantry suggestion.
    public var pantryProductLink: UUID?
    public let originalPack: ListQuantityParser.PackLabel?
    /// Suggested or edited in private list review. Confirmation saves the count as containers only.
    public var reviewedPackages: GroceryPackageCount?

    public init(id: UUID, proposedLineID: UUID, originalText: String, name: String, quantity: Quantity?,
                unresolvedReason: String?, duplicateLineIDs: [UUID], exclusions: [String] = [],
                capture: CaptureImportMetadata? = nil, originalPack: ListQuantityParser.PackLabel? = nil,
                pantryProductLink: UUID? = nil, reviewedPackages: GroceryPackageCount? = nil) {
        self.reviewedPackages = reviewedPackages
        self.pantryProductLink = pantryProductLink
        self.id = id; self.proposedLineID = proposedLineID; self.originalText = originalText; self.name = name
        self.quantity = quantity; self.unresolvedReason = unresolvedReason; self.duplicateLineIDs = duplicateLineIDs
        self.exclusions = exclusions; self.capture = capture; self.originalPack = originalPack
    }
    private enum CodingKeys: String, CodingKey {
        case id, proposedLineID, originalText, name, quantity, unresolvedReason, duplicateLineIDs, exclusions, capture, originalPack, pantryProductLink, reviewedPackages, csvRecord
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id); proposedLineID = try c.decode(UUID.self, forKey: .proposedLineID)
        originalText = try c.decode(String.self, forKey: .originalText); name = try c.decode(String.self, forKey: .name)
        quantity = try c.decodeIfPresent(Quantity.self, forKey: .quantity)
        unresolvedReason = try c.decodeIfPresent(String.self, forKey: .unresolvedReason)
        duplicateLineIDs = try c.decode([UUID].self, forKey: .duplicateLineIDs)
        exclusions = try c.decodeIfPresent([String].self, forKey: .exclusions) ?? []
        capture = try c.decodeIfPresent(CaptureImportMetadata.self, forKey: .capture)
        csvRecord = try c.decodeIfPresent(ShoppingCSVRecord.self, forKey: .csvRecord)
        pantryProductLink = try c.decodeIfPresent(UUID.self, forKey: .pantryProductLink)
        originalPack = try c.decodeIfPresent(ListQuantityParser.PackLabel.self, forKey: .originalPack)
        reviewedPackages = try c.decodeIfPresent(GroceryPackageCount.self, forKey: .reviewedPackages)
    }
}

private extension StagedImportLine {
    func contribution(lineID: UUID, batchID: UUID) -> LedgerContribution {
        LedgerContribution(id: id, lineID: lineID, source: .imported(batchID: batchID),
            productName: name, quantity: quantity, originalText: originalText,
            notes: [capture?.purpose, capture?.destination, unresolvedReason]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n"),
            exclusions: exclusions, removedAt: nil, capture: capture, originalPack: originalPack, reviewedPackages: reviewedPackages)
    }
}

public enum ImportTextLimit: Error, Equatable, Sendable {
    case totalBytes
    case nonblankLines(maximum: Int)
    case originalLineBytes(item: Int)
}

public struct StagedListImport: Codable, Equatable, Sendable, Identifiable {
    public static let maximumTextBytes = 262_144
    public static let maximumLines = 1_000
    public static let maximumOriginalLineBytes = 8_192

    /// Validate shared text while the sender can still edit it in the share sheet.
    public static func validateSourceText(_ text: String, maximumLines: Int) throws {
        _ = try sourceLines(text, maximum: maximumLines)
    }

    /// Count nonblank ledger rows before assigning identities or expanding duplicate candidates.
    /// The original slices keep whitespace and spelling, including combining marks.
    fileprivate static func sourceLines(_ text: String, maximum: Int) throws -> [Substring] {
        guard maximum > 0, maximum <= maximumLines else { throw LedgerError.invalid("importSize") }
        guard text.utf8.count <= maximumTextBytes else { throw ImportTextLimit.totalBytes }
        var rows: [Substring] = []
        let scalars = text.unicodeScalars
        var start = scalars.startIndex
        func finish(at end: String.Index) throws {
            let slice = scalars[start..<end]
            guard !slice.allSatisfy(CharacterSet.whitespaces.contains) else { return }
            guard rows.count < maximum else { throw ImportTextLimit.nonblankLines(maximum: maximum) }
            let row = Substring(slice)
            guard row.utf8.count <= maximumOriginalLineBytes else {
                throw ImportTextLimit.originalLineBytes(item: rows.count + 1)
            }
            rows.append(row)
        }
        for index in scalars.indices where CharacterSet.newlines.contains(scalars[index]) {
            try finish(at: index)
            start = scalars.index(after: index)
        }
        try finish(at: scalars.endIndex)
        return rows
    }

    public let id: UUID
    public let shopID: UUID
    public let baseRevision: Int
    public let source: ImportSource
    public let originalText: String
    public var lines: [StagedImportLine]
}

public struct LedgerImportBatch: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let preview: StagedListImport
    public let decisions: [UUID: ImportResolution]
    public let contributionIDs: [UUID]
    public let createdAt: Date
    public var undoneAt: Date?
    /// The exact selection before an edit in the share extension, when available.
    public let originalSelection: String?
    public var originalText: String { originalSelection ?? preview.originalText }
    public var source: ImportSource { preview.source }
}

public struct LedgerQuoteReference: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let basisRevision: Int
    public let ledgerRevision: Int
    public let createdAt: Date
    public let source: String
    public init(id: UUID = UUID(), basisRevision: Int, ledgerRevision: Int, createdAt: Date = Date(), source: String = "") {
        self.id = id; self.basisRevision = basisRevision; self.ledgerRevision = ledgerRevision
        self.createdAt = createdAt; self.source = source
    }
}

public struct LedgerRevision: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let parentID: UUID?
    public let number: Int
    public let basisRevision: Int
    public let createdAt: Date
    public let operation: String
    public let previousRetailerBasis: ShopBasis?
    public internal(set) var savedDinnerReceipt: DinnerGroceryReceipt? = nil
}

public struct LedgerWorkspace: Codable, Equatable, Sendable {
    public var shops: [ShoppingLedger]
    public var mealTemplates: [MealTemplate]
    public var selectedShopID: UUID?
    /// Present only in a locally created workspace awaiting its first accepted dinner.
    public var firstDinnerFeedbackOrigin: UUID?
    public var dinnerPlanning: DinnerPlanningState
    public internal(set) var catalogRecipeBookmarks: [CatalogRecipeBookmark] = []
    public internal(set) var cookSoonPins: [CookSoonPin] = []
    internal var packedMeals: [PackedMeal] = []
    public internal(set) var privateMealFeedback: [PrivateMealFeedback] = []
    public var shoppingLists = PrivateShoppingLists()
    public var listLayout = LedgerListLayout()
    public var packSelections: [LedgerPackSelection]
    public init(shops: [ShoppingLedger] = [], mealTemplates: [MealTemplate] = [], selectedShopID: UUID? = nil,
                dinnerPlanning: DinnerPlanningState = DinnerPlanningState(), packSelections: [LedgerPackSelection] = []) {
        self.shops = shops; self.mealTemplates = mealTemplates; self.selectedShopID = selectedShopID
        self.dinnerPlanning = dinnerPlanning
        self.packSelections = packSelections
    }
    private enum CodingKeys: String, CodingKey { case packedMeals, catalogRecipeBookmarks, cookSoonPins, shops, mealTemplates, selectedShopID, dinnerPlanning, packSelections, listLayout, privateMealFeedback, shoppingLists, firstDinnerFeedbackOrigin }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if !catalogRecipeBookmarks.isEmpty { try c.encode(catalogRecipeBookmarks, forKey: .catalogRecipeBookmarks) }
        if !cookSoonPins.isEmpty { try c.encode(cookSoonPins, forKey: .cookSoonPins) }
        try c.encodeIfPresent(firstDinnerFeedbackOrigin, forKey: .firstDinnerFeedbackOrigin)
        if shoppingLists != PrivateShoppingLists() { try c.encode(shoppingLists, forKey: .shoppingLists) }
        if !packedMeals.isEmpty { try c.encode(packedMeals, forKey: .packedMeals) }
        if !privateMealFeedback.isEmpty { try c.encode(privateMealFeedback, forKey: .privateMealFeedback) }
        try c.encode(shops, forKey: .shops)
        try c.encode(mealTemplates, forKey: .mealTemplates)
        try c.encodeIfPresent(selectedShopID, forKey: .selectedShopID)
        try c.encode(dinnerPlanning, forKey: .dinnerPlanning)
        try c.encode(packSelections, forKey: .packSelections)
        // A previously exported workspace keeps its canonical digest until its contents change.
        if listLayout != LedgerListLayout() { try c.encode(listLayout, forKey: .listLayout) }
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        catalogRecipeBookmarks = try c.decodeIfPresent([CatalogRecipeBookmark].self, forKey: .catalogRecipeBookmarks) ?? []
        cookSoonPins = try c.decodeIfPresent([CookSoonPin].self, forKey: .cookSoonPins) ?? []
        firstDinnerFeedbackOrigin = try c.decodeIfPresent(UUID.self, forKey: .firstDinnerFeedbackOrigin)
        shoppingLists = try c.decodeIfPresent(PrivateShoppingLists.self, forKey: .shoppingLists) ?? PrivateShoppingLists()
        packedMeals = try c.decodeIfPresent([PackedMeal].self, forKey: .packedMeals) ?? []
        privateMealFeedback = try c.decodeIfPresent([PrivateMealFeedback].self, forKey: .privateMealFeedback) ?? []
        listLayout = try c.decodeIfPresent(LedgerListLayout.self, forKey: .listLayout) ?? LedgerListLayout()
        shops = try c.decode([ShoppingLedger].self, forKey: .shops)
        mealTemplates = try c.decode([MealTemplate].self, forKey: .mealTemplates)
        selectedShopID = try c.decodeIfPresent(UUID.self, forKey: .selectedShopID)
        dinnerPlanning = try c.decodeIfPresent(DinnerPlanningState.self, forKey: .dinnerPlanning) ?? DinnerPlanningState()
        packSelections = try c.decodeIfPresent([LedgerPackSelection].self, forKey: .packSelections) ?? []
        try validate()
    }
    /// Build 8 accepts only v1 and can silently discard additive fields on its next write.
    /// Choose the format after scoping an export so plain, older-compatible copies stay v1.
    public var ledgerDocumentVersion: Int {
        if shoppingLists.hasRecurringPreferences { return 2 }
        if shops.contains(where: { $0.contributions.contains(where: { $0.cookingOnly == true }) }) { return 2 }
        if shops.contains(where: { $0.revisions.contains(where: { $0.savedDinnerReceipt?.plannedStock != nil }) }) { return 2 }
        if !packedMeals.isEmpty { return 2 }
        if dinnerPlanning.additionalFreeReusableDinnerIDs != nil { return 2 }
        if !dinnerPlanning.serveSchedules.isEmpty || dinnerPlanning.proposals.contains(where: { $0.batchWeek != nil || $0.weekReview != nil }) ||
            dinnerPlanning.applyReceipts.contains(where: { $0.costBaseline != nil || $0.proposal.batchWeek != nil || $0.proposal.weekReview != nil }) ||
            listLayout.departmentDirectory?.stores.values.contains(where: { $0.learnsAisles != nil }) == true {
            return 2
        }
        if shops.contains(where: { $0.mainTripReasonID != nil || $0.lines.contains(where: { $0.emptyJug != nil }) }) { return 2 }
        if shops.contains(where: { $0.importBatches.contains(where: { $0.source == .csv }) }) { return 2 }
        if listLayout.shopLayouts.values.contains(where: { $0.priceEstimates != nil }) { return 2 }
        let discounted = shops.contains { shop in
            shop.lines.contains {
                $0.pickedPrice?.discount != nil || $0.tripUndo?.price?.discount != nil || $0.pinnedCoupon?.recovery != nil
            }
        }
        return discounted ? 2 : 1
    }

    public func validate() throws {
        guard shops.count <= 100, mealTemplates.count <= 500 else { throw LedgerError.invalid("workspaceSize") }
        try uniqueIDs(shops.map(\.id)); try uniqueIDs(mealTemplates.map(\.id))
        if let selectedShopID, !shops.contains(where: { $0.id == selectedShopID }) { throw LedgerError.notFound(selectedShopID) }
        for shop in shops { try shop.validate() }
        try validateCouponDiscounts()
        for meal in mealTemplates { try meal.validate() }
        try validateCatalogRecipeBookmarks()
        try validatePackedMeals()
        guard cookSoonPins.count <= 2000, Set(cookSoonPins).count == cookSoonPins.count else { throw LedgerError.invalid("cookSoonPins") }
        for pin in cookSoonPins { try validateRecipePin(pin) }
        guard privateMealFeedback.count <= 10_000 else { throw LedgerError.invalid("mealFeedback") }
        var feedbackSources: [String: Set<MealFeedbackSource>] = [:]
        for entry in privateMealFeedback {
            guard !entry.owner.isEmpty, entry.owner.utf8.count <= 128, !entry.reactions.isEmpty,
                  entry.reactions == MealReaction.allCases.filter(Set(entry.reactions).contains),
                  feedbackSources[entry.owner, default: []].insert(entry.source).inserted,
                  feedbackSourceExists(entry.source) else { throw LedgerError.invalid("mealFeedback") }
        }
        try dinnerPlanning.validate(shops: shops)
        try listLayout.validate(shops: shops)
        try shoppingLists.validate(shops: shops)
        guard packSelections.count <= 10_000 else { throw LedgerError.invalid("packSelections") }
        try uniqueIDs(packSelections.map(\.id))
        for selection in packSelections {
            guard let shop = shops.first(where: { $0.id == selection.shopID }) else { throw LedgerPackError.invalidEvidence }
            try selection.validateReference(in: shop)
        }
    }
}

public struct ShoppingLedger: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var title: String
    public let initialCheckoutChange: LedgerCheckoutChange?
    public private(set) var basis: ShopBasis
    public private(set) var basisRevision: Int
    public private(set) var stapleReviews: [StapleRecallReceipt]?
    public private(set) var revision: Int
    public private(set) var revisionID: UUID
    public private(set) var revisions: [LedgerRevision]
    public private(set) var quoteReference: LedgerQuoteReference?
    public private(set) var lines: [ShoppingLine]
    public private(set) var contributions: [LedgerContribution]
    public private(set) var allocations: [AllocationEdge]
    public private(set) var mealOccurrences: [MealOccurrence]
    public private(set) var shoppingStop: ShoppingStop?
    public private(set) var mainTripReasonID: UUID?
    public private(set) var importBatches: [LedgerImportBatch]

    public init(id: UUID = UUID(), title: String = "Pickup", basis: ShopBasis = ShopBasis(currency: .groceryDefault()), initialCheckoutChange: LedgerCheckoutChange? = nil) {
        self.initialCheckoutChange = initialCheckoutChange
        self.id = id; self.title = title; self.basis = basis; basisRevision = 0; revision = 0
        revisionID = UUID(); revisions = []; quoteReference = nil
        lines = []; contributions = []; allocations = []; mealOccurrences = []; importBatches = []
    }

    /// Recognizes one direct child revision whose only material change is this meal's yield.
    public func changesOnlyServings(of mealID: UUID, from previous: Self) -> Bool {
        guard let head = revisions.last, head.parentID == previous.revisionID,
              let index = previous.mealOccurrences.firstIndex(where: { $0.id == mealID }),
              let meal = mealOccurrences.first(where: { $0.id == mealID }),
              meal.servings != previous.mealOccurrences[index].servings else { return false }
        var expected = previous
        expected.mealOccurrences[index].servings = meal.servings
        expected.revision = revision
        expected.revisionID = head.id
        expected.revisions.append(head)
        return self == expected
    }

    /// Shopping restrictions stay in source order and keep the shopper's wording.
    public var itemExclusions: [UUID: [String]] {
        var seen: [UUID: Set<String>] = [:]
        var values: [UUID: [String]] = [:]
        for source in contributions where source.removedAt == nil && source.cookingOnly != true {
            for exclusion in source.exclusions where seen[source.lineID, default: []].insert(exclusion).inserted {
                values[source.lineID, default: []].append(exclusion)
            }
        }
        return values
    }

    /// A duplicate import describes the same purchase. Separate additive sources each describe their own packs.
    public var itemPackages: [UUID: [BasketPackage]] {
        itemPackages(from: contributions)
    }

    private func itemPackages(from sources: [LedgerContribution]) -> [UUID: [BasketPackage]] {
        let supplies = sources.filter { $0.removedAt == nil && $0.source.canSupplyExistingQuantity }
        let roots = duplicateRoots(for: supplies)
        var byRoot: [UUID: BasketPackage] = [:]
        var conflicts = Set<UUID>()
        for source in supplies {
            let count = source.originalPack?.count ?? source.capture?.packCount
            let size = source.originalPack?.amountPerPack ?? source.capture?.amountPerPack
            guard let count, let size else { continue }
            let root = roots[source.id] ?? source.id
            guard count > 0, size.amount > .zero, let quantity = source.quantity,
                  let converted = try? size.converted(to: quantity.unit),
                  let total = try? converted.multiplied(by: Rational(Int64(count))), total == quantity.amount else {
                conflicts.insert(root)
                continue
            }
            let pack = BasketPackage(count: Int64(count), amountPerPack: size.amount, unit: size.unit)
            if let previous = byRoot[root], previous != pack { conflicts.insert(root) }
            byRoot[root] = pack
        }
        var result: [UUID: [BasketPackage]] = [:]
        for source in supplies {
            let root = roots[source.id] ?? source.id
            if let pack = byRoot.removeValue(forKey: root), !conflicts.contains(root) {
                result[source.lineID, default: []].append(pack)
            }
        }
        return result
    }

    public func contributions(forLineID lineID: UUID) -> [LedgerContribution] {
        contributions.filter { $0.lineID == lineID && $0.removedAt == nil && $0.cookingOnly != true }
    }

    public func search(_ query: String, department: ((ShoppingLine) -> String)? = nil) -> [ShoppingLine] {
        let term = normalizedProduct(query)
        // A phrase can span fields. Use the evidence matcher for that case.
        // For a single word the list only needs membership, so a hit can
        // stop at the first matching source without building attributed rows.
        if term.contains(" ") { return searchResults(query, department: department).map(\.line) }
        func matches(_ value: String) -> Bool {
            !value.isEmpty && normalizedProduct(value).contains(term)
        }
        var sourceHits = Set<UUID>()
        if !term.isEmpty {
            for item in contributions where item.removedAt == nil && !sourceHits.contains(item.lineID) {
                if matches(item.originalText) || matches(item.notes) { sourceHits.insert(item.lineID) }
            }
        }
        return lines.compactMap { source -> ShoppingLine? in
            guard !source.isTrashed else { return nil }
            var line = source
            if let department { line.aisle = department(source) }
            guard term.isEmpty || sourceHits.contains(line.id) || matches(line.name)
                || matches(line.notes) || matches(line.aisle) else { return nil }
            return line
        }.sorted { $0.originalOrder < $1.originalOrder }
    }

    public var recentlyChecked: [ShoppingLine] {
        lines.filter { $0.isChecked && !$0.isTrashed }.sorted { $0.checkedAt! > $1.checkedAt! }
    }
    public var handled: [ShoppingLine] { lines.filter { $0.isHandled && !$0.isTrashed }.sorted { $0.originalOrder < $1.originalOrder } }
    public var trash: [ShoppingLine] { lines.filter(\.isTrashed).sorted { $0.originalOrder < $1.originalOrder } }

    public func trashImpact(lineID: UUID) throws -> [LedgerContribution] {
        _ = try lineIndex(lineID)
        return contributions(forLineID: lineID).filter { $0.source.isMeal || $0.source.isProtected }
    }

    public var handCheckedOnlyLineIDs: Set<UUID> {
        var handChecked = Set<UUID>()
        var required = Set<UUID>()
        for member in contributions where member.removedAt == nil {
            if member.isHandCheckedUnmeasuredIngredient { handChecked.insert(member.lineID) }
            else { required.insert(member.lineID) }
        }
        return handChecked.subtracting(required)
    }

    /// Unmeasured meal seasonings enter the purchase review only when the shopper recorded a physical pick.
    public var purchaseReviewLines: [ShoppingLine] {
        let handChecked = handCheckedOnlyLineIDs
        return lines.filter { !$0.isTrashed && !$0.isHandled && (!handChecked.contains($0.id) || $0.tripPick != nil) }
    }

    /// A hand-checked unmeasured ingredient has no numeric demand. All other
    /// active contributions must have compatible quantities for a known total.
    /// A trashed line retains its need for inspection and restoration.
    public func quantity(forLineID lineID: UUID) throws -> Quantity? {
        let line = lines[try lineIndex(lineID)]
        return try quantity(for: line, members: contributions(forLineID: lineID), edges: allocations)
    }

    private func quantity(for line: ShoppingLine, members: [LedgerContribution], edges: [AllocationEdge],
                          validatingStoredPick: Bool = false) throws -> Quantity? {
        let required = members.filter { !$0.isHandCheckedUnmeasuredIngredient }
        guard let unit = required.first?.quantity?.unit else { return nil }
        let activeIDs = Set(required.map(\.id))
        let roots = duplicateRoots(for: required, edges: edges)
        var totals: [UUID: Rational] = [:]
        for member in required {
            guard let quantity = member.quantity, let amount = try quantity.converted(to: unit) else { return nil }
            let root = roots[member.id] ?? member.id
            totals[root] = max(totals[root] ?? .zero, amount)
        }
        var total = Rational.zero
        for amount in totals.values { total = try total.adding(amount) }
        for edge in edges where edge.kind == .withinExisting
            && activeIDs.contains(edge.demandContributionID) && activeIDs.contains(edge.supplyContributionID) {
            guard let amount = try edge.quantity.converted(to: unit) else { return nil }
            total = try total.subtracting(amount)
        }
        let aggregate = Quantity(amount: total, unit: unit, originalLiteral: "\(total) \(line.name)")
        // Existing trip picks already recorded their numeric balance. A new list
        // quantity or purchase review must also establish a common count measure.
        guard unit == .count, !validatingStoredPick else { return aggregate }
        let measures = required.filter { ($0.quantity?.amount ?? .zero) > .zero }.map(\.checkoutCountMeasure)
        guard let first = measures.first else { return aggregate }
        if measures.count == 1 && first == .unresolved {
            return Quantity(amount: total, unit: .count, originalLiteral: "")
        }
        guard measures.allSatisfy(first.agrees(with:)) else { return nil }
        if let wording = first.label(for: total) {
            return Quantity(amount: total, unit: .count, originalLiteral: wording)
        }
        // The ordinary historical form is "12 Wraps". Never introduce a package
        // measure solely by appending a display name such as "Bunches of cilantro".
        return GroceryCountMeasure(quantity: aggregate, literal: aggregate.originalLiteral, name: line.name) == .plain
            ? aggregate : Quantity(amount: total, unit: .count, originalLiteral: total.description)
    }

    /// A read-only snapshot for list views. Calculate amounts only for rows the view actually requests.
    public struct QuantityInputs: Sendable {
        fileprivate let shop: ShoppingLedger
        public let members: [UUID: [LedgerContribution]]
        fileprivate let edges: [UUID?: [AllocationEdge]]

        public func quantity(for line: ShoppingLine) throws -> Quantity? {
            try shop.quantity(for: line, members: members[line.id] ?? [], edges: edges[line.id] ?? [])
        }
    }

    public func quantityInputsByLine() -> QuantityInputs {
        let sources = contributions.filter { $0.removedAt == nil && $0.cookingOnly != true }
        let members = Dictionary(grouping: sources, by: \.lineID)
        guard !allocations.isEmpty else { return QuantityInputs(shop: self, members: members, edges: [:]) }
        let byID = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.lineID) })
        let edges = Dictionary(grouping: allocations) { byID[$0.demandContributionID] }
        return QuantityInputs(shop: self, members: members, edges: edges)
    }

    /// Resolve the requested amounts once for this review. Keep sources in their original
    /// order, including needs for a later stop, even if the current basket omits them.
    public func checkoutSources() throws -> [UUID: (quantity: Quantity?, contributions: [LedgerContribution])] {
        let inputs = quantityInputsByLine()
        var result: [UUID: (quantity: Quantity?, contributions: [LedgerContribution])] = [:]
        for line in lines where !line.isTrashed && !line.isHandled {
            result[line.id] = (try inputs.quantity(for: line), inputs.members[line.id] ?? [])
        }
        return result
    }

    /// Construct one review of the list, including source notes and effective quantities.
    public func shoppingKitRows() throws -> [ShoppingKitRow] {
        let inputs = quantityInputsByLine()
        let exclusions = itemExclusions
        return try lines.filter { !$0.isTrashed }.map { line in
            let items = inputs.members[line.id] ?? []
            var seen = Set<String>()
            let notes = ([line.notes] + items.map(\.notes)).filter { !$0.isEmpty && seen.insert($0).inserted }
            return ShoppingKitRow(id: line.id, name: line.name,
                quantity: try inputs.quantity(for: line),
                notes: notes.joined(separator: "\n"), exclusions: exclusions[line.id] ?? [])
        }
    }

    @discardableResult
    public mutating func addManualLine(name: String, quantity: Quantity?, notes: String = "",
                                       exclusions: [String] = [], at: Date = Date()) throws -> UUID {
        try mutate("addManualLine", at: at) { next in
            next.appendManualFields(id: UUID(), contributionID: UUID(), name: name, quantity: quantity, notes: notes, exclusions: exclusions)
        }
    }
    mutating func attachDinnerReceipt(_ receipt: DinnerGroceryReceipt) {
        // Called in the same workspace transaction as the confirmed operation.
        revisions[revisions.count - 1].savedDinnerReceipt = receipt
    }

    /// Selected groceries are additive manual demand, independent of any occurrence or pantry allocation.
    mutating func addSavedDinnerGroceries(_ ingredients: [MealIngredient], exclusions: [String], receipt: DinnerGroceryReceipt, at date: Date) throws {
        try mutate("savedDinnerGroceries", at: date, revisionID: receipt.id) { next in
            guard ingredients.map(\.id) == receipt.changes.map(\.id) else { throw LedgerError.stalePreview }
            for (ingredient, change) in zip(ingredients, receipt.changes) {
                guard let lineID = change.lineID, let contributionID = change.contributionID else { throw LedgerError.stalePreview }
                if !next.lines.contains(where: { $0.id == lineID }) {
                    _ = next.appendLine(id: lineID, name: ingredient.name, notes: ingredient.notes)
                }
                next.contributions.append(LedgerContribution(id: contributionID, lineID: lineID, source: .manual,
                    productName: ingredient.name, quantity: ingredient.quantity, originalText: ingredient.contributionWording,
                    notes: ingredient.notes, exclusions: exclusions + ingredient.exclusions, removedAt: nil,
                    checkedWithoutAmount: ingredient.checkedWithoutAmount))
            }
        }
    }

    /// Applying a reviewed kit is one edit, including when it contains dozens of rows.
    mutating func appendKitRows(_ rows: [ShoppingKitRow], operation: String = "applyShoppingKit") throws {
        try mutate(operation, at: Date()) { next in
            for row in rows {
                _ = next.appendManualFields(id: UUID(), contributionID: UUID(), name: row.name,
                    quantity: row.quantity, notes: row.notes, exclusions: row.exclusions)
            }
        }
    }

    private mutating func appendManualFields(id: UUID, contributionID: UUID, name: String, quantity: Quantity?, notes: String, exclusions: [String]) -> UUID {
        let lineID = appendLine(id: id, name: name, notes: notes)
        contributions.append(.init(id: contributionID, lineID: lineID, source: .manual, productName: name, quantity: quantity,
                                   originalText: quantity?.originalLiteral ?? name, notes: notes, exclusions: exclusions, removedAt: nil))
        return lineID
    }

    public mutating func approveStaple(lineID: UUID, purpose: String?, at date: Date = Date()) throws {
        try mutate("reviewStaple", at: date) { next in
            let index = try next.lineIndex(lineID)
            if let purpose {
                let branch = next.basis.branch.trimmingCharacters(in: .whitespacesAndNewlines)
                let label = purpose.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !branch.isEmpty, !next.lines[index].isTrashed else { throw LedgerError.invalid("stapleStore") }
                try ledgerText(label, nonempty: true, maximum: 512)
                next.lines[index].stapleApproval = StapleApproval(purpose: label, branch: branch, approvedAt: date)
            } else { next.lines[index].stapleApproval = nil }
        }
    }

    public func matchingStapleLine(named name: String) -> ShoppingLine? {
        lines.first { normalizedProduct($0.name) == normalizedProduct(name) }
    }

    public func openStapleMatches(named name: String) -> [ShoppingLine] {
        let key = normalizedProduct(name)
        return lines.filter { !$0.isTrashed && !$0.isHandled && normalizedProduct($0.name) == key }
    }

    mutating func recordStaple(_ review: ReviewedStaple, choice: StapleChoice, quantity: Quantity?, exclusions: [String],
                               handledLine: HandledStapleLine?, at date: Date) throws {
        let operation = choice == .needed ? "addManualLine" : (handledLine == nil ? "reviewPriorStaple" : "handle")
        try mutate(operation, at: date) { next in
            try next.applyStapleFields(review, choice: choice, quantity: quantity, exclusions: exclusions, handledLine: handledLine,
                                       lineID: UUID(), contributionID: UUID(), at: date)
        }
    }

    private mutating func applyStapleFields(_ review: ReviewedStaple, choice: StapleChoice, quantity: Quantity?, exclusions: [String],
                                            handledLine: HandledStapleLine?, lineID: UUID, contributionID: UUID, at date: Date) throws {
        var newID: UUID?
        if choice == .needed {
            guard matchingStapleLine(named: review.line.name) == nil else { throw LedgerError.invalid("stapleAlreadyListed") }
            newID = appendManualFields(id: lineID, contributionID: contributionID, name: review.line.name, quantity: quantity,
                                       notes: review.approval.purpose, exclusions: exclusions)
        } else if let handledLine {
            guard choice == .alreadyHandled, openStapleMatches(named: review.line.name).contains(where: { $0.id == handledLine.lineID })
            else { throw LedgerError.stalePreview }
            try markHandled(handledLine.lineID, by: handledLine.boughtBy, at: date)
        }
        var receipts = stapleReviews ?? []
        receipts.append(.init(source: review.source, choice: choice, handledLine: handledLine, newLineID: newID, quantity: quantity))
        stapleReviews = receipts
    }
    /// External capture/inbox callers persist the returned preview before Apply.
    /// Reuse its full bytes for retries; re-staging a new preview with this ID is
    /// deliberately not equivalent to replaying an already committed preview.
    public func stageImport(text: String, source: ImportSource = .typed, importID: UUID = UUID(),
                            maximumLines: Int = StagedListImport.maximumLines, reviewPackageCounts: Bool = false) throws -> StagedListImport {
        let originals = try StagedListImport.sourceLines(text, maximum: maximumLines)
        var staged: [StagedImportLine] = []
        var candidatesByName = importCandidatesByName()
        let reviewContainers = reviewPackageCounts && (source == .typed || source == .paste)
        for slice in originals {
            let original = String(slice)
            let request = reviewContainers ? QuickGrocery.packageRequest(original) : nil
            let parsed = request.map { (name: $0.name, quantity: nil, reason: nil, pack: nil) } ?? Self.parseLine(original)
            let name = normalizedProduct(parsed.name), proposedLineID = UUID()
            staged.append(StagedImportLine(id: UUID(), proposedLineID: proposedLineID, originalText: original,
                name: parsed.name, quantity: parsed.quantity, unresolvedReason: parsed.reason,
                duplicateLineIDs: candidatesByName[name] ?? [], originalPack: parsed.pack, reviewedPackages: request?.packages))
            candidatesByName[name, default: []].append(proposedLineID)
        }
        return StagedListImport(id: importID, shopID: id, baseRevision: revision, source: source, originalText: text, lines: staged)
    }

    /// Preserve previously edited rows, including an incomplete field that the shopper is still correcting.
    public func appendingImport(_ addition: StagedListImport, to prior: StagedListImport) throws -> StagedListImport {
        guard prior.shopID == id, addition.shopID == id, prior.baseRevision == revision, addition.baseRevision == revision
        else { throw LedgerError.stalePreview }
        let text = [prior.originalText, addition.originalText].filter { !$0.isEmpty }.joined(separator: "\n")
        try StagedListImport.validateSourceText(text, maximumLines: StagedListImport.maximumLines)
        guard prior.lines.count + addition.lines.count <= StagedListImport.maximumLines else {
            throw ImportTextLimit.nonblankLines(maximum: StagedListImport.maximumLines)
        }
        var candidates = importCandidatesByName()
        for row in prior.lines { candidates[normalizedProduct(row.name), default: []].append(row.proposedLineID) }
        var appended = addition.lines
        for index in appended.indices {
            let name = normalizedProduct(appended[index].name)
            appended[index].duplicateLineIDs = candidates[name] ?? []
            candidates[name, default: []].append(appended[index].proposedLineID)
        }
        return StagedListImport(id: prior.id, shopID: id, baseRevision: revision, source: prior.source, originalText: text,
                                lines: prior.lines + appended)
    }

    /// Re-evaluate a saved review against the current list while keeping the shopper's edited rows and their identities.
    public func refreshSavedImport(_ preview: StagedListImport) throws -> StagedListImport {
        let current = StagedListImport(id: preview.id, shopID: preview.shopID, baseRevision: revision,
            source: preview.source, originalText: preview.originalText, lines: preview.lines)
        return try refreshImportMatches(current)
    }

    /// Refresh suggestions after editing a staged product name without changing
    /// the staged identities, original evidence, or the reviewed shop revision.
    public func refreshImportMatches(_ preview: StagedListImport) throws -> StagedListImport {
        guard preview.shopID == id, preview.baseRevision == revision else { throw LedgerError.stalePreview }
        try validatePreview(preview)
        var refreshed = preview
        var candidatesByName = importCandidatesByName()
        for index in refreshed.lines.indices {
            let name = normalizedProduct(refreshed.lines[index].name)
            refreshed.lines[index].duplicateLineIDs = candidatesByName[name] ?? []
            candidatesByName[name, default: []].append(refreshed.lines[index].proposedLineID)
        }
        return refreshed
    }

    private func importCandidatesByName() -> [String: [UUID]] {
        var candidates: [String: [UUID]] = [:]
        for line in lines where !line.isTrashed { candidates[normalizedProduct(line.name), default: []].append(line.id) }
        return candidates
    }

    /// Project choices in import order so a later row can use only supplies the
    /// shopper actually kept. Names in the preview remain hints; commit rechecks the ledger.
    public func importMatchOptions(for preview: StagedListImport, decisions: [UUID: ImportResolution])
        -> [UUID: [ImportMatchOption]] {
        guard preview.shopID == id, preview.baseRevision == revision else { return [:] }
        var candidateIDs = Set<UUID>()
        for entry in preview.lines { candidateIDs.formUnion(entry.duplicateLineIDs) }
        guard !candidateIDs.isEmpty else { return [:] }

        struct Target {
            let name: String
            let acceptsAdditional: Bool
            var sources: [LedgerContribution] = []
        }
        var targets: [UUID: Target] = [:]
        for line in lines where candidateIDs.contains(line.id) && !line.isTrashed {
            targets[line.id] = Target(name: line.name, acceptsAdditional: !line.isChecked && !line.isHandled)
        }
        for source in contributions where source.removedAt == nil {
            targets[source.lineID]?.sources.append(source)
        }

        var result: [UUID: [ImportMatchOption]] = [:]
        for entry in preview.lines {
            let options = entry.duplicateLineIDs.compactMap { id -> ImportMatchOption? in
                guard let target = targets[id] else { return nil }
                let compatible = (try? Self.requireMatch(name: entry.name, quantity: entry.quantity,
                    exclusions: entry.exclusions, targetName: target.name, sources: target.sources)) != nil
                let merge = compatible && (try? Self.duplicateSupply(for: entry, in: target.sources)) != nil
                return ImportMatchOption(lineID: id, canMerge: merge, canAdd: compatible && target.acceptsAdditional)
            }
            if !options.isEmpty { result[entry.id] = options }
            if let capture = entry.capture, !capture.blockingFields.isEmpty { continue }
            let lineID: UUID
            switch decisions[entry.id] ?? (entry.duplicateLineIDs.isEmpty ? .addNew : .skip) {
            case .addNew:
                guard candidateIDs.contains(entry.proposedLineID) else { continue }
                lineID = entry.proposedLineID
                targets[lineID] = Target(name: entry.name, acceptsAdditional: true)
            case let .addToLine(id):
                guard options.contains(where: { $0.lineID == id && $0.canAdd }) else { continue }
                lineID = id
            case let .mergeDuplicate(id):
                guard options.contains(where: { $0.lineID == id && $0.canMerge }) else { continue }
                lineID = id
            case .skip: continue
            }
            targets[lineID]?.sources.append(entry.contribution(lineID: lineID, batchID: preview.id))
        }
        return result
    }

    @discardableResult
    public mutating func commitImport(_ preview: StagedListImport, decisions: [UUID: ImportResolution] = [:],
                                       originalSelection: String? = nil, at: Date = Date()) throws -> UUID {
        if let receipt = importBatches.first(where: { $0.id == preview.id }) {
            guard receipt.preview == preview, receipt.decisions == decisions, receipt.originalSelection == originalSelection else { throw LedgerError.invalid("importReplay") }
            guard receipt.undoneAt == nil else { throw LedgerError.alreadyUndone }
            return receipt.id
        }
        guard preview.shopID == id, preview.baseRevision == revision else { throw LedgerError.stalePreview }
        try validatePreview(preview)
        guard Set(decisions.keys).isSubset(of: Set(preview.lines.map(\.id))) else { throw LedgerError.invalid("importDecision") }
        if preview.source == .csv {
            let records = Set(preview.lines.compactMap(\.csvRecord))
            guard records.count == preview.lines.count, !records.isEmpty, records.isDisjoint(with: importedCSVRecords),
                  preview.lines.allSatisfy({ decisions[$0.id] == .addNew }) else { throw LedgerError.invalid("csvReplay") }
        }
        return try mutate("commitImport", at: at) { next in
            var contributionIDs: [UUID] = []
            var existingNames = Set(next.lines.lazy.filter { !$0.isTrashed }.map { normalizedProduct($0.name) })
            for entry in preview.lines {
                let name = normalizedProduct(entry.name)
                if existingNames.contains(name) && decisions[entry.id] == nil { throw LedgerError.duplicateDecisionRequired(entry.id) }
                let resolution = decisions[entry.id] ?? .addNew
                if case .skip = resolution { continue }
                if let capture = entry.capture, !capture.blockingFields.isEmpty {
                    throw CaptureImportError.reviewRequired(capture.blockingFields)
                }
                let lineID: UUID
                var duplicateSupply: LedgerContribution?
                switch resolution {
                case .addNew:
                    lineID = next.appendLine(id: entry.proposedLineID, name: entry.name, notes: entry.csvRecord?.note ?? "")
                    if let record = entry.csvRecord { next.lines[next.lines.count - 1].aisle = record.category }
                    existingNames.insert(name)
                case let .addToLine(target):
                    let line = next.lines[try next.lineIndex(target)]
                    guard !line.isChecked, !line.isHandled else { throw LedgerError.incompatibleMatch }
                    try next.requireMatch(name: entry.name, quantity: entry.quantity, exclusions: entry.exclusions, lineID: target)
                    lineID = target
                case let .mergeDuplicate(target):
                    try next.requireMatch(name: entry.name, quantity: entry.quantity, exclusions: entry.exclusions, lineID: target)
                    duplicateSupply = try Self.duplicateSupply(for: entry, in: next.contributions(forLineID: target))
                    lineID = target
                case .skip: continue
                }
                next.contributions.append(entry.contribution(lineID: lineID, batchID: preview.id))
                if let supply = duplicateSupply, let quantity = entry.quantity {
                    next.allocations.append(AllocationEdge(id: UUID(), demandContributionID: entry.id,
                        supplyContributionID: supply.id, quantity: quantity, kind: .duplicate))
                }
                contributionIDs.append(entry.id)
            }
            next.importBatches.append(LedgerImportBatch(id: preview.id, preview: preview, decisions: decisions,
                contributionIDs: contributionIDs, createdAt: at, undoneAt: nil, originalSelection: originalSelection))
            return preview.id
        }
    }

    /// Imported contributions still present, including entries outside the current search.
    public func remainingEntries(in batch: LedgerImportBatch) -> Set<UUID> {
        guard batch.undoneAt == nil else { return [] }
        let ids = Set(batch.contributionIDs)
        return Set(contributions.lazy.filter { $0.removedAt == nil && ids.contains($0.id) }.map(\.id))
    }

    public mutating func undoImport(batchID: UUID, at: Date = Date()) throws {
        guard let index = importBatches.firstIndex(where: { $0.id == batchID }) else { throw LedgerError.notFound(batchID) }
        let removed = remainingEntries(in: importBatches[index])
        guard !removed.isEmpty else { return }
        try mutate("undoImport", at: at) { next in
            try next.removeSources(removed, at: at)
            next.importBatches[index].undoneAt = at
        }
    }

    public mutating func updateLine(lineID: UUID, name: String, notes: String, aisle: String, at: Date = Date()) throws {
        try mutate("updateLine", at: at) { next in
            let index = try next.lineIndex(lineID)
            let sources = next.contributions(forLineID: lineID)
            for source in sources { try permittedProduct(name, exclusions: source.exclusions) }
            let renamed = Set(sources.filter { $0.source.isMeal && $0.productName != name }.map(\.id))
            if !renamed.isEmpty {
                for position in next.mealOccurrences.indices {
                    let occurrence = next.mealOccurrences[position]
                    guard var steps = occurrence.recipeSteps else { continue }
                    let affected = Set(occurrence.ingredientContributionIDs.indices.filter {
                        renamed.contains(occurrence.ingredientContributionIDs[$0])
                    })
                    guard !affected.isEmpty else { continue }
                    for index in steps.indices { steps[index].ingredientIndices.removeAll(where: affected.contains) }
                    next.mealOccurrences[position].recipeSteps = steps
                }
            }
            next.lines[index].name = name; next.lines[index].notes = notes; next.lines[index].aisle = aisle
            for index in next.contributions.indices where next.contributions[index].lineID == lineID && next.contributions[index].removedAt == nil {
                next.contributions[index].productName = name
            }
            // Keep original source wording independently of the edited product name.
        }
    }

    public mutating func updateContribution(contributionID: UUID, quantity: Quantity?, notes: String, at: Date = Date()) throws {
        let source = contributions[try contributionIndex(contributionID)]
        try updateContribution(contributionID: contributionID, quantity: quantity, notes: notes,
                               reviewedPackages: quantity == nil ? source.reviewedPackages : nil, at: at)
    }

    public mutating func updateContribution(contributionID: UUID, quantity: Quantity?, notes: String,
                                            reviewedPackages: GroceryPackageCount?, at: Date = Date()) throws {
        try mutate("updateContribution", at: at) { next in
            let index = try next.contributionIndex(contributionID)
            guard next.contributions[index].removedAt == nil else { throw LedgerError.invalid("removedContribution") }
            next.contributions[index].quantity = quantity
            next.contributions[index].notes = notes
            next.contributions[index].reviewedPackages = reviewedPackages
        }
    }

    public mutating func removeContribution(contributionID: UUID, at: Date = Date()) throws {
        let index = try contributionIndex(contributionID)
        guard contributions[index].removedAt == nil else { return }
        try mutate("removeContribution", at: at) { next in
            try next.removeSources([contributionID], at: at)
        }
    }

    mutating func removeDinnerAddition(_ source: UUID, receiptID: UUID, at date: Date) throws {
        try mutate("withdrawDinnerAddition:" + receiptID.uuidString, at: date) { next in
            try next.removeSources([source], at: date)
        }
    }

    public mutating func unlinkContribution(contributionID: UUID, at: Date = Date()) throws {
        _ = try contributionIndex(contributionID)
        try mutate("unlinkContribution", at: at) { next in
            next.allocations.removeAll { $0.kind == .withinExisting && $0.demandContributionID == contributionID }
        }
    }

    /// Reminder edits use the saved trip revision and the exact reviewed value.
    /// They do not change priced ingredients or invalidate a current checkout quote.
    public mutating func setMainTripReason(_ lineID: UUID?, replacing reviewed: UUID?, expectedRevision: UUID) throws {
        guard revisionID == expectedRevision, reviewed == mainTripReasonID else { throw LedgerError.stalePreview }
        if let lineID {
            let line = lines[try lineIndex(lineID)]
            guard !line.isTrashed, !line.isChecked, !line.isHandled else { throw LedgerError.stalePreview }
        }
        mainTripReasonID = lineID
    }

    public mutating func setEmptyJug(_ status: EmptyJugReminder?, replacing reviewed: EmptyJugReminder?,
                                     for lineID: UUID, expectedRevision: UUID) throws {
        guard expectedRevision == revisionID else { throw LedgerError.stalePreview }
        let index = try lineIndex(lineID)
        guard lines[index].emptyJug == reviewed, !lines[index].isTrashed, !lines[index].isHandled
        else { throw LedgerError.stalePreview }
        lines[index].emptyJug = status
    }

    mutating func editTripLine(lineID: UUID, operation: String, at: Date, _ edit: (inout ShoppingLine) throws -> Void) throws {
        try mutate(operation, at: at) { next in
            let index = try next.lineIndex(lineID)
            guard !next.lines[index].isTrashed, !next.lines[index].isHandled else { throw LedgerError.stalePreview }
            try edit(&next.lines[index])
        }
    }

    public mutating func startShoppingStop(named name: String, expectedRevision: UUID, at: Date = Date()) throws {
        guard revisionID == expectedRevision else { throw LedgerError.stalePreview }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try ledgerText(trimmed, nonempty: true, maximum: 512)
        try mutate("startShoppingStop", at: at) { next in
            next.shoppingStop = ShoppingStop(id: UUID(), name: trimmed)
        }
    }

    @discardableResult
    public mutating func addInStoreFind(name: String, quantity: Quantity?, expectedRevision: UUID, at: Date = Date()) throws -> UUID {
        guard revisionID == expectedRevision, quantity.map({ $0.amount > .zero }) ?? true else { throw LedgerError.stalePreview }
        return try mutate("addInStoreFind", at: at) { next in
            let id = next.appendManualFields(id: UUID(), contributionID: UUID(), name: name, quantity: quantity, notes: "", exclusions: [])
            let index = try next.lineIndex(id)
            next.lines[index].tripUndo = GroceryTripUndo(next.lines[index], action: .addFind, at: at)
            next.lines[index].checkedAt = at
            next.lines[index].tripPick = quantity.map { PhysicalGroceryPick(amount: $0, at: at, packageBasis: []) }
            return id
        }
    }

    public mutating func setChecked(lineID: UUID, checked: Bool, at: Date = Date()) throws {
        let checkedIndex = checked ? try lineIndex(lineID) : nil
        if let checkedIndex, lines[checkedIndex].isChecked { return }
        try mutate("setChecked", at: at) { next in
            let index = try checkedIndex ?? next.lineIndex(lineID)
            let before = next.lines[index]
            next.lines[index].pickedPrice = nil
            if checked {
                // An ordinary first check can be undone by unchecking. Only a
                // previous pick or stop observation needs a restoration snapshot.
                next.lines[index].tripUndo = before.inStorePickedAt != nil || before.stopObservation != nil
                    ? GroceryTripUndo(before, action: .pick, at: at) : nil
                // Validation guarantees that duplicate and reservation edges stay
                // within one line. Its sources explain both the amount and the packs.
                let members = next.contributions(forLineID: lineID)
                let amount = try next.quantity(for: before, members: members, edges: next.allocations)
                next.lines[index].tripPick = try amount.flatMap {
                    guard $0.amount > .zero else { return nil }
                    let labels = next.itemPackages(from: members)[lineID] ?? []
                    return try next.cumulativePick(for: before, total: $0, requested: $0, at: at, sourcePackages: labels)
                }
                if amount == nil, let packages = GroceryPackageCount(reviewedSources: members) {
                    next.lines[index].packagePick = GroceryPackagePick(packages: packages, at: at)
                }
                next.lines[index].checkedAt = at
                next.lines[index].stopObservation = nil
            } else {
                next.lines[index].tripUndo = nil
                next.lines[index].tripPick = nil
                next.lines[index].packagePick = nil
                next.lines[index].checkedAt = nil
                next.lines[index].stopObservation = nil
            }
        }
    }
    /// All reviewed picks share a single revision. Each retains its own usual
    /// in-store Undo, including the old physical amount and price evidence.
    public mutating func applyCartBudgetPlan(_ plan: CartBudgetPlan, at: Date = Date()) throws {
        try plan.validate(in: self)
        try mutate("cartBudget", at: at) { next in
            let stop = next.currentStop.id
            try plan.apply(to: &next.lines, stop: stop, basis: next.basisRevision, at: at)
            let after = next.pickedCartSubtotal
            let removed = plan.changes.filter { $0.option == .later }.count
            guard after.total == plan.after, after.picked == plan.source.subtotal.picked - removed,
                  after.priced == plan.source.subtotal.priced - removed else { throw LedgerError.stalePreview }
        }
    }

    mutating func updateBudgetLine(_ id: UUID, revision: UUID, operation: String,
                                   _ update: (inout ShoppingLine) throws -> Void) throws {
        guard revisionID == revision else { throw LedgerError.stalePreview }
        try editTripLine(lineID: id, operation: operation, at: Date(), update)
    }

    /// Customer service may respond after a grocery is handled. Only the receipt follow-up can change.
    public mutating func updateCouponRecovery(lineID: UUID, expectedRevision: UUID,
                                              action: CouponRecovery.Action, at: Date = Date()) throws {
        guard revisionID == expectedRevision else { throw LedgerError.stalePreview }
        try mutate("couponRecovery", at: at) { next in
            let index = try next.lineIndex(lineID)
            guard !next.lines[index].isTrashed, var coupon = next.lines[index].pinnedCoupon else {
                throw LedgerError.stalePreview
            }
            try coupon.applyRecovery(action, currency: next.basis.currency, at: at)
            next.lines[index].pinnedCoupon = coupon
        }
    }

    /// Records evidence for this specific pick. Checkout has its own evidence.
    public mutating func recordPickedPrice(lineID: UUID, expectedRevision: UUID, total: Money?,
                                           membership: Bool, weighted: Bool, conditionsConfirmed: Bool,
                                           shelf: PickedShelfPrice? = nil, discount: Money? = nil) throws {
        guard revisionID == expectedRevision else { throw LedgerError.stalePreview }
        try mutate("pickedPrice", at: Date()) { next in
            let index = try next.lineIndex(lineID)
            let line = next.lines[index]
            guard let picked = line.inStorePickedAt, !line.isTrashed, !line.isHandled else { throw LedgerError.stalePreview }
            let price = PickedLinePrice(total: total, membership: membership, weighted: weighted,
                conditionsConfirmed: conditionsConfirmed, checkedAt: picked, name: line.name,
                quantity: try next.pickedQuantity(forLineID: lineID), basisRevision: next.basisRevision, shelf: shelf, discount: discount)
            try price.validate(currency: next.basis.currency)
            next.lines[index].pickedPrice = price
        }
    }

    public mutating func handle(lineID: UUID, by: String, at: Date = Date()) throws {
        try mutate("handle", at: at) { next in try next.markHandled(lineID, by: by, at: at) }
    }
    private mutating func markHandled(_ lineID: UUID, by: String, at date: Date) throws {
        try ledgerText(by, nonempty: true, maximum: 512)
        let index = try self.lineIndex(lineID)
        lines[index].dinnerAtHomeAt = nil
        lines[index].handledBy = by; lines[index].handledAt = date
    }
    public mutating func reopen(lineID: UUID, at: Date = Date()) throws {
        try mutate("reopen", at: at) { next in
            let index = try next.lineIndex(lineID)
            next.lines[index].tripPick = nil; next.lines[index].packagePick = nil
            next.lines[index].tripUndo = nil; next.lines[index].stopObservation = nil
            next.lines[index].checkedAt = nil; next.lines[index].handledBy = nil; next.lines[index].handledAt = nil
            next.lines[index].dinnerAtHomeAt = nil
        }
    }
    public mutating func trash(lineID: UUID, at: Date = Date()) throws {
        try mutate("trash", at: at) { next in next.lines[try next.lineIndex(lineID)].trashedAt = at }
    }
    /// Restoring deletion preserves the separately recorded check/handling status.
    public mutating func restore(lineID: UUID, at: Date = Date()) throws {
        try mutate("restore", at: at) { next in
            guard !next.contributions(forLineID: lineID).isEmpty else { throw LedgerError.invalid("noActiveSources") }
            next.lines[try next.lineIndex(lineID)].trashedAt = nil
        }
    }

    public mutating func updateBasis(_ proposed: ShopBasis, evidenceFor terms: ShopBasis.RetailerTerms? = nil,
                                     reviewing expectedRevisionID: UUID? = nil, at: Date = Date()) throws {
        guard expectedRevisionID == nil || expectedRevisionID == revisionID else { throw LedgerError.stalePreview }
        if let image = proposed.retailerPreview?.screenshot,
           (image != basis.retailerPreview?.screenshot || proposed.retailerTerms != basis.retailerTerms),
           terms != proposed.retailerTerms { throw LedgerError.stalePreview }
        var newBasis = proposed
        if basis.retailerTerms != proposed.retailerTerms, terms != proposed.retailerTerms {
            if basis.retailerPreview != nil { newBasis.retailerPreview = nil }
            if basis.knownFees != nil { newBasis.knownFees = nil }
        }
        try newBasis.validate()
        guard basis != newBasis else { return }
        try mutate("updateBasis", at: at) { next in
            next.basis = newBasis; next.basisRevision = try increment(next.basisRevision)
        }
    }
    public mutating func attachQuote(_ reference: LedgerQuoteReference) throws {
        guard reference.basisRevision == basisRevision, reference.ledgerRevision == revision else { throw LedgerError.stalePreview }
        try ledgerDate(reference.createdAt); try ledgerText(reference.source)
        quoteReference = reference
    }

    /// Only the coordinated physical-carryover path may create this calendar target.
    /// It retains source recipe identity and creates no grocery lines/contributions.
    public mutating func appendConfirmedCarryover(_ plan: DinnerCarryoverPlan, at: Date) throws {
        try plan.validate()
        guard plan.link.sourceShopID == id else { throw LedgerError.invalid("carryoverShop") }
        let source = plan.source
        let target = MealOccurrence(carryover: plan.link, id: plan.occurrenceID,
            templateID: source.templateID, templateRevision: source.templateRevision,
            title: source.title, servings: plan.servings, notes: source.notes, sourceURL: source.sourceURL,
            sourceEvidence: source.sourceEvidence, exclusions: plan.targetExclusions, servingGroups: [],
            leadTimeMinutes: nil, completedSteps: [], ingredientContributionIDs: [],
            scheduledDay: plan.day, isHidden: false, removedAt: nil)
        if let prior = mealOccurrences.first(where: { $0.id == plan.occurrenceID }) {
            guard prior == target else { throw DinnerPlanningError.operationConflict }; return
        }
        guard revisionID == plan.baseRevisionID,
              mealOccurrences.first(where: { $0.id == source.id }) == (plan.purchasedSource ?? source) else { throw DinnerPlanningError.stalePreview }
        try mutate("physical-carryover:v1:\(plan.link.operationID)", at: at, revisionID: plan.revisionID) { next in
            next.mealOccurrences.append(target)
        }
    }

    @discardableResult
    public mutating func chooseMeal(_ template: MealTemplate, on: Date? = nil, at: Date = Date(), occurrenceID: UUID = UUID()) throws -> UUID {
        try template.validate()
        let scheduledDay = try on.map { try MealDay(date: $0, timeZoneIdentifier: basis.timeZoneIdentifier) }
        return try mutate("chooseMeal", at: at) { next in
            var ingredientIDs: [UUID] = []
            for ingredient in template.ingredients {
                let lineID = next.appendLine(name: ingredient.name, notes: ingredient.notes)
                let contributionID = UUID(); ingredientIDs.append(contributionID)
                next.contributions.append(LedgerContribution(id: contributionID, lineID: lineID,
                    source: .meal(occurrenceID: occurrenceID), productName: ingredient.name, quantity: ingredient.quantity,
                    originalText: ingredient.contributionWording, notes: ingredient.notes,
                    exclusions: template.exclusions + ingredient.exclusions, removedAt: nil, checkedWithoutAmount: ingredient.checkedWithoutAmount))
            }
            next.mealOccurrences.append(MealOccurrence(id: occurrenceID, templateID: template.id, templateRevision: template.revision,
                title: template.title, servings: template.servings, notes: template.notes, sourceURL: template.sourceURL,
                sourceEvidence: template.sourceEvidence, recipeSteps: template.recipeSteps, exclusions: template.exclusions, servingGroups: template.servingGroups, leadTimeMinutes: template.leadTimeMinutes,
                completedSteps: template.completedSteps, ingredientContributionIDs: ingredientIDs, scheduledDay: scheduledDay,
                isHidden: false, removedAt: nil))
            return occurrenceID
        }
    }

    public mutating func scheduleMeal(occurrenceID: UUID, on: Date?, at: Date = Date()) throws {
        let day = try on.map { try MealDay(date: $0, timeZoneIdentifier: basis.timeZoneIdentifier) }
        try scheduleMeal(occurrenceID: occurrenceID, day: day, at: at)
    }
    public mutating func scheduleMeal(occurrenceID: UUID, day: MealDay?, at: Date = Date()) throws {
        try day?.validate()
        try mutate("scheduleMeal", at: at) { next in
            let index = try next.mealIndex(occurrenceID)
            guard next.mealOccurrences[index].carryover == nil else { throw DinnerPlanningError.reviewRequired("physicalCarryover") }
            next.mealOccurrences[index].scheduledDay = day
        }
    }
    public mutating func updateMeal(occurrenceID: UUID, title: String, notes: String, at: Date = Date()) throws {
        try mutate("updateMeal", at: at) { next in
            let index = try next.mealIndex(occurrenceID)
            guard next.mealOccurrences[index].carryover == nil else { throw DinnerPlanningError.reviewRequired("physicalCarryover") }
            next.mealOccurrences[index].title = title; next.mealOccurrences[index].notes = notes
        }
    }
    public mutating func setMealHidden(occurrenceID: UUID, hidden: Bool, at: Date = Date()) throws {
        try mutate("setMealHidden", at: at) { next in
            let index = try next.mealIndex(occurrenceID)
            guard next.mealOccurrences[index].carryover == nil else { throw DinnerPlanningError.reviewRequired("physicalCarryover") }
            next.mealOccurrences[index].isHidden = hidden
        }
    }
    public mutating func removeMeal(occurrenceID: UUID, at: Date = Date()) throws {
        try mutate("removeMeal", at: at) { next in
            let index = try next.mealIndex(occurrenceID)
            guard next.mealOccurrences[index].carryover == nil else { throw DinnerPlanningError.reviewRequired("physicalCarryover") }
            try next.removeSources(Set(next.mealOccurrences[index].ingredientContributionIDs), at: at)
            next.mealOccurrences[index].removedAt = at
        }
    }

    /// Moves the need to the supply line and links a reviewed amount within it.
    /// Partial links leave the remaining need additive; existing links are replaced.
    public mutating func linkContribution(contributionID: UUID, within supplyID: UUID, quantity: Quantity,
                                           at: Date = Date()) throws {
        try mutate("linkContribution", at: at) { next in
            try next.link(contributionID: contributionID, supplyID: supplyID, quantity: quantity, at: at)
        }
    }

    @discardableResult
    public mutating func addProtectedNeed(name: String, quantity: Quantity?, purpose: String, within: UUID? = nil,
                                          notes: String = "", exclusions: [String] = [], at: Date = Date()) throws -> UUID {
        try ledgerText(purpose, nonempty: true, maximum: 512)
        return try mutate("addProtectedNeed", at: at) { next in
            let lineID = next.appendLine(name: name, notes: notes)
            let sourceID = UUID()
            next.contributions.append(LedgerContribution(id: sourceID, lineID: lineID,
                source: .protectedNeed(purpose: purpose), productName: name, quantity: quantity,
                originalText: quantity?.originalLiteral ?? name, notes: notes, exclusions: exclusions, removedAt: nil))
            if let within {
                guard let quantity else { throw LedgerError.incompatibleMatch }
                try next.link(contributionID: sourceID, supplyID: within, quantity: quantity, at: at)
            }
            return sourceID
        }
    }

    /// Candidate matching always applies hard exclusions before any ranking.
    public func matchingLines(name: String, quantity: Quantity?, exclusions: [String] = []) -> [ShoppingLine] {
        lines.filter { line in
            (try? requireMatch(name: name, quantity: quantity, exclusions: exclusions, lineID: line.id)) != nil
        }.sorted { $0.originalOrder < $1.originalOrder }
    }

    public func validate() throws {
        try basis.validate(); try ledgerText(title, nonempty: true, maximum: 512)
        if let change = initialCheckoutChange {
            guard change.basis.currency == basis.currency else { throw LedgerError.invalid("tripCurrency") }
            _ = try change.comparison(for: id)
        }
        guard revision >= 0, basisRevision >= 0, basisRevision <= revision,
              lines.count <= 10_000, contributions.count <= 20_000, allocations.count <= 20_000,
              mealOccurrences.count <= 2_000, importBatches.count <= 2_000, revisions.count <= 100_000 else {
            throw LedgerError.invalid("ledgerSizeOrRevision")
        }
        try uniqueIDs(lines.map(\.id)); try uniqueIDs(contributions.map(\.id)); try uniqueIDs(allocations.map(\.id))
        try uniqueIDs(mealOccurrences.map(\.id)); try uniqueIDs(importBatches.map(\.id)); try uniqueIDs(revisions.map(\.id))
        guard Set(lines.map(\.originalOrder)) == Set(0..<lines.count) else { throw LedgerError.invalid("originalOrder") }
        if let shoppingStop { try ledgerText(shoppingStop.name, nonempty: true, maximum: 512) }
        let lineIDs = Set(lines.map(\.id))
        let mealSources = Dictionary(uniqueKeysWithValues: mealOccurrences.map { ($0.id, Set($0.ingredientContributionIDs)) })
        let batchSources = Dictionary(uniqueKeysWithValues: importBatches.map { ($0.id, Set($0.contributionIDs)) })
        let sources = Dictionary(uniqueKeysWithValues: contributions.map { ($0.id, $0) })
        let receipts = stapleReviews ?? []
        guard receipts.count <= 10_000, Set(receipts.map(\.source)).count == receipts.count,
              receipts.allSatisfy({ $0.source.shopID != id && ($0.newLineID != nil) == ($0.choice == .needed) &&
                  ($0.newLineID.map(lineIDs.contains) ?? true) }) else { throw LedgerError.invalid("stapleReviews") }
        for receipt in receipts {
            if let handled = receipt.handledLine {
                guard receipt.choice == .alreadyHandled, lineIDs.contains(handled.lineID) else { throw LedgerError.invalid("stapleHandledLine") }
                try ledgerText(handled.boughtBy, nonempty: true, maximum: 512)
            }
            if let quantity = receipt.quantity {
                guard receipt.choice == .needed, quantity.amount > .zero else { throw LedgerError.invalid("stapleQuantity") }
                try quantity.validate()
            }
        }
        if let reason = mainTripReasonID, !lineIDs.contains(reason) { throw LedgerError.notFound(reason) }
        for line in lines {
            try line.validateTrip(currency: basis.currency)
            try line.pickedPrice?.validate(currency: basis.currency)
            try line.pinnedCoupon?.validate(currency: basis.currency)
            if let approval = line.stapleApproval {
                try ledgerText(approval.purpose, nonempty: true, maximum: 512)
                try ledgerText(approval.branch, nonempty: true, maximum: 512)
                try ledgerDate(approval.approvedAt)
            }
            try ledgerText(line.name, nonempty: true, maximum: 512); try ledgerText(line.notes); try ledgerText(line.aisle, maximum: 512)
            guard line.originalOrder >= 0, (line.handledAt == nil) == (line.handledBy == nil) else { throw LedgerError.invalid("lineState") }
            if let by = line.handledBy { try ledgerText(by, nonempty: true, maximum: 512) }
            try ledgerDate(line.checkedAt); try ledgerDate(line.handledAt); try ledgerDate(line.trashedAt)
        }
        for source in contributions {
            if let cookingOnly = source.cookingOnly {
                guard cookingOnly, source.source.isMeal, !lineIDs.contains(source.lineID),
                      source.capture == nil, source.originalPack == nil, source.reviewedPackages == nil
                else { throw LedgerError.invalid("cookingOnly") }
            } else {
                guard lineIDs.contains(source.lineID) else { throw LedgerError.notFound(source.lineID) }
            }
            try ledgerText(source.productName, nonempty: true, maximum: 512); try ledgerText(source.originalText)
            try ledgerText(source.notes); try source.quantity?.validate(); try validateExclusions(source.exclusions)
            if let packages = source.reviewedPackages {
                guard source.canEditPackageCount, packages.count > 0, source.quantity == nil else {
                    throw LedgerError.invalid("groceryPackageCount")
                }
            }
            try source.originalPack?.validate()
            _ = try source.capture?.resolvedQuantity()
            try permittedProduct(source.productName, exclusions: source.exclusions); try ledgerDate(source.removedAt)
            switch source.source {
            case .manual: break
            case let .imported(batchID):
                guard batchSources[batchID]?.contains(source.id) == true
                else { throw LedgerError.invalid("importSource") }
            case let .meal(occurrenceID):
                guard mealSources[occurrenceID]?.contains(source.id) == true
                else { throw LedgerError.invalid("mealSource") }
            case let .protectedNeed(purpose): try ledgerText(purpose, nonempty: true, maximum: 512)
            }
        }
        for meal in mealOccurrences {
            if let carryover = meal.carryover {
                try carryover.validate()
                guard carryover.sourceShopID == id, carryover.sourceOccurrenceID != meal.id,
                      mealOccurrences.contains(where: { $0.id == carryover.sourceOccurrenceID }),
                      meal.ingredientContributionIDs.isEmpty, meal.servingGroups.isEmpty,
                      meal.scheduledDay != nil else { throw LedgerError.invalid("physicalCarryover") }
            }
            try ledgerText(meal.title, nonempty: true, maximum: 512); try ledgerText(meal.notes); try validateExclusions(meal.exclusions)
            if let url = meal.sourceURL { try ledgerText(url, maximum: 2048) }
            guard meal.servings > .zero, meal.templateRevision.map({ $0 >= 0 }) ?? true,
                  meal.ingredientContributionIDs.count <= 200 else { throw LedgerError.invalid("mealOccurrence") }
            if let steps = meal.recipeSteps { try RecipeStep.validate(steps, ingredientCount: meal.ingredientContributionIDs.count) }
            try uniqueIDs(meal.ingredientContributionIDs); try meal.scheduledDay?.validate(); try ledgerDate(meal.removedAt)
            let validationTemplate = MealTemplate(title: meal.title, servings: meal.servings, notes: meal.notes,
                sourceURL: meal.sourceURL, exclusions: meal.exclusions, servingGroups: meal.servingGroups,
                leadTimeMinutes: meal.leadTimeMinutes, completedSteps: meal.completedSteps, sourceEvidence: meal.sourceEvidence)
            try validationTemplate.validate()
            for sourceID in meal.ingredientContributionIDs {
                guard let source = sources[sourceID], source.source == .meal(occurrenceID: meal.id),
                      (meal.removedAt == nil || source.removedAt != nil) else { throw LedgerError.invalid("mealSource") }
            }
        }
        for batch in importBatches {
            try validatePreview(batch.preview); try ledgerDate(batch.createdAt); try ledgerDate(batch.undoneAt)
            if let original = batch.originalSelection {
                guard batch.source == .selectedText else { throw LedgerError.invalid("importSource") }
                try ledgerText(original, nonempty: true, maximum: StagedListImport.maximumTextBytes)
            }
            let previewIDs = Set(batch.preview.lines.map(\.id))
            guard batch.id == batch.preview.id, batch.preview.shopID == id,
                  batch.preview.baseRevision < revision,
                  Set(batch.decisions.keys).isSubset(of: previewIDs) else { throw LedgerError.invalid("importBatch") }
            try uniqueIDs(batch.contributionIDs)
            for sourceID in batch.contributionIDs {
                guard let source = sources[sourceID], source.source == .imported(batchID: batch.id),
                      previewIDs.contains(sourceID),
                      (batch.undoneAt == nil || source.removedAt != nil) else { throw LedgerError.invalid("importSource") }
            }
        }
        try validateAllocations(sources: sources)
        // Preserve every per-line arithmetic/overflow check, using indexes for this
        // validation pass only. No cached state can outlive a mutation or decode.
        let membersByLine = Dictionary(grouping: contributions.filter { $0.removedAt == nil }, by: \.lineID)
        let edgesByLine = Dictionary(grouping: allocations) { sources[$0.demandContributionID]?.lineID }
        for line in lines {
            let members = membersByLine[line.id] ?? []
            if let checked = line.dinnerAtHomeAt {
                try ledgerDate(checked)
                guard members.count == 1, members[0].isHandCheckedUnmeasuredIngredient, !line.isChecked,
                      line.handledAt == nil, line.tripPick == nil, line.packagePick == nil else {
                    throw LedgerError.invalid("atHomeIngredient")
                }
            }
            let requested = try quantity(for: line, members: members, edges: edgesByLine[line.id] ?? [], validatingStoredPick: true)
            try line.packagePick?.validate(members: members, physical: line.tripPick, checkedAt: line.checkedAt)
            try line.tripUndo?.packagePick?.validate(members: members, physical: line.tripUndo?.pick, checkedAt: line.tripUndo?.checkedAt)
            if let actual = line.tripPick {
                if let requested {
                    guard let picked = try actual.amount.converted(to: requested.unit),
                          line.isChecked == (picked >= requested.amount) else { throw LedgerError.invalid("tripPickAmount") }
                } else {
                    guard line.isChecked, !members.isEmpty, members.allSatisfy(\.isHandCheckedUnmeasuredIngredient)
                    else { throw LedgerError.invalid("tripPickAmount") }
                }
                guard !line.isChecked || line.checkedAt == actual.at else { throw LedgerError.invalid("tripPickAmount") }
            }
            guard !line.isChecked || line.stopObservation == nil,
                  line.stopObservation?.outcome != .deferred || line.inStorePickedAt == nil else {
                throw LedgerError.invalid("tripPickOutcome")
            }
        }
        var parent: UUID?
        var number = 0
        for entry in revisions {
            number = try increment(number)
            guard entry.number == number, entry.basisRevision >= 0, entry.basisRevision <= basisRevision,
                  entry.parentID == parent else { throw LedgerError.invalid("revisionChain") }
            try ledgerDate(entry.createdAt); try ledgerText(entry.operation, nonempty: true, maximum: 128)
            try entry.previousRetailerBasis?.validate()
            try entry.savedDinnerReceipt?.validate(revision: entry)
            parent = entry.id
        }
        guard revisions.count == revision, revisions.last.map({ $0.id == revisionID }) ?? (revision == 0)
        else { throw LedgerError.invalid("revisionHead") }
        if let quoteReference {
            guard quoteReference.basisRevision == basisRevision, quoteReference.ledgerRevision == revision else { throw LedgerError.stalePreview }
            try ledgerDate(quoteReference.createdAt); try ledgerText(quoteReference.source)
        }
    }

    /// Internal allowlisted transaction port. Runtime authorization and operation replay are
    /// owned by DinnerPlanningEngine; no public arbitrary workspace replacement is exposed.
    mutating func applyDinnerChanges(_ changes: [DinnerLedgerChange], expectedRevisionID: UUID,
                                    revisionID: UUID, operationID: UUID, at: Date, repeatWeek: RepeatWeek.Plan? = nil,
                                    staples: [RepeatWeek.PreparedStaple] = []) throws {
        guard self.revisionID == expectedRevisionID else { throw DinnerPlanningError.stalePreview }
        guard (!changes.isEmpty || !staples.isEmpty), changes.count + staples.count <= 500 else { throw DinnerPlanningError.invalid("changes") }
        try mutate("dinner:\(operationID.uuidString)", at: at, revisionID: revisionID) { next in
            var touchedMeals = Set<UUID>()
            var adoptedBasis = false
            for (changeIndex, change) in changes.enumerated() {
                switch change {
                case .choose(let dinner):
                    try dinner.validate()
                    guard touchedMeals.insert(dinner.occurrenceID).inserted,
                          !next.mealOccurrences.contains(where: { $0.id == dinner.occurrenceID }) else { throw DinnerPlanningError.operationConflict }
                    let included = dinner.includedIngredientIndices
                    let atHome = Set(dinner.confirmedAtHomeIngredientIDs ?? [])
                    for index in included {
                        let ingredient = dinner.template.ingredients[index]
                        let lineID: UUID
                        if dinner.cookingOnly == true {
                            // Keep the ingredient identity and amount for cooking.
                            // Do not materialize the reserved ID as a list row.
                            lineID = dinner.lineIDs[index]
                        } else if let reviewed = dinner.reviewedGroceryLines?[index] {
                            guard let line = next.lines.first(where: { $0.id == reviewed && !$0.isChecked && !$0.isHandled && !$0.isTrashed }),
                                  line.name == ingredient.name, line.notes == ingredient.notes,
                                  next.contributions(forLineID: reviewed).allSatisfy({ source in
                                      Set(source.exclusions) == Set(dinner.template.exclusions + ingredient.exclusions)
                                          && source.notes == ingredient.notes
                                  })
                            else { throw DinnerPlanningError.reviewRequired("groceryMatch") }
                            lineID = reviewed
                        } else { lineID = next.appendLine(id: dinner.lineIDs[index], name: ingredient.name, notes: ingredient.notes) }
                        if atHome.contains(ingredient.id) {
                            let index = try next.lineIndex(lineID)
                            next.lines[index].dinnerAtHomeAt = at
                        }
                        next.contributions.append(LedgerContribution(id: dinner.contributionIDs[index], lineID: lineID,
                            source: .meal(occurrenceID: dinner.occurrenceID), productName: ingredient.name, quantity: ingredient.quantity,
                            originalText: ingredient.contributionWording, notes: ingredient.notes,
                            exclusions: dinner.template.exclusions + ingredient.exclusions, removedAt: nil,
                            checkedWithoutAmount: ingredient.checkedWithoutAmount, cookingOnly: dinner.cookingOnly))
                    }
                    let template = dinner.template
                    next.mealOccurrences.append(MealOccurrence(repeatedFrom: repeatWeek?.meals[changeIndex].source, id: dinner.occurrenceID, templateID: template.id, templateRevision: template.revision,
                        title: template.title, servings: dinner.plannedServings ?? template.servings, notes: template.notes, sourceURL: template.sourceURL,
                        sourceEvidence: template.sourceEvidence, recipeSteps: template.recipeSteps.map { RecipeStep.rebinding($0, from: template.ingredients, to: included.map { template.ingredients[$0] }) }, exclusions: template.exclusions, servingGroups: template.servingGroups + [dinner.lunchHold].compactMap { $0 }, leadTimeMinutes: template.leadTimeMinutes,
                        completedSteps: template.completedSteps, ingredientContributionIDs: included.map { dinner.contributionIDs[$0] },
                        scheduledDay: dinner.day, isHidden: false, removedAt: nil))
                case .move(let occurrenceID, let day):
                    guard touchedMeals.insert(occurrenceID).inserted else { throw DinnerPlanningError.invalid("duplicateMealChange") }
                    try day?.validate()
                    let index = try next.mealIndex(occurrenceID)
                    guard next.mealOccurrences[index].carryover == nil else { throw DinnerPlanningError.reviewRequired("physicalCarryover") }
                    next.mealOccurrences[index].scheduledDay = day
                case .adjust(let adjustment):
                    guard touchedMeals.insert(adjustment.occurrenceID).inserted else { throw DinnerPlanningError.invalid("duplicateMealChange") }
                    let index = try next.mealIndex(adjustment.occurrenceID)
                    let meal = next.mealOccurrences[index]
                    guard meal.carryover == nil else { throw DinnerPlanningError.reviewRequired("physicalCarryover") }
                    guard Set(adjustment.quantities.map(\.contributionID)).isSubset(of: Set(meal.ingredientContributionIDs)) else { throw DinnerPlanningError.invalid("unrelatedContribution") }
                    for group in meal.servingGroups where group.isProtected {
                        guard adjustment.groups.contains(group) else { throw DinnerPlanningError.reviewRequired("protectedGroup") }
                    }
                    if let day = adjustment.scheduledDay { next.mealOccurrences[index].scheduledDay = day }
                    next.mealOccurrences[index].servings = adjustment.servings
                    next.mealOccurrences[index].servingGroups = adjustment.groups
                    for edit in adjustment.quantities {
                        let source = try next.contributionIndex(edit.contributionID)
                        guard next.contributions[source].removedAt == nil else { throw DinnerPlanningError.invalid("removedContribution") }
                        next.contributions[source].quantity = edit.quantity
                        if edit.quantity != nil { next.contributions[source].checkedWithoutAmount = nil }
                    }
                case .remove(let occurrenceID):
                    guard touchedMeals.insert(occurrenceID).inserted else { throw DinnerPlanningError.invalid("duplicateMealChange") }
                    let index = try next.mealIndex(occurrenceID)
                    guard !next.mealOccurrences[index].servingGroups.contains(where: \.isProtected) else { throw DinnerPlanningError.reviewRequired("separateProtectedNeedsBeforeRemoval") }
                    guard next.mealOccurrences[index].carryover == nil else { throw DinnerPlanningError.reviewRequired("physicalCarryover") }
            try next.removeSources(Set(next.mealOccurrences[index].ingredientContributionIDs), at: at)
                    next.mealOccurrences[index].removedAt = at
                case .reserve(let reservation):
                    let lineID = next.appendLine(id: reservation.lineID, name: reservation.name)
                    next.contributions.append(LedgerContribution(id: reservation.contributionID, lineID: lineID,
                        source: .protectedNeed(purpose: reservation.purpose), productName: reservation.name,
                        quantity: reservation.quantity, originalText: reservation.quantity.originalLiteral,
                        notes: "", exclusions: [], removedAt: nil))
                    if let supply = reservation.withinContributionID {
                        try next.link(contributionID: reservation.contributionID, supplyID: supply, quantity: reservation.quantity, at: at)
                        // Linking uses an internal random ID; replace it with the proposal's reserved ID.
                        if let index = next.allocations.firstIndex(where: { $0.kind == .withinExisting && $0.demandContributionID == reservation.contributionID }) {
                            let edge = next.allocations[index]
                            next.allocations[index] = AllocationEdge(id: reservation.allocationID,
                                demandContributionID: edge.demandContributionID, supplyContributionID: edge.supplyContributionID,
                                quantity: edge.quantity, kind: edge.kind)
                        }
                    }
                case .adoptBasis(let basis):
                    guard !adoptedBasis else { throw DinnerPlanningError.invalid("duplicateBasis") }; adoptedBasis = true
                    try basis.validate()
                    if basis != next.basis { next.basis = basis; next.basisRevision = try increment(next.basisRevision) }
                }
            }
            for row in staples {
                try next.applyStapleFields(row.selection.review, choice: row.selection.choice, quantity: row.selection.quantity,
                    exclusions: row.exclusions, handledLine: row.selection.handledLine, lineID: row.lineID, contributionID: row.contributionID, at: at)
            }
        }
    }

    mutating func restoreSwap(_ effect: DinnerSwapEffect, operationID: UUID, at date: Date) throws {
        try mutate("undoDinnerSwap-\(operationID)", at: date) { next in
            guard let originalIndex = next.mealOccurrences.firstIndex(where: { $0.id == effect.original.id }) else { throw LedgerError.notFound(effect.original.id) }
            let replacementIndex = try next.mealIndex(effect.replacementID)
            next.mealOccurrences[originalIndex] = effect.original
            next.mealOccurrences[replacementIndex].removedAt = date
            let oldSources = Dictionary(uniqueKeysWithValues: effect.before.ingredients.map { ($0.id, $0) })
            let oldLines = Dictionary(uniqueKeysWithValues: effect.before.lines.map { ($0.id, $0) })
            let createdSources = Set(effect.replacement.ingredientContributionIDs)
            let createdLines = Set(effect.after.lines.map(\.id)).subtracting(oldLines.keys)
            for index in next.contributions.indices {
                let id = next.contributions[index].id
                if let original = oldSources[id] { next.contributions[index] = original }
                else if createdSources.contains(id) { next.contributions[index].removedAt = date }
            }
            for index in next.lines.indices {
                let id = next.lines[index].id
                if let original = oldLines[id] { next.lines[index] = original }
                else if createdLines.contains(id) { next.lines[index].trashedAt = date }
            }
            let touchedEdges = Set(effect.after.edges.map(\.id))
            next.allocations.removeAll { touchedEdges.contains($0.id) }
            next.allocations += effect.before.edges
        }
    }

    private func changesOnlyBudget(to proposed: ShopBasis) -> Bool {
        var edited = basis
        edited.cap = proposed.cap
        edited.capFirmness = proposed.capFirmness
        edited.fixedReserve = proposed.fixedReserve
        return proposed != basis && proposed == edited
    }

    private mutating func mutate<T>(_ operation: String, at: Date, revisionID proposedRevisionID: UUID? = nil, _ action: (inout Self) throws -> T) throws -> T {
        try ledgerDate(at)
        try validate()
        var next = self
        let result = try action(&next)
        guard next.basis.currency == basis.currency else { throw LedgerError.invalid("tripCurrency") }
        if operation == "setChecked" {
            // The check cleared its own price. No name, source, allocation or basis
            // changed. Keep the usual cleanup of inactive prices in older records.
            for index in next.lines.indices where next.lines[index].pickedPrice != nil &&
                (next.lines[index].isHandled || next.lines[index].isTrashed) {
                next.lines[index].pickedPrice = nil
            }
        } else if operation == "updateBasis", changesOnlyBudget(to: next.basis) {
            // The quote still expires below. The items in hand and their shelf prices haven't changed.
            for index in lines.indices where lines[index].pickedPrice != nil || lines[index].tripUndo?.price != nil {
                next.lines[index] = updatingPickedPrices(for: lines[index], to: next.basisRevision)
            }
        } else if operation != "undoTripPick" {
            // Undo restores the prior pick, observation and price directly. It
            // consumes the undo snapshot and leaves requested amounts unchanged.
            try next.reconcileTripNeeds(previous: self)
            if operation != "pickedPrice" && operation != "cartBudget" {
                next.discardChangedPickPrices(previous: self)
            }
        }
        next.revision = try increment(next.revision)
        let parent = next.revisions.last?.id
        next.revisionID = proposedRevisionID ?? UUID()
        guard !next.revisions.contains(where: { $0.id == next.revisionID }) else { throw LedgerError.invalid("duplicateRevision") }
        let replacedEvidence = basis.knownFees != next.basis.knownFees || basis.retailerPreview != next.basis.retailerPreview
            || basis.retailerTerms != next.basis.retailerTerms
        let previousBasis = replacedEvidence && (basis.knownFees != nil || basis.retailerPreview != nil) ? basis : nil
        next.revisions.append(LedgerRevision(id: next.revisionID, parentID: parent, number: next.revision,
            basisRevision: next.basisRevision, createdAt: at, operation: operation, previousRetailerBasis: previousBasis))
        next.quoteReference = nil
        try next.validate()
        self = next
        return result
    }

    /// A later edit may change what is needed. Preserve an observed pick in a
    /// compatible unit, reopen an increased need, and retire its old undo review.
    private mutating func reconcileTripNeeds(previous: Self) throws {
        let tracked = lines.indices.filter { lines[$0].isChecked || lines[$0].tripPick != nil || lines[$0].packagePick != nil ||
            lines[$0].tripUndo != nil || lines[$0].stopObservation != nil || lines[$0].dinnerAtHomeAt != nil }
        guard !tracked.isEmpty else { return }
        let old = Dictionary(uniqueKeysWithValues: previous.lines.map { ($0.id, $0) })
        let changedSources = contributions != previous.contributions || allocations != previous.allocations
        let oldMembers = changedSources ? Dictionary(grouping: previous.contributions, by: \.lineID) : [:]
        let newMembers = changedSources ? Dictionary(grouping: contributions, by: \.lineID) : [:]
        let oldEdges = changedSources ? Dictionary(grouping: previous.allocations, by: \.demandContributionID) : [:]
        let newEdges = changedSources ? Dictionary(grouping: allocations, by: \.demandContributionID) : [:]
        var priorPackages: [UUID: [BasketPackage]]?
        var currentPackages: [UUID: [BasketPackage]]?
        for index in tracked {
            let line = lines[index]
            guard let prior = old[line.id] else { continue }
            let membersChanged = oldMembers[line.id] != newMembers[line.id]
            let edgesChanged = changedSources && (newMembers[line.id] ?? []).contains { newEdges[$0.id] != oldEdges[$0.id] }
            let identityChanged = prior.name != line.name
            if identityChanged || prior.notes != line.notes || membersChanged || edgesChanged || previous.basisRevision != basisRevision ||
                prior.handledAt != line.handledAt || prior.trashedAt != line.trashedAt {
                lines[index].tripUndo = nil
            }
            guard identityChanged || membersChanged || edgesChanged else { continue }
            lines[index].stopObservation = nil
            lines[index].dinnerAtHomeAt = nil
            let members = (newMembers[line.id] ?? []).filter { $0.removedAt == nil }
            if let checked = line.checkedAt, checked == prior.checkedAt, line.tripPick == nil, line.packagePick == nil {
                // Older checkoffs stored only a timestamp. Recover the original
                // amount before judging an edit against the new shopping need.
                guard !identityChanged else { lines[index].checkedAt = nil; continue }
                let original = (oldMembers[line.id] ?? []).filter { $0.removedAt == nil }
                if let amount = try previous.quantity(forLineID: line.id), amount.amount > .zero {
                    // No recorded package composition can be inferred from the edited list.
                    lines[index].tripPick = PhysicalGroceryPick(amount: amount, at: checked, packages: [])
                } else if let packages = GroceryPackageCount(reviewedSources: original) {
                    lines[index].packagePick = GroceryPackagePick(packages: packages, at: checked)
                } else {
                    // A name-only check cannot cover a newly specified amount.
                    if try quantity(forLineID: line.id) != nil || GroceryPackageCount(reviewedSources: members) != nil {
                        lines[index].checkedAt = nil
                    }
                    continue
                }
            }
            if let pick = lines[index].packagePick {
                if !identityChanged, let total = GroceryPackageCount(reviewedSources: members), total.kind == pick.packages.kind {
                    lines[index].checkedAt = pick.packages.count >= total.count ? pick.at : nil
                } else {
                    lines[index].packagePick = nil
                    lines[index].checkedAt = nil
                }
                continue
            }
            guard var pick = lines[index].tripPick else { continue }
            let checked: Bool
            if !identityChanged, let need = try quantity(forLineID: line.id),
               let physical = try pick.amount.converted(to: need.unit) {
                checked = physical >= need.amount
            } else if !identityChanged, !members.isEmpty, members.allSatisfy(\.isHandCheckedUnmeasuredIngredient) {
                checked = true
            } else {
                lines[index].checkedAt = nil
                lines[index].tripPick = nil
                continue
            }
            if pick.packages == nil, prior.tripPick == pick {
                if priorPackages == nil { priorPackages = previous.itemPackages }
                if currentPackages == nil { currentPackages = itemPackages }
                let oldPacks = priorPackages?[line.id] ?? [], newPacks = currentPackages?[line.id] ?? []
                if !oldPacks.isEmpty || !newPacks.isEmpty {
                    let oldNeed = try previous.quantity(forLineID: line.id), newNeed = try quantity(forLineID: line.id)
                    if oldPacks != newPacks || oldNeed != newNeed {
                        let original = try previous.physicalPackages(for: prior, requested: oldNeed, sourcePackages: oldPacks)
                        pick.packages = original ?? []
                        pick.packageBasis = nil
                        lines[index].tripPick = pick
                    }
                }
            }
            lines[index].checkedAt = checked ? pick.at : nil
        }
    }

    /// A price applies to the picked product and its reviewed amount. Clear changed
    /// evidence in the same mutation so reverting a later edit cannot revive it.
    private mutating func discardChangedPickPrices(previous: Self) {
        let priced = lines.indices.filter { lines[$0].pickedPrice != nil }
        guard !priced.isEmpty else { return }
        let ids = Set(priced.map { lines[$0].id })
        let oldLines = Dictionary(uniqueKeysWithValues: previous.lines.filter { ids.contains($0.id) }.map { ($0.id, $0) })
        func facts(_ shop: Self) -> (sources: [UUID: [LedgerContribution]], edges: [UUID?: [AllocationEdge]]) {
            let sources = shop.contributions.filter { $0.removedAt == nil && ids.contains($0.lineID) }
            let owners = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.lineID) })
            let edges = shop.allocations.filter { owners[$0.demandContributionID] != nil }
            return (Dictionary(grouping: sources, by: \.lineID), Dictionary(grouping: edges) { owners[$0.demandContributionID] })
        }
        let old = facts(previous), current = facts(self)
        for index in priced {
            let line = lines[index]
            guard let before = oldLines[line.id], line.pickedPrice == before.pickedPrice,
                  basisRevision == previous.basisRevision, line.checkedAt == before.checkedAt, line.tripPick == before.tripPick,
                  line.packagePick == before.packagePick, !line.isHandled, !line.isTrashed, line.name == before.name, line.notes == before.notes,
                  old.sources[line.id] == current.sources[line.id], old.edges[line.id] == current.edges[line.id]
            else { lines[index].pickedPrice = nil; continue }
        }
    }

    private mutating func appendLine(id: UUID = UUID(), name: String, notes: String = "") -> UUID {
        // validate() requires originalOrder to be exactly 0..<lines.count; lines
        // remain as tombstones when removed. Appending preserves that invariant.
        let order = lines.count
        lines.append(ShoppingLine(id: id, name: name, notes: notes, aisle: "", originalOrder: order,
                                  checkedAt: nil, handledBy: nil, handledAt: nil, trashedAt: nil))
        return id
    }
    private func lineIndex(_ id: UUID) throws -> Int {
        guard let index = lines.firstIndex(where: { $0.id == id }) else { throw LedgerError.notFound(id) }; return index
    }
    private func contributionIndex(_ id: UUID) throws -> Int {
        guard let index = contributions.firstIndex(where: { $0.id == id }) else { throw LedgerError.notFound(id) }; return index
    }
    private func mealIndex(_ id: UUID) throws -> Int {
        guard let index = mealOccurrences.firstIndex(where: { $0.id == id && $0.removedAt == nil }) else { throw LedgerError.notFound(id) }
        return index
    }

    private func requireMatch(name: String, quantity: Quantity?, exclusions: [String], lineID: UUID) throws {
        let line = lines[try lineIndex(lineID)]
        guard !line.isTrashed else { throw LedgerError.incompatibleMatch }
        try Self.requireMatch(name: name, quantity: quantity, exclusions: exclusions, targetName: line.name,
                              sources: contributions(forLineID: lineID))
    }

    private static func duplicateSupply(for entry: StagedImportLine, in sources: [LedgerContribution]) throws -> LedgerContribution {
        guard let quantity = entry.quantity, let supply = try sources.first(where: { candidate in
            guard candidate.source.canSupplyExistingQuantity, let original = candidate.quantity,
                  let amount = try quantity.converted(to: original.unit) else { return false }
            return amount == original.amount
        }) else { throw LedgerError.incompatibleMatch }
        return supply
    }

    private static func requireMatch(name: String, quantity: Quantity?, exclusions: [String],
                                     targetName: String, sources: [LedgerContribution]) throws {
        guard normalizedProduct(targetName) == normalizedProduct(name) else { throw LedgerError.incompatibleMatch }
        try permittedProduct(targetName, exclusions: exclusions)
        guard !sources.isEmpty, let quantity else { throw LedgerError.incompatibleMatch }
        for source in sources {
            try permittedProduct(name, exclusions: source.exclusions)
            try permittedProduct(source.productName, exclusions: exclusions)
            guard normalizedProduct(source.productName) == normalizedProduct(name), let existing = source.quantity,
                  try quantity.converted(to: existing.unit) != nil else { throw LedgerError.incompatibleMatch }
        }
    }

    private mutating func link(contributionID: UUID, supplyID: UUID, quantity: Quantity, at: Date) throws {
        let demandIndex = try contributionIndex(contributionID); let supplyIndex = try contributionIndex(supplyID)
        let demand = contributions[demandIndex]; let supply = contributions[supplyIndex]
        guard demand.removedAt == nil, supply.removedAt == nil,
              demand.source.isMeal || demand.source.isProtected, supply.source.canSupplyExistingQuantity,
              let needed = demand.quantity, let amount = try quantity.converted(to: needed.unit),
              amount > .zero, amount <= needed.amount else { throw LedgerError.incompatibleMatch }
        try requireMatch(name: demand.productName, quantity: demand.quantity, exclusions: demand.exclusions, lineID: supply.lineID)
        let oldLineID = demand.lineID
        contributions[demandIndex].lineID = supply.lineID
        allocations.removeAll { $0.kind == .withinExisting && $0.demandContributionID == contributionID }
        allocations.append(AllocationEdge(id: UUID(), demandContributionID: contributionID,
            supplyContributionID: supplyID, quantity: quantity, kind: .withinExisting))
        if oldLineID != supply.lineID && contributions(forLineID: oldLineID).isEmpty {
            lines[try lineIndex(oldLineID)].trashedAt = at
        }
    }

    private mutating func removeSources(_ removed: Set<UUID>, at: Date) throws {
        // If one duplicate source is undone, transfer its reservations to an
        // equal surviving alias. With no alias, the surviving need becomes additive.
        let active = contributions.filter { $0.removedAt == nil }
        let roots = duplicateRoots(for: active)
        for index in allocations.indices where allocations[index].kind == .withinExisting {
            let edge = allocations[index]
            if removed.contains(edge.supplyContributionID), !removed.contains(edge.demandContributionID),
               let original = active.first(where: { $0.id == edge.supplyContributionID }),
               let replacement = active.first(where: {
                   !removed.contains($0.id) && $0.source.canSupplyExistingQuantity && $0.lineID == original.lineID
                       && roots[$0.id] == roots[original.id]
               }) {
                allocations[index].supplyContributionID = replacement.id
            }
        }
        // Retain the remaining equivalence class even if its connecting node is removed.
        let survivors = active.filter { !removed.contains($0.id) }
        let grouped = Dictionary(grouping: survivors) { roots[$0.id] ?? $0.id }
        allocations.removeAll { removed.contains($0.demandContributionID) || removed.contains($0.supplyContributionID) }
        for members in grouped.values where members.count > 1 {
            guard let first = members.first, let quantity = first.quantity else { continue }
            let survivorRoots = duplicateRoots(for: survivors)
            for member in members.dropFirst() where survivorRoots[member.id] != survivorRoots[first.id] {
                allocations.append(AllocationEdge(id: UUID(), demandContributionID: member.id,
                    supplyContributionID: first.id, quantity: quantity, kind: .duplicate))
            }
        }
        for index in contributions.indices where removed.contains(contributions[index].id) { contributions[index].removedAt = at }
        for index in lines.indices where lines[index].trashedAt == nil && contributions(forLineID: lines[index].id).isEmpty { lines[index].trashedAt = at }
    }

    private func duplicateRoots(for members: [LedgerContribution], edges: [AllocationEdge]? = nil) -> [UUID: UUID] {
        var parent = Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0.id) })
        func root(_ id: UUID) -> UUID {
            var result = id
            while let next = parent[result], next != result { result = next }
            return result
        }
        for edge in edges ?? allocations where edge.kind == .duplicate && parent[edge.demandContributionID] != nil && parent[edge.supplyContributionID] != nil {
            let a = root(edge.demandContributionID), b = root(edge.supplyContributionID)
            if a != b { parent[a] = b }
        }
        for key in Array(parent.keys) { parent[key] = root(key) }
        return parent
    }

    private func validateAllocations(sources: [UUID: LedgerContribution]) throws {
        let active = contributions.filter { $0.removedAt == nil }
        let roots = duplicateRoots(for: active)
        var graph: [UUID: [UUID]] = [:]
        var pairs = Set<String>()
        var demandAmounts: [UUID: Rational] = [:]
        var supplyAmounts: [UUID: Rational] = [:]
        var groupQuantities: [UUID: Quantity] = [:]
        for member in active where member.source.canSupplyExistingQuantity {
            guard let quantity = member.quantity else { continue }
            let root = roots[member.id] ?? member.id
            if let current = groupQuantities[root], let amount = try quantity.converted(to: current.unit) {
                if amount > current.amount { groupQuantities[root] = Quantity(amount: amount, unit: current.unit, originalLiteral: quantity.originalLiteral) }
            } else { groupQuantities[root] = quantity }
        }
        for edge in allocations {
            guard edge.demandContributionID != edge.supplyContributionID,
                  let demand = sources[edge.demandContributionID], let supply = sources[edge.supplyContributionID],
                  demand.removedAt == nil, supply.removedAt == nil, demand.lineID == supply.lineID,
                  normalizedProduct(demand.productName) == normalizedProduct(supply.productName),
                  let needed = demand.quantity, let available = supply.quantity,
                  try needed.converted(to: available.unit) != nil else { throw LedgerError.invalid("allocationReference") }
            try edge.quantity.validate()
            try permittedProduct(supply.productName, exclusions: demand.exclusions)
            try permittedProduct(demand.productName, exclusions: supply.exclusions)
            let pair = "\(edge.kind.rawValue):\(demand.id):\(supply.id)"
            guard pairs.insert(pair).inserted else { throw LedgerError.invalid("duplicateAllocation") }
            graph[demand.id, default: []].append(supply.id)
            switch edge.kind {
            case .duplicate:
                guard demand.source.canSupplyExistingQuantity, supply.source.canSupplyExistingQuantity,
                      try edge.quantity.converted(to: needed.unit) != nil else { throw LedgerError.incompatibleMatch }
            case .withinExisting:
                guard demand.source.isMeal || demand.source.isProtected, supply.source.canSupplyExistingQuantity,
                      let used = try edge.quantity.converted(to: needed.unit), used > .zero,
                      let group = groupQuantities[roots[supply.id] ?? supply.id],
                      let reserved = try edge.quantity.converted(to: group.unit) else { throw LedgerError.incompatibleMatch }
                demandAmounts[demand.id] = try (demandAmounts[demand.id] ?? .zero).adding(used)
                let root = roots[supply.id] ?? supply.id
                supplyAmounts[root] = try (supplyAmounts[root] ?? .zero).adding(reserved)
            }
        }
        for (id, used) in demandAmounts {
            guard let needed = sources[id]?.quantity, used <= needed.amount else { throw LedgerError.allocationExceedsQuantity }
        }
        for (id, used) in supplyAmounts {
            guard let available = groupQuantities[id], used <= available.amount else { throw LedgerError.allocationExceedsQuantity }
        }
        // Iterative DFS bounds stack use even for a corrupt persisted graph.
        var visiting = Set<UUID>(), visited = Set<UUID>()
        for start in graph.keys where !visited.contains(start) {
            var stack: [(UUID, Bool)] = [(start, false)]
            while let (node, exiting) = stack.popLast() {
                if exiting { visiting.remove(node); visited.insert(node); continue }
                if visited.contains(node) { continue }
                guard visiting.insert(node).inserted else { throw LedgerError.invalid("allocationCycle") }
                stack.append((node, true))
                for child in graph[node] ?? [] { stack.append((child, false)) }
            }
        }
    }

    private func validatePreview(_ preview: StagedListImport) throws {
        try ledgerText(preview.originalText, maximum: StagedListImport.maximumTextBytes)
        guard preview.baseRevision >= 0, preview.lines.count <= StagedListImport.maximumLines else { throw LedgerError.invalid("importSize") }
        try uniqueIDs(preview.lines.map(\.id)); try uniqueIDs(preview.lines.map(\.proposedLineID))
        for line in preview.lines {
            try ledgerText(line.originalText, maximum: StagedListImport.maximumOriginalLineBytes); try ledgerText(line.name, nonempty: true, maximum: 512)
            if let record = line.csvRecord {
                try record.validate()
                guard preview.source == .csv, line.name == record.item, line.quantity == (try record.measure()),
                      line.capture == nil, line.pantryProductLink == nil, line.reviewedPackages == nil else {
                    throw LedgerError.invalid("csvRecord")
                }
            } else if preview.source == .csv { throw LedgerError.invalid("csvRecord") }
            try line.quantity?.validate()
            try line.originalPack?.validate()
            if let packages = line.reviewedPackages {
                guard packages.count > 0, line.quantity == nil, line.originalPack == nil, line.capture == nil,
                      line.pantryProductLink == nil else { throw LedgerError.invalid("groceryPackageCount") }
            }
            try validateExclusions(line.exclusions)
            if let capture = line.capture {
                guard line.quantity == (try capture.resolvedQuantity()) else { throw CaptureImportError.conflictingQuantity }
            }
            if let reason = line.unresolvedReason { try ledgerText(reason) }
            guard line.duplicateLineIDs.count <= 11_000 else { throw LedgerError.invalid("duplicateCandidates") }
        }
    }

    private static func parseLine(_ original: String) -> (name: String, quantity: Quantity?, reason: String?, pack: ListQuantityParser.PackLabel?) {
        var text = original.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("- ") || text.hasPrefix("• ") || text.hasPrefix("* ") { text.removeFirst(2) }
        guard !ListQuantityParser.containsGroceryMoney(text), !ListQuantityParser.isNumberLedGroceryName(text) else {
            return (text, nil, "Review the quantity and unit.", nil)
        }
        var tokens = ListQuantityParser.itemTokens(text)
        guard tokens.count >= 2 else { return (text, nil, "Review the quantity and unit.", nil) }
        let ranged = ListQuantityParser.takeRange(from: &tokens)
        let number = ranged ? nil : try? ListQuantityParser.takeListAmount(from: &tokens)
        guard ranged || number != nil else {
            return (text, nil, "Review the quantity and unit.", nil)
        }
        if let label = ListQuantityParser.takePackLabel(count: number, from: &tokens, original: original) {
            let name = tokens.joined(separator: " ")
            guard !name.isEmpty else { return (text, nil, "Add the item name.", label) }
            let quantity = label.total
            return (name, quantity, quantity == nil ? "Review the pack count and usable amount in each pack." : nil, label)
        }
        let measure = number.map { ListQuantityParser.takeMeasure($0, from: &tokens) }
        let name = tokens.joined(separator: " ")
        guard let measure, let amount = measure.amount else { return (name.isEmpty ? text : name, nil, "Review the quantity and unit.", nil) }
        if measure.unit == nil && ListQuantityParser.needsUnitReview(tokens.first) {
            return (name, nil, "Review the unsupported or approximate unit.", nil)
        }
        let unit = measure.unit ?? .count
        guard !name.isEmpty else { return (text, nil, "Add the item name.", nil) }
        return (name, Quantity(amount: amount, unit: unit, originalLiteral: original), nil, nil)
    }

}

func normalizedProduct(_ value: String) -> String {
    // Printable ASCII only needs case folding and space normalization.
    if value.utf8.allSatisfy({ (0x20...0x7e).contains($0) }) {
        return value.lowercased().split(separator: " ").joined(separator: " ")
    }
    return value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
}
func ledgerText(_ value: String, nonempty: Bool = false, maximum: Int = 8192) throws {
    guard value.utf8.count <= maximum, !nonempty || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw LedgerError.invalid("text")
    }
}
func ledgerDate(_ date: Date?) throws {
    if let date, !date.timeIntervalSinceReferenceDate.isFinite { throw LedgerError.invalid("date") }
}
private func uniqueIDs(_ ids: [UUID]) throws {
    guard Set(ids).count == ids.count else { throw LedgerError.invalid("duplicateID") }
}
private func increment(_ value: Int) throws -> Int {
    let (result, overflow) = value.addingReportingOverflow(1)
    guard !overflow else { throw DomainError.overflow }; return result
}
private func validateExclusions(_ exclusions: [String]) throws {
    guard exclusions.count <= 100 else { throw LedgerError.invalid("exclusions") }
    for exclusion in exclusions { try ledgerText(exclusion, nonempty: true, maximum: 512) }
}
func permittedProduct(_ name: String, exclusions: [String]) throws {
    guard !exclusions.isEmpty else { return }
    let words = normalizedProduct(name).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    let product = " " + words.joined(separator: " ") + " "
    for exclusion in exclusions {
        let term = normalizedProduct(exclusion).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
        if !term.isEmpty && product.contains(" " + term + " ") { throw LedgerError.excludedIngredient(exclusion) }
    }
}
