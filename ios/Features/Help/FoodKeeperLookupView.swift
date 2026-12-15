import CoreDomain
import SwiftUI

/// Pantry callers supply current storage and previously reviewed evidence for this batch.
/// A recount, receipt timestamp or move between locations is never an opening date.
struct FoodKeeperLookupContext {
    let foodName: String
    let storage: FoodKeeperStorage
    let openedDay: MealDay?
    var reviewedRange: FoodKeeperReviewedRange? = nil
    var matchLot: FoodKeeperMatchLot? = nil
    var saveRange: ((FoodKeeperReviewedRange) async throws -> Void)? = nil

    func recordedStart(productID: Int, condition: FoodKeeperCondition) -> MealDay? {
        if let reviewedRange, reviewedRange.productID == productID,
           reviewedRange.storage == storage, reviewedRange.condition == condition {
            return reviewedRange.start
        }
        return condition.startingEvent == .opened ? openedDay : nil
    }
}

struct FoodKeeperLookupView: View {
    var context: FoodKeeperLookupContext?
    @Environment(\.locale) private var locale
    private struct Query: Equatable, Sendable {
        let text: String
        let language: FoodKeeperLanguage
        let attempt: Int
    }
    private struct SearchResult: Sendable {
        let query: Query
        let reference: FoodKeeperReference
        let products: [FoodKeeperProduct]
        let suggestedTerms: [String]
        let matchChoices: [FoodKeeperMatchChoice]
    }
    @State private var result: SearchResult?
    @State private var failedQuery: Query?
    @State private var loadAttempt = 0
    @State private var search = ""
    @State private var savedProductID: Int?

    init(context: FoodKeeperLookupContext? = nil) {
        self.context = context
        // A range saved while browsing should leave the current navigation stack in place.
        _savedProductID = State(initialValue: context?.reviewedRange?.productID)
        _search = State(initialValue: context?.foodName ?? "")
    }

    private var language: FoodKeeperLanguage { locale.language.languageCode?.identifier == "es" ? .spanish : .english }

    var body: some View {
        if let savedProductID, context?.reviewedRange?.productID == savedProductID,
           let reference = PantryFoodKeeperSelection.reference,
           let product = reference.products.first(where: { $0.id == savedProductID }) {
            FoodKeeperDetail(reference: reference, product: product, language: language, context: context,
                             chooseAnother: { self.savedProductID = nil })
        } else {
            searchResults
        }
    }

    private var searchResults: some View {
        let query = Query(text: search, language: language, attempt: loadAttempt)
        return JournalList {
            if let result, result.query == query {
                if context == nil, search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    HistoryPanel(helpText("USDA FoodKeeper"),
                                 detail: helpText("These ranges describe storage quality under the stated conditions. Follow the package directions."),
                                 pose: .date, tint: DinnerTint.sage)
                }
                if let context, let lot = context.matchLot {
                    NavigationLink {
                        FoodKeeperMatchView(lot: lot, reference: result.reference, context: context, language: language,
                                            choices: result.matchChoices, initialText: search)
                    } label: {
                        WorkingRouteLabel(pantryText("Get help matching this label"), systemImage: "text.magnifyingglass")
                    }.accessibilityIdentifier("foodKeeper.assistance")
                }
                if result.products.isEmpty {
                    Text(helpText("No matching FoodKeeper entry. Try another food name or category."))
                        .font(.headline)
                    if !result.suggestedTerms.isEmpty {
                        Section {
                            ForEach(result.suggestedTerms, id: \.self) { term in
                                Button(term) { search = term }.frame(minHeight: 44)
                            }
                        } header: {
                            HistoryHeading(helpText("Search using one word"), symbol: "magnifyingglass")
                        }
                    }
                    Button(helpText("Clear search")) { search = "" }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("foodKeeper.clearSearch")
                }
                ForEach(result.products) { item in
                    NavigationLink {
                        FoodKeeperDetail(reference: result.reference, product: item, language: language, context: context)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: item.name(language)).font(.headline)
                            Text(verbatim: item.categoryName(language)).font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }.accessibilityIdentifier("foodKeeper.product." + String(item.id))
                }
            } else if failedQuery == query {
                Label(helpText("The offline storage reference could not be opened."), systemImage: "exclamationmark.circle")
                    .foregroundStyle(Theme.error)
                Button(tr("Try again")) { loadAttempt += 1 }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("foodKeeper.retry")
            } else {
                ProgressView(helpText("Opening storage reference…"))
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text(helpText("Search foods or categories")))
        .navigationTitle(helpText("Food storage guide"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: query) {
            guard result?.query != query else { return }
            let loaded = result?.reference
            do {
                let found = try await Task.detached(priority: .userInitiated) {
                    let reference = try loaded ?? FoodKeeperReference.bundled()
                    let products = reference.search(query.text, language: query.language)
                    let terms = products.isEmpty ? reference.suggestedTerms(for: query.text) : []
                    var offered = query.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : Array(products.prefix(8))
                    if offered.isEmpty {
                        for term in terms.prefix(4) {
                            for product in reference.search(term, language: query.language) where !offered.contains(where: { $0.id == product.id }) {
                                offered.append(product)
                                if offered.count == 8 { break }
                            }
                            if offered.count == 8 { break }
                        }
                    }
                    let choices = offered.map { FoodKeeperMatchChoice(id: $0.id, label: $0.name(query.language)) }
                    return SearchResult(query: query, reference: reference, products: products, suggestedTerms: terms, matchChoices: choices)
                }.value
                try Task.checkCancellation()
                result = found
                failedQuery = nil
            } catch {
                if !Task.isCancelled { failedQuery = query }
            }
        }
    }
}

struct FoodKeeperDetail: View {
    let reference: FoodKeeperReference
    let product: FoodKeeperProduct
    let language: FoodKeeperLanguage
    let context: FoodKeeperLookupContext?
    let chooseAnother: (() -> Void)?
    @State private var storage: FoodKeeperStorage
    @Environment(\.dynamicTypeSize) private var typeSize

    init(reference: FoodKeeperReference, product: FoodKeeperProduct, language: FoodKeeperLanguage, context: FoodKeeperLookupContext?,
         chooseAnother: (() -> Void)? = nil) {
        self.chooseAnother = chooseAnother
        self.reference = reference
        self.product = product; self.language = language; self.context = context
        _storage = State(initialValue: context?.storage ?? .refrigerator)
    }

    var body: some View {
        let conditions = FoodKeeperCondition.allCases.filter { $0.storage == storage }
        let missing = conditions.filter { product.rule(for: $0) == nil }
        JournalList {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: product.name(language)).marketJournalTitle(.title2)
                    Text(verbatim: product.categoryName(language)).font(.subheadline).foregroundStyle(Theme.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                if let chooseAnother {
                    Button(helpText("Choose a different guide entry"), action: chooseAnother)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("foodKeeper.chooseAnother")
                }
                if context != nil {
                    LabeledContent(helpText("Batch storage"), value: storage.title)
                } else if typeSize.isAccessibilitySize {
                    journalStackedMenu(helpText("Storage location"), value: storage.title, id: "foodKeeper.storage") {
                        storagePicker.pickerStyle(.inline)
                    }
                } else {
                    storagePicker.accessibilityIdentifier("foodKeeper.storage")
                }
            }
            ForEach(conditions, id: \.self) { condition in
                if let rule = product.rule(for: condition) {
                    Section {
                        if let guidance = rule.guidance(language) { Text(verbatim: guidance).font(.headline) }
                        if let note = rule.note(language) { Text(verbatim: note) }
                        if product.supportsDateWindow(for: condition) {
                            NavigationLink {
                                FoodKeeperDates(reference: reference, product: product, language: language, condition: condition,
                                    recordedDay: context?.recordedStart(productID: product.id, condition: condition), save: context?.saveRange)
                            } label: {
                                WorkingRouteLabel(helpText("Review a date range"), systemImage: "calendar")
                            }.accessibilityIdentifier("foodKeeper.review." + condition.rawValue)
                        }
                    } header: {
                        HistoryHeading(condition.title, symbol: "clock")
                    }
                }
            }
            if !missing.isEmpty {
                Section {
                    ForEach(missing, id: \.self) { condition in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(condition.title).font(.subheadline.weight(.semibold))
                            Text(helpText("No matching guidance for this storage condition."))
                                .font(.footnote).foregroundStyle(Theme.secondary)
                        }
                    }
                }
            }
            Section {
                Text(verbatim: "USDA FSIS · FoodKeeper v" + String(reference.version) + " · #" + String(product.id))
                    .font(.subheadline.weight(.semibold))
                Text(helpText("These ranges describe storage quality under the stated conditions. Follow the package directions."))
                    .font(.subheadline)
            } header: {
                HistoryHeading(helpText("Source"), symbol: "book")
            }
        }
        .navigationTitle(product.name(language))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var storagePicker: some View {
        Picker(helpText("Storage location"), selection: $storage) {
            ForEach(FoodKeeperStorage.allCases, id: \.self) { Text($0.title).tag($0) }
        }
    }
}

private struct FoodKeeperDates: View {
    let reference: FoodKeeperReference
    let save: ((FoodKeeperReviewedRange) async throws -> Void)?
    @State private var saving = false
    @State private var result: String?
    let product: FoodKeeperProduct
    let language: FoodKeeperLanguage
    let condition: FoodKeeperCondition
    let recordedDay: MealDay?
    @State private var date: Date
    @State private var confirmed = false
    @AccessibilityFocusState private var rangeFocused: Bool
    @AccessibilityFocusState private var resultFocused: Bool

    init(reference: FoodKeeperReference, product: FoodKeeperProduct, language: FoodKeeperLanguage, condition: FoodKeeperCondition,
         recordedDay: MealDay?, save: ((FoodKeeperReviewedRange) async throws -> Void)?) {
        self.reference = reference
        self.save = save
        self.product = product; self.language = language; self.condition = condition; self.recordedDay = recordedDay
        _date = State(initialValue: recordedDay?.date ?? Date())
    }

    private var zone: TimeZone {
        recordedDay.flatMap { TimeZone(identifier: $0.timeZoneIdentifier) } ?? .current
    }

    private var window: FoodKeeperReviewedRange? {
        guard let event = condition.startingEvent, let start = try? MealDay(date: date, timeZoneIdentifier: zone.identifier),
              let today = try? MealDay(date: Date(), timeZoneIdentifier: zone.identifier) else { return nil }
        return reference.reviewedRange(productID: product.id, condition: condition, storage: condition.storage, event: event,
                                      start: start, asOf: today, historyConfirmed: confirmed)
    }

    var body: some View {
        ScrollViewReader { reader in
            reviewForm
                .task(id: confirmed) {
                    guard confirmed, window != nil else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    reader.scrollTo("foodKeeper.range", anchor: .top)
                    await Task.yield()
                    if !Task.isCancelled { rangeFocused = true }
                }
                .task(id: result) {
                    guard result != nil else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    reader.scrollTo("foodKeeper.savedStatus", anchor: .center)
                    await Task.yield()
                    if !Task.isCancelled { resultFocused = true }
                }
        }
        .disabled(saving)
        .onChange(of: confirmed) { _, _ in result = nil }
        .navigationTitle(helpText("Review a date range"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var reviewForm: some View {
        WorkingForm {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: product.name(language)).marketJournalTitle(.title2)
                Text(condition.storage.title + " · " + condition.title).font(.subheadline).foregroundStyle(Theme.secondary)
                if let text = product.rule(for: condition)?.guidance(language) { Text(verbatim: text).font(.headline) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Section {
                if save != nil && recordedDay == nil {
                    Text(helpText("This batch has no recorded starting date for this condition. Choose the day you can confirm."))
                }
                DatePicker(condition.anchorTitle, selection: $date, in: ...Date(), displayedComponents: .date)
                    .environment(\.timeZone, zone)
                    .onChange(of: date) { _, _ in confirmed = false }
                Text(verbatim: zone.identifier).font(.footnote).foregroundStyle(Theme.secondary)
                Toggle(helpText("I confirmed the date, storage history and package directions."), isOn: $confirmed)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("foodKeeper.confirmStorage")
            }
            if let window {
                Section {
                    if window.latest.hasSameCivilDate(as: window.earliest) {
                        LabeledContent(helpText("Quality check date"), value: formatted(window.earliest))
                    } else {
                        LabeledContent(helpText("Range starts"), value: formatted(window.earliest))
                            .accessibilityIdentifier("foodKeeper.rangeStart")
                        LabeledContent(helpText("Range ends"), value: formatted(window.latest))
                            .accessibilityIdentifier("foodKeeper.rangeEnd")
                    }
                    Text(helpText("Use this range to plan a quality check. Food safety also depends on how the food was handled."))
                        .font(.subheadline)
                } header: {
                    HistoryHeading(helpText("Estimated quality range"), symbol: "calendar")
                        .id("foodKeeper.range")
                        .accessibilityFocused($rangeFocused)
                }
                if let save {
                    Section {
                        Text(helpText("Use soon will use the start of this range unless you have chosen a manual check date."))
                        Button(helpText("Save quality range for this batch")) {
                            guard !saving else { return }
                            result = nil
                            saving = true
                            Task {
                                defer { saving = false }
                                do {
                                    try await save(window)
                                    result = helpText("Quality range saved.")
                                } catch {
                                    result = helpText("Could not save this range. Check the current batch and try again.")
                                }
                            }
                        }
                        .buttonStyle(PrimaryAction())
                        .accessibilityIdentifier("foodKeeper.saveRange")
                        if saving { ProgressView() }
                        if let result {
                            Text(result).font(.body.weight(.medium))
                                .id("foodKeeper.savedStatus")
                                .accessibilityFocused($resultFocused)
                                .accessibilityIdentifier("foodKeeper.savedStatus")
                        }
                    }
                }
            }
        }
    }

    private func formatted(_ day: MealDay) -> String {
        guard let date = day.date else { return day.iso8601 }
        return date.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: zone))
    }
}

extension FoodKeeperStorage {
    var title: String {
        switch self {
        case .pantry: helpText("Pantry")
        case .refrigerator: helpText("Refrigerator")
        case .freezer: helpText("Freezer")
        }
    }
}

extension FoodKeeperCondition {
    var title: String {
        switch self {
        case .pantry, .refrigerated, .frozen: helpText("General storage guidance")
        case .pantryPurchased, .refrigeratedPurchased, .frozenPurchased: helpText("From purchase")
        case .pantryOpened, .refrigeratedOpened: helpText("After opening")
        case .refrigeratedThawed: helpText("After thawing")
        }
    }
    var anchorTitle: String {
        switch startingEvent {
        case .purchased: helpText("Purchase date")
        case .opened: helpText("Date opened")
        case .thawed: helpText("Date thawed")
        case nil: helpText("Starting date")
        }
    }
}
