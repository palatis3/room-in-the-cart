import SwiftUI
import CoreDomain

/// A draft belongs to one offer and one pickup. Display rounding is never used to
/// reconstruct saved monetary or quantity evidence.
private struct PickupOfferDraft: Equatable {
    var lineID: UUID?
    var replacement = ""
    var required = ""
    var remaining = ""
    var priceKind = "exact"
    var price = ""
    var upper = ""
    var reason = ""
    var ceiling = ""
    var deadline = Date()
    var zone = TimeZone.current.identifier
    var fallback = ""
    var preference = ""
    var response = ""

    init(original: PickupOffer?) {
        guard let original else { return }
        lineID = original.lineID; replacement = original.replacement
        required = original.required.amount.description; remaining = original.remainingOriginal.amount.description
        switch original.price {
        case let .exact(value): price = Self.moneyLiteral(value)
        case let .bounded(lower, upper, reason):
            priceKind = "bounded"; price = Self.moneyLiteral(lower); self.upper = Self.moneyLiteral(upper); self.reason = reason
        case let .unknown(reason): priceKind = "unknown"; self.reason = reason
        }
        ceiling = original.ceiling.map(Self.moneyLiteral) ?? ""
        deadline = original.deadline.cutoff; zone = original.deadline.timeZoneID
        fallback = original.fallback; preference = original.householdPreference; response = original.retailerResponse
    }
    static func moneyLiteral(_ money: Money) -> String {
        let cents = money.minorUnits
        return "\(cents / 100).\(String(format: "%02lld", cents % 100))"
    }
    private func quantity(_ text: String, unit: UnitOfMeasure, original: Quantity?) throws -> Quantity {
        if let original, text == original.amount.description { return original }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = cleaned.split(separator: "/", omittingEmptySubsequences: false)
        if parts.count == 2, let numerator = Int64(parts[0]), let denominator = Int64(parts[1]) {
            return Quantity(amount: try Rational(numerator, denominator), unit: unit, originalLiteral: text)
        }
        guard let value = try ComparisonModel.quantity(cleaned, unit) else { throw DomainError.invalidNumber }
        return value
    }
    func offer(id: UUID, journey: PickupJourney, original: PickupOffer?) throws -> PickupOffer {
        let availableLines = original == nil ? journey.retailerOrderLines : journey.pickup?.orderLines ?? []
        guard let line = availableLines.first(where: { $0.id == lineID }) else { throw PickupError.unknownOrderLine }
        let evidence: CostEvidence
        switch priceKind {
        case "bounded":
            guard let lower = try ComparisonModel.money(price, currency: journey.currency), let upper = try ComparisonModel.money(upper, currency: journey.currency) else { throw DomainError.invalidNumber }
            evidence = .bounded(lower: lower, upper: upper, reason: reason)
        case "unknown": evidence = .unknown(reason: reason)
        default:
            if let value = try ComparisonModel.money(price, currency: journey.currency) { evidence = .exact(value) }
            else { evidence = .unknown(reason: pTr("Offered price is not confirmed.")) }
        }
        return PickupOffer(id: id, lineID: line.id, replacement: replacement,
            required: try quantity(required, unit: original?.required.unit ?? line.ordered.unit, original: original?.required),
            remainingOriginal: try quantity(remaining, unit: original?.remainingOriginal.unit ?? line.ordered.unit, original: original?.remainingOriginal),
            price: evidence, ceiling: try ComparisonModel.money(ceiling, currency: journey.currency),
            deadline: try RetailerDeadline(cutoff: deadline, timeZoneID: zone), fallback: fallback,
            householdPreference: preference, retailerResponse: response)
    }
}

/// Price and quantity names stay visible while the shopper checks a replacement.
struct PickupOfferField: View {
    let title: String
    @Binding var text: String
    let focused: FocusState<String?>.Binding
    let identifier: String
    var keyboard: UIKeyboardType = .default

    var body: some View {
        WorkingField(title, onTitleTap: { focused.wrappedValue = identifier }) {
            TextField("", text: $text)
                .textFieldStyle(WorkingInputStyle())
                .keyboardType(keyboard)
                .focused(focused, equals: identifier)
                .submitLabel(.done)
                .onSubmit { focused.wrappedValue = nil }
                .accessibilityIdentifier(identifier)
        }
    }
}

struct PickupOfferEditorView: View {
    @ObservedObject var model: PickupModel
    let journey: PickupJourney
    let original: PickupOffer?
    let authorize: (@MainActor () -> Bool)?
    @State private var offerID: UUID
    @State private var draft: PickupOfferDraft
    @State private var forecast: PickupOfferForecastDraft
    @State private var reviewed: PickupOffer?
    @State private var approved = false
    @State private var formError: String?
    @FocusState private var focused: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    init(model: PickupModel, journey: PickupJourney, original: PickupOffer? = nil, authorize: (@MainActor () -> Bool)? = nil) {
        self.authorize = authorize
        self.model = model; self.journey = journey; self.original = original
        _offerID = State(initialValue: original?.id ?? UUID())
        _draft = State(initialValue: PickupOfferDraft(original: original))
        _forecast = State(initialValue: PickupOfferForecastDraft(original: original, journey: journey))
    }
    private var scopeMatches: Bool { model.journey?.id == journey.id && authorize?() != false }
    var body: some View {
        WorkingForm {
            PickupSaveStatus(model: model)
            if !scopeMatches {
                Text(pTr("Reopen this pickup and review the saved offer before changing it."))
            } else if let reviewed {
                Section(pTr("Review this saved offer change")) {
                    Text(pTr(original == nil ? "This creates a separate store-offer record." : "This updates only the selected saved offer."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    PickupOfferSummary(offer: reviewed, journey: journey)
                    PickupOfferFacts(offer: reviewed, journey: journey)
                    Toggle(pTr("I reviewed this offer evidence and the separate retailer response."), isOn: $approved)
                        .accessibilityIdentifier("pickup.offer.approve")
                    Button(pTr("Save offer for review")) { Task {
                        if await model.saveReviewedOffer(reviewed, journeyID: journey.id, original: original, authorize: authorize) { dismiss() }
                    } }
                    .buttonStyle(PrimaryAction())
                    .accessibilityIdentifier("pickup.offer.save")
                    .disabled(!approved || model.saving || model.hasPendingSave)
                    Button(pTr("Return to offer draft")) { self.reviewed = nil; approved = false }
                        .frame(minHeight: 44)
                }
            } else {
                if original != nil {
                    replacementField
                    retailerResponseFields
                }
                draftFields
                if original == nil {
                    retailerResponseFields
                    reviewChangesButton.buttonStyle(PrimaryAction())
                }
            }
            if let formError { Text(formError).foregroundStyle(Theme.error).accessibilityIdentifier("pickup.offer.error") }
        }
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneAction(visible: focused != nil, title: pTr("Done"),
                            identifier: focused == "zone" ? "pickup.offer.zoneDone" : "pickup.offer.keyboardDone") { focused = nil }
        .navigationTitle(pTr(original == nil ? "New store offer" : "Review or edit saved offer"))
        .toolbar {
            if original != nil, scopeMatches, reviewed == nil {
                ToolbarItem(placement: .confirmationAction) { reviewChangesButton }
            }
            ToolbarItem(placement: .cancellationAction) {
                Button(pTr("Cancel")) { dismiss() }.accessibilityIdentifier("pickup.offer.cancel")
            }
        }
        .onChange(of: draft) { old, new in
            reviewed = nil; approved = false; formError = nil
            if old.replacement != new.replacement || old.required != new.required || old.remaining != new.remaining || old.lineID != new.lineID {
                forecast.decisions.removeAll(); forecast.exclusionsConfirmed.removeAll()
            }
        }
        .onChange(of: forecast) { old, new in
            reviewed = nil; approved = false; formError = nil
            if old.usable != new.usable || old.usableUnit != new.usableUnit {
                forecast.decisions.removeAll(); forecast.exclusionsConfirmed.removeAll()
            }
        }
        .onChange(of: draft.lineID) { _, _ in
            forecast.included.removeAll()
            if forecast.usable.isEmpty, let line = journey.pickup?.orderLines.first(where: { $0.id == draft.lineID }) { forecast.usableUnit = line.ordered.unit }
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { approved = false } }
    }
    @ViewBuilder private var draftFields: some View {
        Section {
            Picker(pTr("Original line"), selection: $draft.lineID) {
                Text(pTr("Choose a line")).tag(UUID?.none)
                ForEach(original == nil ? journey.retailerOrderLines : journey.pickup?.orderLines ?? []) { Text($0.name).tag(Optional($0.id)) }
            }.accessibilityIdentifier("pickup.offer.line").disabled(original != nil)
            let line = journey.pickup?.orderLines.first(where: { $0.id == draft.lineID })
            if let line {
                PickupAmountRow(pTr("Original order quantity"), pQuantity(line.ordered))
            }
            if original == nil { replacementField }
            amountField(pTr("Required usable amount"), text: $draft.required,
                        unit: original?.required.unit ?? line?.ordered.unit, identifier: "pickup.offer.required")
            amountField(pTr("Original amount still expected"), text: $draft.remaining,
                        unit: original?.remainingOriginal.unit ?? line?.ordered.unit, identifier: "pickup.offer.remaining")
        } header: {
            Text(pTr("Store offer"))
        } footer: {
            Text(pTr("Use original units. Exact fractions such as 1/3 are accepted; no unit conversion is assumed."))
        }
        Section(pTr("Offered price")) {
            Picker(pTr("Price evidence"), selection: $draft.priceKind) {
                Text(pTr("Exact price")).tag("exact")
                Text(pTr("Bounded price")).tag("bounded")
                Text(pTr("Unknown price")).tag("unknown")
            }.accessibilityIdentifier("pickup.offer.price.kind")
            if draft.priceKind != "unknown" {
                let bounded = draft.priceKind == "bounded"
                let key = bounded ? "Lower offered price (%@)" : "Offered price (%@)"
                PickupOfferField(title: String(format: pTr(key), journey.currency.rawValue), text: $draft.price,
                                 focused: $focused, identifier: bounded ? "pickup.offer.price.lower" : "pickup.offer.price",
                                 keyboard: .decimalPad)
            }
            if draft.priceKind == "bounded" {
                PickupOfferField(title: String(format: pTr("Upper offered price (%@)"), journey.currency.rawValue),
                                 text: $draft.upper, focused: $focused, identifier: "pickup.offer.price.upper", keyboard: .decimalPad)
            }
            if draft.priceKind != "exact" {
                PickupOfferField(title: pTr("Why the offered price is unresolved"), text: $draft.reason,
                                 focused: $focused, identifier: "pickup.offer.price.reason")
            }
            PickupOfferField(title: pTr("Reviewed offer-specific maximum price"), text: $draft.ceiling,
                             focused: $focused, identifier: "pickup.offer.ceiling", keyboard: .decimalPad)
            Text(pTr("A line ceiling does not establish that the whole checkout fits. Review combined charges separately."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
        PickupOfferForecastEditor(draft: $forecast, journey: journey, lineID: draft.lineID,
                                  offerID: offerID, replacement: draft.replacement, focused: $focused)
    }

    private var replacementField: some View {
        PickupOfferField(title: pTr("Replacement and offered pack"), text: $draft.replacement,
                         focused: $focused, identifier: "pickup.offer.replacement")
    }

    private func amountField(_ title: String, text: Binding<String>, unit: UnitOfMeasure?, identifier: String) -> some View {
        let label = unit.map { title + " · " + pTr($0.rawValue) } ?? title
        return PickupOfferField(title: label, text: text, focused: $focused, identifier: identifier, keyboard: .numbersAndPunctuation)
    }

    private var reviewChangesButton: some View {
        Button(pTr("Review offer changes")) { review() }
            .accessibilityIdentifier("pickup.offer.review").frame(minHeight: 44)
            .disabled(model.saving || model.hasPendingSave)
    }

    private var retailerResponseFields: some View {
        Section(pTr("Retailer response")) {
            DatePicker(pTr("Retailer response cutoff"), selection: $draft.deadline)
                .environment(\.timeZone, TimeZone(identifier: draft.zone) ?? .current)
                .accessibilityIdentifier("pickup.offer.cutoff")
            WorkingField(pTr("Time zone"), onTitleTap: { focused = "zone" }) {
                TextField("", text: $draft.zone)
                    .textFieldStyle(WorkingInputStyle())
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focused, equals: "zone").submitLabel(.done).onSubmit { focused = nil }
            }
            PickupOfferField(title: pTr("Fallback if short"), text: $draft.fallback,
                             focused: $focused, identifier: "pickup.offer.fallback")
            PickupOfferField(title: pTr("Household preference (not retailer acceptance)"), text: $draft.preference,
                             focused: $focused, identifier: "pickup.offer.preference")
            PickupOfferField(title: pTr("Retailer response (leave blank if pending)"), text: $draft.response,
                             focused: $focused, identifier: "pickup.offer.response")
            Text(pTr("Saving or copying an offer does not confirm retailer acceptance, received food, or usable meal portions."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
    }
    private func review() {
        focused = nil
        do {
            var offer = try draft.offer(id: offerID, journey: journey, original: original)
            guard let line = journey.pickup?.orderLines.first(where: { $0.id == offer.lineID }) else { throw PickupError.unknownOrderLine }
            try PickupOfferReview.validate(offer, ordered: line.ordered)
            if forecast.enabled {
                offer.evaluation = try PickupOfferEvaluation.review(offer: offer, inputs: forecast.inputs(offer: offer, journey: journey), journey: journey, at: Date())
            }
            reviewed = offer; approved = false; formError = nil
        } catch { formError = pTr("Check the offer amounts, original remaining quantity, price, and retailer deadline. Nothing was changed.") }
    }
}

struct PickupOfferSummary: View {
    let offer: PickupOffer
    let journey: PickupJourney

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: offer.replacement).marketJournalTitle(.title2)
            if let line = journey.pickup?.orderLines.first(where: { $0.id == offer.lineID }) {
                Text("\(pTr("Original line")): \(line.name)").font(.subheadline).foregroundStyle(Theme.secondary)
            }
            TimelineView(.explicit([Date(), offer.deadline.cutoff].sorted())) { context in
                if offer.awaitingRetailerResponse,
                   journey.unobservedRetailerLines(at: context.date).contains(where: { $0.id == offer.lineID }) {
                    let expired = (try? offer.deadline.status(at: context.date)) == .awaitPickup
                    Text(pTr(expired ? "Await pickup · fill still unknown" : "Decision pending before cutoff"))
                        .font(.headline)
                }
            }
            Label {
                Text("\(pTr("Cutoff")) · \(pickupOfferCutoffText(offer)) · \(offer.deadline.timeZoneID)")
                    .monospacedDigit()
            } icon: {
                Image(systemName: "clock").foregroundStyle(Theme.action).accessibilityHidden(true)
            }
            .font(.subheadline.weight(.medium))
            Text("\(pTr("Retailer response")): \(offer.awaitingRetailerResponse ? pTr("Pending") : offer.retailerResponse)")
            Text("\(pTr("Household preference")): \(offer.householdPreference.isEmpty ? pTr("Unresolved") : offer.householdPreference)")
                .font(.subheadline).foregroundStyle(Theme.secondary)
            Divider()
            PickupAmountRow(pTr("Required usable"), pQuantity(offer.required))
            PickupAmountRow(pTr("Original amount still expected"), pQuantity(offer.remainingOriginal))
            PickupAmountRow(pTr("Offered price"), pickupOfferPriceText(offer.price))
            PickupAmountRow(pTr("Maximum price"), offer.ceiling.map(pMoney) ?? pTr("Unresolved"))
            Text(pickupOfferAssessmentText(offer)).font(.headline).accessibilityIdentifier("pickup.offer.assessment")
            Text(pTr("A line ceiling does not establish that the whole checkout fits. Review combined charges separately."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            Text("\(pTr("If short")): \(pickupOfferFallbackText(offer))")
        }
        .fixedSize(horizontal: false, vertical: true)
        .shopPaper()
    }
}

struct PickupOfferFacts: View {
    let offer: PickupOffer
    let journey: PickupJourney

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PickupOfferForecastResults(offer: offer, journey: journey)
            Divider()
            let needs = journey.needs.filter { $0.orderLineID == offer.lineID }
            Text(pTr("Linked meal needs to review")).marketJournalTitle(.title3)
            if needs.isEmpty { Text(pTr("No linked meal needs are saved for this line. Meal suitability remains unresolved.")) }
            ForEach(needs) { need in
                PickupAmountRow(need.name, pQuantity(need.amount))
                if need.priority == .protected { Text(pTr("Protected")).font(.headline) }
                if let detail = journey.needDetails.first(where: { $0.id == need.id }) {
                    Text(detail.mealName)
                    if !detail.exclusions.isEmpty { Text("\(pTr("Keep these exclusions")): \(detail.exclusions.joined(separator: ", "))") }
                }
            }
            Text(pTr("Saving or copying an offer does not confirm retailer acceptance, received food, or usable meal portions."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
    }
}

func pickupOfferPriceText(_ price: CostEvidence) -> String {
    switch price {
    case let .exact(value): return pMoney(value)
    case let .bounded(lower, upper, reason): return "\(pMoney(lower)) – \(pMoney(upper)) · \(reason)"
    case let .unknown(reason): return "\(pTr("Unresolved")) · \(reason)"
    }
}
func pickupOfferAssessmentText(_ offer: PickupOffer) -> String {
    guard let assessment = try? PickupOfferReview.assess(price: offer.price, ceiling: offer.ceiling) else { return pTr("Price evidence is invalid. Reopen and review this offer.") }
    switch assessment {
    case .within: return pTr("Offered price is within this offer-specific ceiling.")
    case .over: return pTr("Offered price exceeds this offer-specific ceiling.")
    case .conditional: return pTr("The offered price range crosses this ceiling. The result is conditional.")
    case .unknown: return pTr("Offered price is unresolved; this ceiling cannot be checked.")
    case .noCeiling: return pTr("No offer-specific ceiling is saved; affordability remains unresolved.")
    }
}
func pickupOfferCutoffText(_ offer: PickupOffer) -> String {
    let formatter = DateFormatter(); formatter.dateStyle = .medium; formatter.timeStyle = .short
    formatter.timeZone = TimeZone(identifier: offer.deadline.timeZoneID)
    return formatter.string(from: offer.deadline.cutoff)
}
private func pickupOfferFallbackText(_ offer: PickupOffer) -> String {
    offer.fallback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? pTr("Not provided") : offer.fallback
}

/// Deliberately excludes private meal names, exclusions, household preferences,
/// whole-checkout caps, and funds. Copy is not a retailer response or fill event.
func pickupOfferRetailerNote(_ offer: PickupOffer) -> String {
    let maximum = offer.evaluation.map { $0.effectiveNoteCeiling } ?? offer.ceiling
    return "\(offer.replacement)\n\(pTr("Required usable")): \(pQuantity(offer.required))\n\(pTr("Maximum price")): \(maximum.map(pMoney) ?? pTr("Unresolved"))\n\(pTr("Cutoff")): \(pickupOfferCutoffText(offer)) · \(offer.deadline.timeZoneID)\n\(pTr("If short")): \(pickupOfferFallbackText(offer))"
}
