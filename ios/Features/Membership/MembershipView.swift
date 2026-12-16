import SwiftUI
import StoreKit
import UIKit
import CoreDomain

func mtr(_ key: String) -> String { String(localized: String.LocalizationValue(key), table: "Membership") }

struct MembershipPage<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) { content }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity)
        }
        .workingSurface()
        .tint(Theme.action)
    }
}

struct MembershipHeading: View {
    let title: String
    let symbol: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let heading = Text(title)
            .marketJournalTitle(.title2)
            .fixedSize(horizontal: false, vertical: true)
        Group {
            if typeSize.isAccessibilitySize {
                heading
            } else {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: symbol)
                        .font(.headline)
                        .foregroundStyle(Theme.action)
                        .frame(width: 40, height: 40)
                        .background(DinnerTint.lavender, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .accessibilityHidden(true)
                    heading
                }
            }
        }
        .foregroundStyle(Theme.ink)
        .accessibilityAddTraits(.isHeader)
    }
}

struct MembershipPlanPanel<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 9) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .membershipCard(padding: typeSize.isAccessibilitySize ? 12 : 16)
    }
}

struct MembershipFreeTools: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(mtr("Included with Free")).marketJournalTitle(.title3)
                .accessibilityIdentifier("membership.freeInclusions")
            benefit(mtr("Send a copy of a list with at least one grocery. Later edits stay private."), symbol: "square.and.arrow.up")
            benefit(mtr("Plan dinners by hand, save three favorites and compare two store quotes you enter."), symbol: "fork.knife")
            benefit(mtr("You can keep and export your own records."), symbol: "doc.text")
        }
        .dinnerPaper(DinnerTint.sage)
    }

    private func benefit(_ title: String, symbol: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: symbol).foregroundStyle(Theme.action)
                    .frame(width: 20).accessibilityHidden(true)
            }
            Text(verbatim: title).fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
    }
}

@MainActor private var pantryPrivacyNote: some View {
    Label {
        Text(mtr("Your pantry stays private when you join. You choose which groceries to share."))
    } icon: {
        Image(systemName: "lock").accessibilityHidden(true)
    }
    .font(.subheadline).foregroundStyle(Theme.secondary)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("membership.pantryPrivacy")
}

struct MembershipAccessNotes: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(mtr("The payer can assign both planning seats to other adults. Shop and budget access require separate permission."))
                .accessibilityIdentifier("membership.seatAccess")
            pantryPrivacyNote
        }
        .font(.subheadline)
        .foregroundStyle(Theme.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct MembershipSampleLink: View {
    var household: HouseholdModel?

    var body: some View {
        NavigationLink {
            MembershipDinnerSampleView(household: household)
        } label: { MembershipSampleLabel(standalone: household == nil) }
        .accessibilityIdentifier("membership.sample")
    }
}

struct MembershipSampleLabel: View {
    // Forms supply their own disclosure indicator. Only use a second chevron
    // when this sits on the free-standing membership page.
    var standalone = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if standalone {
            sample.dinnerPaper(DinnerTint.honey)
                .contentShape(Rectangle())
        } else {
            sample
        }
    }

    private var sample: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(mtr("Try a sample dinner"))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                Text(mtr("Tacos or tortilla soup?")).marketJournalTitle(.title2).foregroundStyle(Theme.ink)
                Text(mtr("See what changes on the grocery list.")).font(.subheadline).foregroundStyle(Theme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            if standalone && !typeSize.isAccessibilitySize {
                DinnerPear(.cook, size: typeSize >= .xxLarge ? 48 : 68)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(Theme.action)
                    .accessibilityHidden(true)
            }
        }
        .multilineTextAlignment(.leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct MembershipDinnerSampleView: View {
    let household: HouseholdModel?
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var soup = false
    @State private var currency = Currency.groceryDefault()
    var body: some View {
        WorkingForm {
            Section {
                Text(mtr("Sample basket for two. Four tortillas are on hand. Keep one for each of tomorrow’s two lunches."))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Picker(mtr("Sample grocery currency"), selection: $currency) {
                    ForEach(Currency.allCases, id: \.self) { Text(verbatim: $0.rawValue).tag($0) }
                }
            } header: {
                Text(mtr("Example groceries")).marketJournalTitle(.title3)
            } footer: {
                Text(mtr("Try either dinner with fictional groceries and prices. Changing the example currency affects this basket only."))
            }
            Section {
                if typeSize.isAccessibilitySize { dinnerChoices }
                else { dinnerPicker.pickerStyle(.segmented) }
                if let options = try? DinnerBasketSample.compare(currency: currency) {
                    let basket = soup ? options.soup : options.tacos
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 8) {
                            MembershipSampleAmount(mtr("Known grocery subtotal"), value: moneyText(basket.result.checkout.total.lowerBound))
                                .font(Theme.editorialFont(.title3)).monospacedDigit()
                                .accessibilityIdentifier("membership.sample.subtotal")
                            MembershipSampleAmount(mtr("Beans"), value: mtr("Price missing"))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                                .accessibilityIdentifier("membership.sample.unpriced")
                        }
                        if !typeSize.isAccessibilitySize {
                            DinnerPear(.math, size: 56, acknowledgement: soup ? 1 : 0)
                        }
                    }
                    .foregroundStyle(Theme.ink)
                    .dinnerPaper(DinnerTint.sage)
                    .listRowInsets(EdgeInsets())
                    groceryBreakdown(basket)
                    if let difference = try? options.tacos.result.checkout.total.lowerBound.subtracting(options.soup.result.checkout.total.lowerBound) {
                        Text(String(format: mtr("The soup basket costs %@ less for the priced items. Both baskets still need a price for beans."), moneyText(difference)))
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text(mtr("The sample could not be calculated."))
                }
                Text(mtr("Household Annual includes up to two named adult planners."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
                    .accessibilityIdentifier("membership.sample.annualTerms")
            }
            sampleExamples
            if let household {
                HouseholdDiscoveryLink(household: household, accessibilityID: "membership.sample.membership", origin: .example)
            }
        }
        .navigationTitle(mtr("Dinner comparison example"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func groceryBreakdown(_ basket: DinnerBasketSample.Basket) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(soup ? mtr("Soup uses four tortillas and a carton of broth.") : mtr("Tacos use eight tortillas."))
                .font(.headline)
            if let needed = basket.result.packs.first?.result?.amountToBuy {
                MembershipSampleAmount(mtr("Tortillas still needed for dinner"), value: comparisonAmountText(needed))
                    .foregroundStyle(Theme.secondary)
            }
            Divider()
            MembershipSampleAmount(mtr("Tortilla packs of four"),
                                   value: String(format: mtr("%lld × %@"), basket.tortillaPacks, moneyText(basket.tortillaPackPrice)))
            if let price = basket.brothPrice {
                MembershipSampleAmount(mtr("One carton of broth"), value: moneyText(price))
            }
        }
        .monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
    }

    private var sampleExamples: some View {
        Section {
            NavigationLink {
                MembershipWeekSample(currency: currency)
            } label: {
                HistoryRouteLabel(mtr("Change a sample week"),
                                  detail: mtr("See how many rice packs you need for fewer dinners."), symbol: "calendar")
            }
            .accessibilityIdentifier("membership.sample.changeWeek")
            NavigationLink {
                WholePackTripExample(currency: currency)
            } label: {
                HistoryRouteLabel(dinnerText("First shop with a whole bottle"),
                                  detail: mtr("Check how oil at home changes the subtotal."), symbol: "drop", tint: DinnerTint.honey)
            }
            .accessibilityIdentifier("membership.sample.firstTrip")
            NavigationLink {
                WorkingForm {
                    HistoryPanel(dinnerText("Fictional sample prices"),
                                 detail: mtr("See if the savings cover the extra trip."), pose: .math)
                    GrocerySplitPreview(sample: currency).id(currency)
                        .textFieldStyle(.roundedBorder)
                }
                .scrollDismissesKeyboard(.interactively)
                .navigationTitle(dinnerText("Compare a chosen two-store split"))
                .navigationBarTitleDisplayMode(.inline)
            } label: {
                HistoryRouteLabel(dinnerText("Compare a chosen two-store split"),
                                  detail: mtr("See if the savings cover the extra trip."), symbol: "storefront", tint: DinnerTint.sage)
            }
        } header: {
            HistoryHeading(mtr("More examples"), symbol: "book")
        }
    }

    private var dinnerPicker: some View {
        Picker(mtr("Dinner"), selection: $soup) {
            Text(mtr("Tacos")).tag(false)
            Text(mtr("Tortilla soup")).tag(true)
        }
        .accessibilityIdentifier("membership.sample.dinners")
    }

    private var dinnerChoices: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(mtr("Dinner")).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondary)
                .padding(.bottom, 4)
                .accessibilityHidden(true)
            dinnerChoice(mtr("Tacos"), selectsSoup: false)
            Divider()
            dinnerChoice(mtr("Tortilla soup"), selectsSoup: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(mtr("Dinner"))
        .accessibilityIdentifier("membership.sample.dinners")
    }

    private func dinnerChoice(_ title: String, selectsSoup: Bool) -> some View {
        let selected = soup == selectsSoup
        return Button { soup = selectsSoup } label: {
            HStack(spacing: 12) {
                Text(verbatim: title).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "checkmark").foregroundStyle(Theme.action)
                    .opacity(selected ? 1 : 0).accessibilityHidden(true)
            }
            .foregroundStyle(Theme.ink)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct MembershipSampleAmount: View {
    let label: String
    let value: String

    init(_ label: String, value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).fixedSize()
                Spacer(minLength: 12)
                Text(value).fixedSize()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                Text(value)
            }.fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}

struct MembershipLegalLinks: View {
    let configuration: MembershipConfiguration
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let terms = configuration.termsURL {
                policy(mtr("Terms of Use"), destination: terms)
            }
            if let privacy = configuration.privacyURL {
                policy(mtr("Privacy Policy"), destination: privacy)
            }
            if configuration.termsURL == nil || configuration.privacyURL == nil {
                NavigationLink {
                    HelpPrivacyView()
                } label: {
                    Label(helpText("Privacy on this iPhone"), systemImage: "lock")
                        .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
                }.accessibilityIdentifier("membership.offlinePrivacy")
            }
        }
    }

    private func policy(_ title: String, destination: URL) -> some View {
        Link(destination: destination) {
            HStack(spacing: 6) {
                Text(verbatim: title).fixedSize(horizontal: false, vertical: true)
                if !typeSize.isAccessibilitySize {
                    Image(systemName: "arrow.up.right").font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
    }
}

struct MembershipView: View {
    @ObservedObject var model: MembershipModel
    @ObservedObject var household: HouseholdModel
    let origin: MembershipOrigin
    let onContinuePlanning: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showingManage = false
    @State private var retryingDelivery = false
    @State private var review: MembershipModel.SeatChange?
    @State private var closingSeatReview = false
    @State private var restoreResult: MembershipModel.Notice?
    @State private var showRestoreResult = false
    @State private var showSeatResult = false
    @AccessibilityFocusState private var seatResultFocused: Bool

    private var isPurchaserContext: Bool { model.showsPurchaserControls }

    var body: some View {
        ScrollViewReader { scroll in
            page
                .onChange(of: showRestoreResult) { _, ready in
                    guard ready else { return }
                    showRestoreResult = false
                    if currentRestoreMessage != nil {
                        scroll.scrollTo("membership.restoreResult", anchor: .center)
                    }
                }
                .onChange(of: showSeatResult && !closingSeatReview) { _, ready in
                    guard ready else { return }
                    showSeatResult = false
                    guard isPurchaserContext, !model.isStopped, seatUpdateMessage != nil else { return }
                    // Wait for both dismissal and verification. Focusing the actual
                    // result lets VoiceOver read it once, with retry immediately next.
                    scroll.scrollTo("membership.seatResult", anchor: .center)
                    seatResultFocused = true
                }
        }
    }

    private var page: some View {
        MembershipPage {
            if let context = model.context {
                BrandScopeLabel(context.householdName, systemImage: "house")
                    .accessibilityLabel(String(format: mtr("Selected household: %@"), context.householdName))
                    .privacySensitive()
            }
            TimelineView(.periodic(from: .now, by: 15)) { _ in
                VStack(alignment: .leading, spacing: 18) {
                    if !model.presentsAnnualOffer || model.state.snapshot?.status != .free {
                        currentAccess
                    }
                    operationUpdates
                    if model.presentsAnnualOffer { annualOffer }
                    if isPurchaserContext {
                        seatUpdate
                        if model.canManageSeats, !recheckingSeats, let snapshot = model.state.snapshot {
                            seatRoster(snapshot)
                        }
                    }
                    MembershipPlanPanel {
                        if let message = currentRestoreMessage {
                            Text(messageText(message))
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier(message.id)
                                .id("membership.restoreResult")
                        }
                        if isPurchaserContext {
                            Button(mtr("Restore Purchases")) { Task { await restoreAccess() } }
                                .disabled(model.isBusy).accessibilityIdentifier("membership.restore")
                            Divider()
                            Button(mtr("Manage Subscription")) { showingManage = true }
                                .accessibilityIdentifier("membership.manage")
                        } else {
                            Button(mtr("Refresh my planning access")) { Task { await restoreAccess() } }
                                .disabled(model.isBusy || model.isVerifyingMembership)
                                .accessibilityIdentifier("membership.seat.refresh")
                        }
                        Divider()
                        MembershipLegalLinks(configuration: model.configuration)
                    }
                    if isPurchaserContext, model.renewalContactUse == .existingPurchase,
                       model.renewalContact?.scope == .bound || model.renewalContactFailed {
                        renewalNoticeSection.membershipCard()
                    }
                    if !model.hasPaidAccess && !model.canManageSeats {
                        if model.presentsAnnualOffer && origin != .example { MembershipSampleLink().buttonStyle(DinnerPress()) }
                        MembershipFreeTools()
                    }
                    HouseholdToolsGuide()
                    householdRoles
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { returnButton.membershipExit() }
        .buttonStyle(MembershipTextButton())
        .navigationTitle(mtr("Membership"))
        .navigationBarTitleDisplayMode(.inline)
        .manageSubscriptionsSheet(isPresented: $showingManage)
        .onChange(of: isPurchaserContext) { _, purchaser in
            if !purchaser { showingManage = false; review = nil }
        }
        .onChange(of: showingManage) { _, showing in
            if !showing {
                Task {
                    await model.refresh()
                    await model.refreshRenewalContact()
                }
            }
        }
        .onChange(of: model.statusMessages) { before, after in
            if !model.isStopped, let message = after.first(where: { !before.contains($0) }) {
                UIAccessibility.post(notification: .announcement, argument: messageText(message))
            }
        }
        .sheet(item: $review, onDismiss: { closingSeatReview = false }) { change in
            NavigationStack { seatReview(change) }.presentationDetents([.large])
        }
        .task { await model.start() }
        .task(id: model.renewalContactUse) { await model.refreshRenewalContact() }
    }

    @ViewBuilder private var annualOffer: some View {
        let offer = model.displayedAnnualOffer
        let canQuote = offer?.canQuoteNewSubscription(contact: model.renewalContactFailed ? nil : model.renewalContact,
                                                       verifiedSandbox: model.verifiedSandboxRenewal) == true
        MembershipHeading(title: (canQuote ? offer?.displayName : nil) ?? mtr("Household Annual"), symbol: "person.2")
        if let offer, canQuote {
            VStack(alignment: .leading, spacing: 9) {
                annualPrice(offer)
                Divider()
                Text(mtr("Annual plan for up to two named adult planners"))
                    .font(.headline)
                    .accessibilityIdentifier("membership.annualSeats")
                if case let .tool(tool) = origin {
                    Text(verbatim: tool.summary)
                } else {
                    Text(mtr("Save a dinner rotation and review the groceries it adds."))
                }
                Text(mtr("Planners suggest meals. Only the assigned shopper approves grocery changes."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                    .accessibilityIdentifier("membership.dinnerApproval")
            }
            .fixedSize(horizontal: false, vertical: true)
            .dinnerPaper(DinnerTint.lavender)
            Text(mtr("The payer can assign both planning seats to other adults. Shop and budget access require separate permission."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
                .accessibilityIdentifier("membership.seatAccess")
            MembershipPlanPanel {
                if let context = model.context {
                    Text(String(format: mtr("Room in the Cart account: %@"), context.purchaserName))
                        .font(.headline).privacySensitive()
                }
                Text(mtr("Apple charges your Apple Account when you confirm."))
                Text(String(format: mtr("Renews automatically at %@ per year until canceled. Apple may charge in the 24 hours before renewal. Manage or cancel in Apple subscriptions."), offer.displayPrice))
                    .foregroundStyle(Theme.secondary)
                    .accessibilityIdentifier("membership.renewalTerms")
            }
            .font(.subheadline)
            if model.renewalContactUse == .checkout { renewalNoticeSection }
            Button(String(format: mtr("Subscribe for %@ per year"), offer.displayPrice)) {
                guard model.presentsAnnualOffer else { return }
                Task { await model.purchase(fromPresentedOffer: true) }
            }
            .buttonStyle(PrimaryAction()).disabled(!model.canPurchase)
            .accessibilityIdentifier("membership.subscribe")
            pantryPrivacyNote
        } else if let offer {
            if offer.storefrontCountryCode == "MEX" {
                renewalNoticeSection.membershipCard()
            } else {
                Text(mtr("New annual subscriptions are unavailable on this storefront. You can keep planning for free."))
            }
            MembershipAccessNotes()
        } else if model.isLoadingOffer {
            ProgressView(mtr("Loading the subscription offer…"))
        } else if model.configuration.isReady {
            Text(mtr("The subscription offer is unavailable. Your Free access is ready to use."))
            Button(mtr("Retry offer")) { Task { await model.loadOffer() } }
                .disabled(model.isBusy)
        } else {
            Text(mtr("Household subscription purchases are unavailable. You can keep using the free planning tools."))
        }
        if offer == nil { MembershipAccessNotes() }
    }

    private func annualPrice(_ offer: MembershipOffer) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let price = Text(verbatim: offer.displayPrice).font(.largeTitle.bold()).monospacedDigit()
            // The storefront admits only a one-year period. Use the localized annual
            // idiom and include the actual StoreKit period in the spoken offer.
            let period = Text(mtr("per year")).font(.title3.weight(.medium)).foregroundStyle(Theme.secondary)
            if typeSize.isAccessibilitySize { price; period }
            else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) { price; period }.fixedSize()
                    VStack(alignment: .leading, spacing: 4) { price; period }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(format: mtr("%@ every %@"), offer.displayPrice, offer.localizedPeriod))
        .accessibilityIdentifier("membership.annualPrice")
    }

    @ViewBuilder private var renewalNoticeSection: some View {
        if model.renewalContactUse == .checkout, !model.renewalContactFailed,
           model.renewalContact?.scope == .unavailable {
            Text(mtr("New annual subscriptions in Mexico are unavailable right now. You can continue planning for free."))
                .accessibilityIdentifier("membership.renewal.unavailable")
            Button(mtr("Check availability again")) { Task { await model.refreshRenewalContact() } }
                .disabled(model.savingRenewalContact || model.isBusy)
                .accessibilityIdentifier("membership.renewal.retry")
        } else {
            renewalEmailSettings
        }
    }

    private var renewalEmailSettings: some View {
        VStack(alignment: .leading, spacing: 8) {
            HistoryHeading(mtr("Annual renewal email"), symbol: "envelope")
                .accessibilityIdentifier("membership.renewalNotice")
            if let contact = model.renewalContact, !model.renewalContactFailed, contact.scope != .unavailable {
                if contact.sandboxOnly == true {
                    Text(mtr("This test checks renewal email settings. No email will be sent."))
                } else {
                    Text(mtr("If you enable renewal emails, Room in the Cart will use your verified sign-in email for these notices. We aim to email you seven days before each annual renewal, with a link to manage or cancel in Apple subscriptions."))
                }
                if !contact.dispatchEnabled && !model.verifiedSandboxRenewal {
                    Text(mtr("Renewal email delivery is unavailable."))
                } else if !contact.emailVerified {
                    Text(mtr("Sign in with a verified email to receive renewal notices."))
                }
                if contact.enabled {
                    Button(mtr("Turn off renewal emails")) { Task { await model.setRenewalContact(enabled: false) } }
                    Text(mtr("Turning off email leaves your Apple subscription in place."))
                } else if contact.canEnroll(verifiedSandbox: model.verifiedSandboxRenewal) {
                    Button(mtr("Use my sign-in email for renewal notices")) { Task { await model.setRenewalContact(enabled: true) } }
                }
                if model.renewalContactSaved { Text(mtr("Renewal email settings saved.")) }
                DisclosureGroup(mtr("Wrong sign-in email?")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(mtr("Open Support for help correcting your existing account. After its new email is verified, use it here for future renewal notices."))
                        NavigationLink(helpText("Support")) { HelpSupportView() }
                        if contact.enabled && contact.canEnroll(verifiedSandbox: model.verifiedSandboxRenewal) {
                            Button(mtr("Use my current verified sign-in email")) { Task { await model.setRenewalContact(enabled: true) } }
                        }
                    }
                }
            } else if model.renewalContactFailed || model.renewalContact != nil {
                Text(mtr("Renewal email setup is unavailable."))
            } else {
                ProgressView(mtr("Checking renewal email settings…"))
            }
            if model.renewalContactFailed || model.renewalContact?.canEnroll(verifiedSandbox: model.verifiedSandboxRenewal) == false {
                Button(mtr("Check renewal email settings again")) { Task { await model.refreshRenewalContact() } }
            }
            if model.renewalContactUse == .checkout && !model.renewalContactReady {
                if model.renewalContact?.canEnroll(verifiedSandbox: model.verifiedSandboxRenewal) == true && !model.renewalContactFailed {
                    Text(mtr("To subscribe in Mexico, set up renewal emails first. You can continue planning for free."))
                } else if model.renewalContactFailed || model.renewalContact != nil {
                    Text(mtr("New annual subscriptions in Mexico are unavailable right now. You can continue planning for free."))
                        .accessibilityIdentifier("membership.renewal.unavailable")
                }
            }
        }
        .disabled(model.savingRenewalContact || model.isBusy)
    }

    private var returnButton: some View {
        Button(origin.returnTitle, action: onContinuePlanning)
            .buttonStyle(MembershipReturnButtonStyle())
            .accessibilityIdentifier(model.hasPaidAccess ? "membership.continue" : "membership.free")
    }

    private var recheckingSeats: Bool {
        model.seatUpdate == .checking || model.seatUpdate == .unavailable
    }

    @ViewBuilder private var currentAccess: some View {
        let snapshot = model.state.snapshot
        if isPurchaserContext && recheckingSeats {
            // The last verified bill cannot confirm who holds the seat now.
            // The result card below owns the explanation and the only retry.
            MembershipHeading(title: mtr("Your planning access"), symbol: "person.2")
        } else if model.verificationIsStale || (model.verificationFailed && snapshot == nil) {
            MembershipHeading(title: mtr("Membership needs verification"), symbol: "arrow.clockwise")
            Text(mtr("Free tools are available while you check your membership."))
        } else if let snapshot {
            if model.hasPaidAccess {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(mtr("Your planning access is ready")).marketJournalTitle(.title2)
                        Text(isPurchaserContext ? mtr("Your account holds a named adult planning seat.") : mtr("You have a named adult seat. The purchasing adult manages billing and seats."))
                            .font(.subheadline).foregroundStyle(Theme.ink)
                            .accessibilityIdentifier("membership.seat.ready")
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if !typeSize.isAccessibilitySize {
                        DinnerPear(.checked, size: typeSize >= .xxLarge ? 48 : 68)
                    }
                }
                .dinnerPaper(DinnerTint.sage)
                if household.canOpenSharedDinnerPlanning {
                    NavigationLink {
                        DinnerSharedPlanningEntry(household: household)
                    } label: {
                        MembershipRoute(title: ht("Shared meal plan"), detail: mtr("Open this week’s dinners"),
                                        symbol: "calendar", tint: DinnerTint.sage)
                    }
                    .buttonStyle(.plain).membershipCard()
                    .accessibilityIdentifier("membership.openSharedMealPlan")
                }
            } else if model.canManageSeats && isPurchaserContext {
                MembershipHeading(title: mtr("Your Household subscription is active"), symbol: "person.2")
                Text(mtr("You manage the subscription. Your account has no assigned planning seat."))
            } else {
                MembershipHeading(title: mtr("Free planning"), symbol: "list.bullet")
                if !isPurchaserContext {
                    Text(mtr("You can keep making your own authorized requests and planning manually."))
                }
            }
            if isPurchaserContext {
                VStack(alignment: .leading, spacing: 8) {
                    Text(status(snapshot.status)).font(.headline)
                        .accessibilityIdentifier(snapshot.status == .expired ? "membership.expired" : "membership.billingState")
                    if snapshot.status == .grace, let date = snapshot.graceExpiresAt {
                        termDate(mtr("Billing grace through"), date).accessibilityIdentifier("membership.graceEnd")
                    } else if snapshot.status == .active, let date = snapshot.expiresAt {
                        termDate(mtr("Current paid term ends"), date)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .membershipCard()
            }
        } else {
            MembershipHeading(title: mtr("Your planning access"), symbol: "person.crop.circle")
            ProgressView(mtr("Checking your household access…"))
        }
        if model.verificationFailed && !recheckingSeats { Text(mtr("Your membership details could not be refreshed.")) }
        if (model.verificationIsStale || model.verificationFailed) && !recheckingSeats {
            Button(mtr("Check membership again")) { Task { await model.verifyMembership() } }
                .disabled(model.isVerifyingMembership || model.isBusy)
                .accessibilityIdentifier("membership.verify")
        }
    }

    private func termDate(_ title: String, _ date: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(Theme.secondary)
            Text(date.formatted(date: .long, time: .omitted)).font(.headline).monospacedDigit()
        }.accessibilityElement(children: .combine)
    }

    private var currentRestoreMessage: MembershipModel.StatusMessage? {
        guard let restoreResult, restoreResult == model.notice else { return nil }
        return .otherNotice(restoreResult)
    }

    @MainActor private func restoreAccess() async {
        guard !model.isBusy, !model.isStopped else { return }
        restoreResult = nil
        await model.restore()
        guard !model.isStopped else { return }
        restoreResult = model.notice
        showRestoreResult = restoreResult != nil
    }

    @ViewBuilder private var operationUpdates: some View {
        if model.isBusy {
            ProgressView(isPurchaserContext ? mtr("Checking with Apple and your household…") : mtr("Checking your household access…"))
        }
        ForEach(model.statusMessages.filter { $0 != currentRestoreMessage }) { message in
            Text(messageText(message))
                .frame(maxWidth: .infinity, alignment: .leading)
                .membershipCard().accessibilityIdentifier(message.id)
        }
        if isPurchaserContext, model.deliveryOutcomes.values.contains(where: {
            if case .failed = $0 { return true }
            return false
        }) {
            Button(mtr("Retry purchase delivery")) {
                retryingDelivery = true
                Task {
                    await model.refresh()
                    retryingDelivery = false
                }
            }
            .disabled(retryingDelivery || model.isBusy)
            .accessibilityIdentifier("membership.delivery.retry")
        }
        if model.checkoutBeingChecked {
            if model.notice != .failed(.checkoutPending) { Text(membershipNoticeText(.failed(.checkoutPending))) }
            if model.state.snapshot?.unopenedCheckoutToken != nil {
                Button(mtr("Cancel checkout before Apple confirmation")) { Task { await model.cancelUnopenedCheckout() } }
                    .disabled(model.isBusy)
            }
            Button(mtr("Refresh household access")) { Task { await model.refresh() } }
                .disabled(model.isBusy || model.isVerifyingMembership)
                .accessibilityIdentifier("membership.checkout.refresh")
        }
        if !recheckingSeats && (model.checkoutBeingChecked || model.verificationFailed || model.state.issue != nil) {
            NavigationLink(mtr("Get membership help")) { HelpSupportView() }
        }
    }

    private func messageText(_ message: MembershipModel.StatusMessage) -> String {
        if !isPurchaserContext {
            switch message {
            case .otherNotice(.restored): return mtr("Your named planning seat was refreshed.")
            case .otherNotice(.restoredFree): return mtr("Access checked. You have Free planning.")
            case .otherNotice(.failed), .otherNotice(.restoreUnavailable): return mtr("Your membership details could not be refreshed.")
            default: break
            }
        }
        return membershipStatusMessageText(message)
    }

    @ViewBuilder private var householdRoles: some View {
        if let session = household.membershipSession, let scope = household.projection,
           session.memberID == model.context?.purchaserID, session.householdID == model.context?.householdID,
           let roles = session.householdRoleNames(role: scope.role, canAdminister: scope.capabilities.contains("household_admin"),
                                                  hasShop: scope.shopId != nil,
                                                  snapshot: model.verificationIsStale || model.verificationFailed ? nil : model.state.snapshot) {
            Divider()
            HistoryHeading(mtr("Household and pickup roles"), symbol: "person.2")
            if let organizer = roles.organizer {
                LabeledContent(mtr("Household organizer"), value: organizer)
                if let lifecycle = household.lifecycle, lifecycle.canAdminister {
                    NavigationLink(ht("People and invitations")) { HouseholdPeopleView(model: lifecycle) }
                }
            }
            if let shopper = roles.shopper {
                LabeledContent(ht("Current shopper"), value: shopper)
                    .accessibilityIdentifier("household.currentShopper")
            } else if let shop = household.sharedShop, shop.scope == scope, scope.shopId != nil {
                NavigationLink(ht("Current shopper")) { SharedShopAssignmentView(household: household, model: shop, allowsTransfer: false) }
                    .accessibilityIdentifier("membership.shopperAssignment")
            } else if scope.canSelectShop == true {
                NavigationLink(ht("Choose shared shop")) { HouseholdShopSelector(household: household) }
            }
        }
    }

    private func status(_ status: MembershipStatus) -> String {
        switch status {
        case .free: return mtr("No verified Household subscription")
        case .active: return mtr("Subscription verified")
        case .grace: return mtr("Apple has allowed a billing grace period. Check your payment method in Manage Subscription.")
        case .expired: return mtr("Subscription expired. Your Free work is preserved.")
        case .revoked: return mtr("Paid access ended after a refund or revocation. Your Free work is preserved.")
        case .billingRetry: return mtr("Apple is retrying payment. Free access remains available.")
        }
    }

    private func seatName(_ seat: MembershipSeat) -> String {
        model.seatName(seat)
    }

    @ViewBuilder private var seatUpdate: some View {
        if let message = seatUpdateMessage {
            VStack(alignment: .leading, spacing: 6) {
                Text(message).font(.headline).accessibilityIdentifier("membership.seats.reviewStatus")
                    .accessibilityFocused($seatResultFocused)
                    .id("membership.seatResult")
                if model.seatUpdate == .unavailable {
                    Button(mtr("Check planning seats again")) {
                        seatResultFocused = false
                        Task {
                            await model.verifyMembership()
                            showSeatResult = true
                        }
                    }
                        .disabled(model.isBusy || model.isVerifyingMembership)
                        .accessibilityIdentifier("membership.seats.retry")
                    NavigationLink(mtr("Get membership help")) { HelpSupportView() }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .membershipCard()
        }
    }

    private var seatUpdateMessage: String? {
        switch model.seatUpdate {
        case .idle: nil
        case .saving: mtr("Saving planning access…")
        case .checking: mtr("Checking who can plan…")
        case .confirmed: mtr("Planning access updated.")
        case .unavailable: mtr("We couldn’t confirm the change. Check who can plan before trying again.")
        case .notConfirmed: mtr("The current seats differ from your request. Review them before making another change.")
        case .reviewRequired: mtr("Membership changed. Review the current seats before making another change.")
        }
    }

    private func seatRoster(_ snapshot: MembershipSnapshot) -> some View {
        let seats = model.currentSeats
        let candidates = model.eligibleAdults.filter { adult in
            !seats.contains(where: { $0.id == adult.id }) && !model.isAmbiguousSeat(adult)
        }
        return VStack(alignment: .leading, spacing: 12) {
            HistoryHeading(mtr("Named adult seats"), symbol: "person.2")
            Text(String(format: mtr("%lld of 2 planning seats assigned"), Int64(snapshot.seats.count)))
                .monospacedDigit().font(.headline)
                .accessibilityIdentifier("membership.seats.count")
            if model.hasAmbiguousSeats {
                MembershipNotice {
                    Text(mtr("Some adults have matching or missing names. We can’t safely change their seats."))
                        .accessibilityIdentifier("membership.seats.ambiguous")
                    NavigationLink(mtr("Get membership help")) { HelpSupportView() }
                }
            }
            ForEach(seats) { seat in
                seatActions(for: seat, candidates: candidates)
            }
            if seats.count < 2, !candidates.isEmpty {
                Menu {
                    ForEach(candidates) { adult in
                        Button(seatName(adult)) { review = model.reviewSeatChange(from: nil, to: adult) }
                    }
                } label: {
                    JournalActionLabel(seats.count == 1 ? mtr("Choose a second planner") : mtr("Assign a planning seat"),
                                       systemImage: "person.badge.plus")
                }
                .accessibilityIdentifier("membership.seats.choose")
                .disabled(!model.seatChangesAvailable)
            } else if seats.count < 2, model.candidateStatus == .loaded, !model.verificationFailed,
                      !model.hasAmbiguousSeats {
                Text(mtr("No other eligible adults are available to assign.")).foregroundStyle(Theme.secondary)
                if let lifecycle = household.lifecycle, lifecycle.canAdminister {
                    NavigationLink(ht("People and invitations")) { HouseholdPeopleView(model: lifecycle) }
                } else {
                    Text(mtr("A household organizer can invite another adult. After they join, you can assign a seat here."))
                        .foregroundStyle(Theme.secondary)
                }
            }
            if model.candidateStatus == .loading {
                ProgressView(mtr("Checking eligible adults…"))
            } else if model.candidateStatus == .unavailable && model.seatUpdate != .unavailable {
                Text(mtr("The list of eligible adults could not be loaded."))
                Button(mtr("Refresh eligible adults")) { Task { await model.verifyMembership() } }
                    .disabled(model.isBusy || model.isVerifyingMembership)
                    .accessibilityIdentifier("membership.seats.refresh")
            }
            Text(mtr("The adult who pays can assign both seats to other adults."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            Text(mtr("A seat does not give access to a shop, its budget or the shopper’s approval role."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .privacySensitive()
    }

    private func seatActions(for seat: MembershipSeat, candidates: [MembershipSeat]) -> some View {
        Menu {
            ForEach(candidates) { adult in
                Button(String(format: mtr("Transfer to %@"), seatName(adult))) {
                    review = model.reviewSeatChange(from: seat, to: adult)
                }
            }
            Button(mtr("Revoke seat"), role: .destructive) {
                review = model.reviewSeatChange(from: seat, to: nil)
            }
        } label: {
            HStack {
                HistoryRouteLabel(seatName(seat), symbol: "person.crop.circle")
                Image(systemName: "ellipsis.circle").font(.title3)
                    .foregroundStyle(Theme.action).accessibilityHidden(true)
            }
            .membershipCard()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(format: mtr("Manage planning seat for %@"), seatName(seat)))
        .accessibilityIdentifier(seat.id == model.context?.purchaserID ? "membership.seats.manage.self" : "membership.seats.manage.adult")
        .disabled(!model.seatChangesAvailable || model.isAmbiguousSeat(seat))
    }

    private func seatReview(_ change: MembershipModel.SeatChange) -> some View {
        MembershipPage {
            if model.canConfirmSeatChange(change), let context = model.context {
                MembershipHeading(title: mtr("Review planning seat change"), symbol: "person.2")
                BrandScopeLabel(context.householdName, systemImage: "house").privacySensitive()
                MembershipPlanPanel {
                    if let from = change.from {
                        Label(String(format: mtr("%@ will lose access to Household planning tools."), seatName(from)),
                              systemImage: "person.badge.minus")
                    }
                    if change.from != nil && change.to != nil { Divider() }
                    if let to = change.to {
                        Label(String(format: mtr("%@ will gain access to Household planning tools."), seatName(to)),
                              systemImage: "person.badge.plus")
                    }
                }.privacySensitive()
                Text(mtr("This changes planning access only. Household records, billing and pickup roles stay the same."))
                    .foregroundStyle(Theme.secondary)
                Button(mtr("Confirm seat change")) {
                    seatResultFocused = false
                    closingSeatReview = true
                    review = nil
                    Task {
                        await model.replaceSeat(change)
                        showSeatResult = true
                    }
                }
                .buttonStyle(PrimaryAction()).disabled(model.isBusy)
                .accessibilityIdentifier("membership.seats.confirm")
            } else {
                MembershipNotice {
                    Text(mtr("Membership changed. Review the current seats before making another change."))
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button(tr("Cancel")) { review = nil }
                .accessibilityIdentifier("membership.seats.cancel").membershipExit()
        }
    }
}

struct MembershipReturnButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let outline = RoundedRectangle(cornerRadius: 14, style: .continuous)
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(configuration.isPressed ? Theme.onAction : Theme.action)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(configuration.isPressed ? Theme.action : Theme.surface, in: outline)
            .overlay {
                outline.strokeBorder(Theme.action, lineWidth: contrast == .increased ? 2 : 1.5)
                    .accessibilityHidden(true)
                if isFocused {
                    outline.inset(by: -3).strokeBorder(Theme.surface, lineWidth: 3)
                        .accessibilityHidden(true)
                    outline.inset(by: -6).strokeBorder(Theme.focus, lineWidth: 3)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(outline)
    }
}

private struct MembershipTextButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).foregroundStyle(enabled ? Theme.action : Theme.secondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

func membershipStatusMessageText(_ message: MembershipModel.StatusMessage) -> String {
    switch message {
    case .pendingReport: return membershipNoticeText(.pending)
    case .cancelledReport: return membershipNoticeText(.cancelled)
    case .unverifiedReport: return membershipNoticeText(.failed(.unverified))
    case .purchaseFailure(let issue):
        return mtr("Apple’s purchase response needs review.") + " " + membershipNoticeText(.failed(issue))
    case .deliveryInFlight:
        return mtr("Apple’s transaction was received. Your household is confirming access.")
    case .deliverySaved: return membershipNoticeText(.delivered)
    case .deliveryFailure(let issue):
        return mtr("A verified App Store transaction needs delivery review.") + " " + membershipNoticeText(.failed(issue))
    case .callbackRejection(let issue):
        switch issue {
        case .accountMismatch, .wrongHousehold:
            return mtr("An earlier App Store update did not match this account or household. Use its purchasing account to restore it. Current membership access is shown above.")
        case .unverified:
            return mtr("An earlier App Store update could not be verified. Use Restore Purchases or contact support. Current membership access is shown above.")
        default:
            return mtr("An earlier App Store update could not be used.") + " " + membershipNoticeText(.failed(issue))
        }
    case .otherNotice(let notice): return membershipNoticeText(notice)
    }
}

func membershipNoticeText(_ notice: MembershipModel.Notice) -> String {
    switch notice {
    case .pending: return mtr("The App Store reported this purchase as pending. You can keep planning.")
    case .cancelled: return mtr("Purchase canceled.")
    case .restored: return mtr("Your verified Household membership was restored.")
    case .restoredFree: return mtr("Restore finished. This account currently has Free access.")
    case .restoreCancelled: return mtr("Restore canceled.")
    case .restoreUnavailable: return mtr("Purchases could not be restored. Try Restore Purchases again when connected.")
    case .delivered: return mtr("Your household service received the verified Apple transaction.")
    case .failed(let failure):
        switch failure {
        case .signInRequired: return mtr("Sign in to an adult account and select its household to restore or subscribe.")
        case .wrongHousehold, .accountMismatch: return mtr("An App Store transaction or membership response does not match this account or household. Use the purchasing account to restore it.")
        case .unverified, .invalidReceipt, .invalidSnapshot, .serverRejected: return mtr("An App Store transaction could not be verified. Use Restore Purchases or contact support. Current membership access is shown above.")
        case .checkoutPending: return mtr("A household purchase is being checked. Refresh access or get membership help.")
        case .notConfigured: return mtr("Household subscription purchases are unavailable. You can keep using the free planning tools.")
        case .unavailable: return mtr("Your membership update could not be completed. Try again or restore purchases.")
        case .membershipInactive: return mtr("Household access is inactive. Your Free work remains available.")
        case .notPurchaser: return mtr("Only the adult who purchased this household’s membership can manage its subscription and assign seats.")
        case .refreshRequired: return mtr("Membership changed. Review the current seats before making another change.")
        case .deliveryPending: return mtr("Purchase delivery is pending. Use Restore Purchases when connected. You can use Free while waiting.")
        }
    }
}
