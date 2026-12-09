import SwiftUI
import UIKit
import DeviceSurfaces

func helpText(_ key: String) -> String { String(localized: String.LocalizationValue(key), table: "Help") }

struct PrivateListSharingGuide: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(helpText("Share a list copy")).font(.headline).accessibilityAddTraits(.isHeader)
            Text(helpText("Add a grocery first. In Shopping list, open List options (…), then Preview list copy. Select the groceries to include and review the message before choosing a recipient. They can read it without the app. Later edits stay private."))
                .accessibilityIdentifier("help.privateListSharing.instructions")
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("help.privateListSharing")
    }
}

/// Place directly in the Settings Form. All articles remain available offline.
struct HelpSettingsSection: View {
    var body: some View {
        Section(helpText("Help and privacy")) {
            NavigationLink { HelpCenterView() } label: {
                WorkingRouteLabel(helpText("Search offline help"), systemImage: "magnifyingglass")
            }.accessibilityIdentifier("settings.help")
            NavigationLink { HelpPrivacyView() } label: {
                WorkingRouteLabel(helpText("Privacy and data"), systemImage: "lock")
            }.accessibilityIdentifier("settings.privacy")
            NavigationLink { HelpSupportView() } label: {
                WorkingRouteLabel(helpText("Contact support"), systemImage: "lifepreserver")
            }.accessibilityIdentifier("settings.support")
        }
    }
}

struct HelpCenterView: View {
    private let configuration = HelpConfiguration.fromBundle()
    @State private var query = ""
    @FocusState private var editingSearch: Bool
    @AccessibilityFocusState private var searchFieldFocused: Bool

    var body: some View {
        WorkingForm {
            Section {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Theme.secondary).accessibilityHidden(true)
                    TextField(helpText("Search help"), text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($editingSearch)
                        .submitLabel(.search)
                        .onSubmit { editingSearch = false }
                        .accessibilityLabel(helpText("Search help"))
                        .accessibilityFocused($searchFieldFocused)
                        .accessibilityIdentifier("help.search")
                    if !query.isEmpty {
                        Button { clearSearch(dismissKeyboard: false) } label: {
                            Image(systemName: "xmark.circle.fill")
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(helpText("Clear search"))
                        .accessibilityIdentifier("help.search.clear")
                    }
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .modifier(WorkingInputBorder(isFocused: editingSearch))
            }
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Section {
                    ForEach(OfflineHelpEntry.shopping, id: \.self) { entryLink($0) }
                } header: {
                    Text(helpText("Shopping and cooking")).marketJournalTitle(.title2).textCase(nil)
                } footer: {
                    Text(helpText("You can use these tools without an account."))
                }
                Section(helpText("Household and membership")) {
                    ForEach(OfflineHelpEntry.household, id: \.self) { entryLink($0) }
                }
                Section(helpText("Your iPhone and records")) {
                    ForEach(OfflineHelpEntry.device, id: \.self) { entryLink($0) }
                }
                Section(helpText("More help")) {
                    ForEach(OfflineHelpEntry.more, id: \.self) { entryLink($0) }
                    if let url = configuration.helpURL { Link(helpText("Online help"), destination: url) }
                }
            } else {
                let matches = OfflineHelpEntry.matches(query)
                if matches.isEmpty {
                    Section {
                        Text(helpText("No matching help topics")).font(.headline).accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("help.search.empty")
                        Button(helpText("Show all topics")) { clearSearch(dismissKeyboard: true) }
                            .accessibilityIdentifier("help.search.showAll")
                    }
                } else {
                    Section(helpText("Matching topics")) {
                        ForEach(matches, id: \.self) { entryLink($0) }
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(helpText("Help"))
        .onDisappear { editingSearch = false }
    }

    private func clearSearch(dismissKeyboard: Bool) {
        query = ""
        if dismissKeyboard { editingSearch = false }
        searchFieldFocused = true
    }

    @ViewBuilder private func entryLink(_ entry: OfflineHelpEntry) -> some View {
        switch entry {
        case .article(let topic):
            NavigationLink { HelpArticleView(topic: topic) } label: {
                Text(entry.title).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityIdentifier("help.topic." + topic.rawValue)
        case .storage:
            NavigationLink(entry.title) { FoodKeeperLookupView() }.accessibilityIdentifier("help.foodKeeper")
        case .permissions: FamilyPermissionGuideLink()
        case .privacy:
            NavigationLink(entry.title) { HelpPrivacyView() }.accessibilityIdentifier("help.privacy")
        case .support:
            NavigationLink(entry.title) { HelpSupportView() }.accessibilityIdentifier("help.support")
        case .about:
            NavigationLink(entry.title) { AboutRoomInTheCartView() }.accessibilityIdentifier("help.about")
        }
    }
}

enum OfflineHelpEntry: Hashable {
    case article(HelpTopic), storage, permissions, privacy, support, about

    static let shopping: [Self] = [.article(.list), .article(.pantry), .article(.receiptDraft), .storage, .article(.dinners), .article(.comparison), .article(.handoff)]
    static let household: [Self] = [.article(.household), .article(.invitations), .article(.lostDevice), .permissions, .article(.membership)]
    static let device: [Self] = [.article(.appearanceAndLanguage), .article(.shortcuts), .article(.records), .privacy]
    static let more: [Self] = [.support, .about]

    var title: String {
        switch self {
        case .article(let topic): topic.title
        case .storage: helpText("Food storage guide")
        case .permissions: GuardianCopy.text("Children and guardian permission")
        case .privacy: helpText("Privacy and data")
        case .support: helpText("Contact support")
        case .about: helpText("About Room in the Cart")
        }
    }

    // Index only these bundled guides. The query never reads groceries or contact details.
    private var keywords: String {
        switch self {
        case .article(.list): "shopping groceries list budget price paste duplicate lista compras súper despensa presupuesto precios pegar duplicados"
        case .article(.pantry): "pantry inventory purchases receipts tickets scan storage price stock groceries fridge despensa inventario compras recibos tickets escanear guardar precios existencias refrigerador"
        case .article(.receiptDraft): "receipt receipts screenshot screenshots photo draft drafts lock locked resume saved ticket tickets recibo recibos captura foto borrador borradores bloqueo bloqueado retomar continuar guardado guardar"
        case .storage: "foodkeeper food storage fridge freezer quality check date alimento conservación refrigerar congelar refrigerador congelador fecha revisar"
        case .article(.dinners): "meals dinners lunch recipes paste saved ingredients servings week cena comida almuerzo recetas pegar guardada guardadas ingredientes porciones semana"
        case .article(.comparison): "compare package prices cost units currency comparar paquetes precio costo unidades moneda pesos dólares"
        case .article(.handoff): "pickup handoff order substitutions refund recoger pedido entrega sustituciones reembolso"
        case .article(.household): "household family sharing requests invite invitation join list copy compartir familia hogar solicitudes invitar invitación unirse lista copia"
        case .article(.lostDevice): "lost missing phone iphone device remove revoke access devices stolen offline lost access teléfono celular teléfono perdido perdí robaron quitar dispositivo dispositivos revocar acceso"
        case .article(.invitations): "invite invites invited invitation invitations link code lost missing expired revoked unavailable new adult organizer cook helper join invitar invitaron invitación invitaciones enlace código perdido perdida vencido vencida caducado caducada revocado revocada nueva adulto organizador cocina unirse"
        case .permissions: "child children guardian family permission account menor menores niña niño hijos familia tutor tutora permiso permisos cuenta"
        case .article(.membership): "membership subscription free annual purchase restore cancel assign planning seats planners membresía suscripción gratis anual compra restaurar cancelar asignar plaza plazas puesto puestos lugar lugares acceso planificación planear"
        case .article(.appearanceAndLanguage): "change settings appearance display language light dark system English Spanish cambiar ajustes configuración apariencia pantalla idioma claro oscuro sistema inglés español"
        case .article(.shortcuts): "capture photo camera reminders voice barcode widgets notifications permission shortcuts captura fotos cámara recordatorios voz código barras notificaciones permisos atajos"
        case .article(.records): "export recover backups delete restore files data history exportar recuperar respaldos copias seguridad datos borrar eliminar archivos historial registros"
        case .privacy: "privacy private data policy Apple account age regional check delete erase privacidad datos política cuenta Apple edad región verificación regional borrar eliminar"
        case .support: "support contact email problems errors ayuda soporte contacto correo problemas errores"
        case .about: "about app version acerca aplicación versión"
        }
    }

    static func matches(_ query: String) -> [Self] {
        let words = tokens(query).filter { !stopWords.contains($0) }
        guard !words.isEmpty else { return [] }
        return (shopping + household + device + more).filter { entry in
            let terms = tokens(entry.title + " " + entry.keywords)
            return words.allSatisfy { word in terms.contains { $0.hasPrefix(word) } }
        }
    }

    private static let stopWords: Set<String> = [
        "a", "an", "and", "are", "can", "do", "for", "how", "i", "in", "is", "my", "of", "the", "to",
        "al", "me", "como", "de", "del", "el", "en", "la", "las", "los", "mi", "mis", "para", "por", "puedo", "que", "un", "una", "y"
    ]

    private static func tokens(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}

enum HelpTopic: String, CaseIterable, Identifiable {
    case list, pantry, receiptDraft, dinners, records, comparison, handoff, household, invitations, lostDevice, shortcuts, membership, appearanceAndLanguage
    var id: String { rawValue }
    var navigationTitle: String {
        switch self {
        case .household: return helpText("Household sharing")
        case .records: return helpText("Record recovery")
        case .lostDevice: return helpText("Lost device")
        case .membership: return mtr("Membership")
        default: return title
        }
    }
    var title: String {
        switch self {
        case .comparison: return helpText("Compare two packs")
        case .receiptDraft: return helpText("How to resume a receipt draft")
        case .pantry: return helpText("Track food in Pantry")
        case .list: return helpText("Build a list and check the budget")
        case .dinners: return helpText("Plan dinners and protect lunches")
        case .handoff: return helpText("Hand off a pickup and record what arrived")
        case .household: return helpText("Requests, shared shops and cook views")
        case .lostDevice: return helpText("End household access on a lost device")
        case .invitations: return helpText("Lost or expired household invitation")
        case .records: return helpText("Export, recover and delete records")
        case .appearanceAndLanguage: return helpText("Change appearance or language")
        case .shortcuts: return helpText("Capture, reminders and device shortcuts")
        case .membership: return helpText("Free tools and Household membership")
        }
    }
}

struct ReceiptDraftHelpLink: View {
    var body: some View {
        NavigationLink(HelpTopic.receiptDraft.title) { HelpArticleView(topic: .receiptDraft) }
            .accessibilityIdentifier("help.receiptDraft.context")
    }
}

private struct HelpArticleView: View {
    @Environment(\.guardianChildCoordinator) private var child
    @EnvironmentObject private var household: HouseholdModel
    let topic: HelpTopic
    var body: some View {
        WorkingForm {
            switch topic {
            case .comparison:
                paragraph(helpText("Open Compare pack prices in Shop. Enter the amount you need, the usable amount in each pack and the price. If the package uses a different kind of unit, enter two equivalent amounts from its label or your own measurement, such as 120 grams of this flour for 1 cup. Without that information, leave the conversion blank."))
                paragraph(helpText("Choose US dollars (USD) or Mexican pesos (MXN) before entering prices. Use the same currency for both packs. A saved comparison keeps its original currency."))
                paragraph(helpText("Review the whole packs needed, the usable food and the cost. An unknown usable amount or missing price stays unresolved. Save the comparison to reopen it in History."))
                paragraph(helpText("A pack comparison covers that item only. To judge the whole pickup, review the shopping list and its checkout costs."))
            case .pantry:
                paragraph(helpText("Open Pantry to see the food you have and where you keep it. Add food by hand or review the lines from a receipt. Check each amount before saving."))
                paragraph(helpText("When you review a receipt, check its currency before recording the amount you paid. If you cannot tell which currency the store used, you can still save the groceries and leave the price blank."))
                paragraph(helpText("Choose a date to check food quality or look up a food in the offline storage guide. A reminder can ask you to open My Pantry."))
                ReceiptDraftHelpLink()
                NavigationLink(helpText("Food storage guide")) { FoodKeeperLookupView() }
            case .receiptDraft:
                Section(helpText("Before your iPhone locks")) {
                    paragraph(helpText("Choose Save draft on this iPhone while reviewing the receipt. After editing a saved draft, choose Update saved draft to keep your latest changes."))
                }
                Section(helpText("When you return")) {
                    paragraph(helpText("In History, open Receipts and drafts. Open the saved draft and check your lines before confirming what goes into Pantry."))
                    paragraph(helpText("The draft keeps your saved text and choices. If you left without saving a draft, start a receipt and choose the screenshot from Photos again."))
                }
            case .list:
                paragraph(helpText("In Shop, choose Add a grocery. Enter the item and any amount you know. You can also review pasted text and check possible duplicates before adding them."))
                paragraph(helpText("Set a spending cap and review the expected checkout with known fees, taxes and discounts. Missing prices remain visible. A payment hold and a posted charge are separate amounts."))
                paragraph(helpText("To compare stores, enter two quotes for the same needs. Include fees, extra travel cost and time, and check when each quote was observed. This is a manual comparison, not live retailer pricing."))
            case .dinners:
                paragraph(helpText("In Dinners, save a familiar meal with its portions, ingredients, source, exclusions and any known prep lead time. Review an idea before choosing it for this shop. Choosing an idea and assigning a night are separate steps."))
                paragraph(helpText("You can type or paste a recipe in Dinners. When a pasted line needs your help, choose whether it is an ingredient, a cooking step or a note. Review the recipe before saving it. When planning a shop, choose the ingredients you still need."))
                paragraph(helpText("To find a saved recipe, open Dinners. If a shopping list is selected, open Dinner library. With no list selected, your saved recipes appear in Dinners."))
                paragraph(helpText("Open a planned dinner to change its day or servings. Review the ingredient amounts before saving. Your original recipe keeps its servings. Use the meal week for guests, nights away and lunches to set aside."))
                paragraph(helpText("Count pantry or freezer food only after confirming its usable quantity and matching it to the need. If food falls short, protect lunch reservations and review each affected dinner. Leave an unresolved need open until you choose a repair."))
            case .handoff:
                paragraph(helpText("Review the basket and prepare a dated retailer handoff in Shop. Copy or share that reviewed list, then place the order with your retailer. Copying or sharing does not place an order."))
                paragraph(helpText("Report placement separately. Record substitutions and the usable quantities that actually came home, then review meal shortages. Keep a pending credit pending until it posts; do not record a refund twice."))
                paragraph(helpText("Prepare a dated cook instruction showing portions, what to set aside and what remains unresolved. Choose the recipient language and review any private wording. Marking a copy sent and reporting acknowledgment are separate actions."))
            case .household:
                Section {
                    paragraph(helpText("You can shop on this iPhone without joining a household. Your lists, dinners and pantry stay private when you join. You choose which groceries to share."))
                    PrivateListSharingGuide()
                }
                Section(helpText("Join a household")) {
                    if household.configured {
                        paragraph(helpText("Open Household requests in Settings to see which requests you can send or review."))
                    } else {
                        paragraph(ht("Household sign-in is unavailable"))
                    }
                    paragraph(helpText("When Household is available, an organizer can invite an adult from People and invitations. The invited adult opens the invitation on their own device."))
                }
                NavigationLink(HelpTopic.invitations.title) { HelpArticleView(topic: .invitations) }
                DisclosureGroup(helpText("Requests and permissions")) {
                    paragraph(helpText("A request is received only after the household confirms it. If the response is uncertain, retry the same request. A contributor sees their own request and outcome; household budgets stay private."))
                    paragraph(helpText("To report a shared message or block its sender, look for Report or block beside the message. For a family request, the assigned shopper can look in Review family requests. Availability depends on your access and the message."))
                        .accessibilityIdentifier("help.sharedMessageSafety")
                    paragraph(helpText("Only the assigned shopper can commit a shared basket change. Another authorized adult can propose a change for review. A membership seat does not grant shopper authority or budget access."))
                    paragraph(helpText("A current cook view is limited to one shop, selected fields and its expiry. Manage or revoke it through household controls. A dated static message remains a separate copy. Child enrollment requires the configured guardian consent process."))
                }
                .disclosureGroupStyle(LabeledFormDisclosureStyle(label: helpText("Requests and permissions"),
                                                                 identifier: "help.householdPermissions"))
            case .lostDevice:
                paragraph(helpText("If you lost your phone, ask the household organizer or an authorized guardian to review the enrolled devices. Match the enrollment date and reference before choosing a device."))
                paragraph(helpText("Ending an enrollment stops its online household access. It does not erase the phone, delete an account or remove a copy already shared."))
                if !household.locked, household.accountAccess.allowsHousehold,
                   let lifecycle = household.lifecycle, lifecycle.canReviewDevices {
                    NavigationLink(DeviceManagementCopy.text("Household devices")) {
                        LostDeviceHelpDestination(lifecycle: lifecycle)
                    }.accessibilityIdentifier("help.devices.manage")
                }
            case .invitations:
                paragraph(helpText("If an adult or cook invitation is missing, expired or no longer opens, ask the person who invited you for a new invitation. Use the new code or link on your own device. Keep the link and code out of support messages."))
                paragraph(helpText("An adult contributor can send grocery requests. A cook can read the instructions shared for that pickup and may suggest changes if the invitation allows it."))
                if household.configured && household.accountAccess.allowsHousehold {
                    if !household.locked, household.lifecycle?.canAdminister == true {
                        paragraph(helpText("To send a replacement as an organizer, open Household requests, then People and invitations."))
                    }
                    NavigationLink(tr("Household requests")) {
                        HouseholdSettingsView(model: household, continuesAfterWorkspaceLock: true)
                    }
                        .accessibilityIdentifier("help.invitations.household")
                } else {
                    paragraph(helpText("You can keep using your private shopping list. For groceries or cooking instructions, contact the person who invited you directly."))
                }
                paragraph(helpText("For a child, a guardian starts setup from Guardian controls when enrollment is available."))
                FamilyPermissionGuideLink()
            case .records:
                Section(helpText("On your old iPhone")) {
                    paragraph(helpText("In History, open Export or recover records. Choose your records and save the encrypted file. Keep the key separately."))
                }
                Section(helpText("On your new iPhone")) {
                    paragraph(helpText("Open recovery in History. Choose the file, enter the key and review the dates before importing. Your records open as separate copies."))
                }
                Section(helpText("Sharing or deleting copies")) {
                    paragraph(helpText("For a readable copy, preview the records and any private details before you choose who gets it."))
                    paragraph(helpText("Before deleting, check which records are selected. Copies you already shared stay with their recipients. Account deletion is a separate choice in household settings."))
                }
            case .appearanceAndLanguage:
                paragraph(helpText("Open Settings from a shopping tab. Under On this iPhone, choose Appearance to use the iPhone setting, Light or Dark."))
                paragraph(helpText("To switch between English and Spanish, choose App language. Your iPhone opens its settings for Room in the Cart. Saved prices keep their original currency."))
            case .shortcuts:
                paragraph(helpText("Typed entry is always available. Camera, photo, barcode and speech capture create an editable preview. Review names, units, matches and amounts before saving; recognition is not a confirmed fact."))
                paragraph(helpText("Review incoming shared text in Device shortcuts before adding it. Each Home Screen widget has its own setting. Use soon shows a count of foods due for a check. Tonight can show a planned dinner title or a count. Anyone who sees your unlocked Home Screen can read the summary."))
                WidgetHelpLinks()
                paragraph(helpText("Choose a specific reminder before allowing notifications. Check local time, quiet hours and expiry. Local reminders do not guarantee live household status while this iPhone is offline."))
            case .membership:
                Section(mtr("Included with Free")) {
                    paragraph(helpText("Use your private shopping list, plan dinners by hand, save one dinner to use again and export your records. You buy groceries from the retailer."))
                }
                Section(mtr("What Household adds")) {
                    paragraph(mtr("Save dinner rotations and compare what two plans put on your shopping list. Household includes up to two named adult planners."))
                    paragraph(helpText("The adult who bought Household can open Household membership to assign planning seats to eligible adults in that household."))
                    MembershipHelpAccess()
                }
                if household.canOpenMembership, child?.presented != true {
                    Section(mtr("I have an adult invitation")) {
                        paragraph(mtr("Joining is free. To plan a shared dinner, the payer assigns you a planning seat and the shopper grants access to that shop."))
                        NavigationLink(HelpTopic.invitations.title) { HelpArticleView(topic: .invitations) }
                    }
                }
            }
        }.navigationTitle(topic.navigationTitle).navigationBarTitleDisplayMode(.inline)
    }
    private func paragraph(_ value: String) -> some View { Text(value).fixedSize(horizontal: false, vertical: true) }
}

private struct LostDeviceHelpDestination: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var household: HouseholdModel
    @ObservedObject var lifecycle: HouseholdLifecycleModel
    @State private var devices: HouseholdDevicesModel?

    init(lifecycle: HouseholdLifecycleModel) {
        self.lifecycle = lifecycle
        _devices = State(initialValue: lifecycle.makeDevicesModel())
    }

    var body: some View {
        if !household.locked, household.accountAccess.allowsHousehold,
           household.lifecycle === lifecycle, let devices, devices.live {
            HouseholdDevicesView(model: devices)
        } else {
            WorkingForm {
                Text(helpText("Device access has changed. Reopen the guide to check what you can manage."))
                Button(helpText("Back to lost-device help")) { dismiss() }
            }
            .navigationTitle(DeviceManagementCopy.text("Household devices"))
        }
    }
}

private struct WidgetHelpLinks: View {
    @Environment(\.pantryDigestAccess) private var current
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var ledger: LedgerModel
    var body: some View {
        if phase == .active, let current, current.authorized() {
            destination(.useSoon, access: current, title: helpText("Use soon widget settings"))
            if ledger.ready, !ledger.hasPendingLedgerDeletion, let ledgerID = ledger.sourceWorkspaceID {
                destination(.tonight, access: current, ledgerID: ledgerID, title: helpText("Tonight widget settings"))
            }
        } else {
            Text(helpText("Open your private pantry to change the Use soon widget. Open Tonight to change the dinner widget. In each, choose Show on my Home Screen."))
        }
    }

    private func destination(_ kind: AdultFoodSummaryKind, access: PantryDigestAccess, ledgerID: UUID? = nil, title: String) -> some View {
        let authorized = PantryDigestAccess(scope: access.scope) {
            access.authorized() && UIApplication.shared.applicationState == .active &&
                (kind == .useSoon || (ledger.ready && !ledger.hasPendingLedgerDeletion && ledger.sourceWorkspaceID == ledgerID))
        }
        return NavigationLink(title) {
            WorkingForm {
                if phase == .active, current?.scope == access.scope, authorized.authorized() {
                    AdultHomeSummaryPreference(kind: kind, access: authorized, ledgerID: ledgerID)
                } else {
                    Text(helpText("Open your private pantry to change the Use soon widget. Open Tonight to change the dinner widget. In each, choose Show on my Home Screen."))
                }
            }.navigationTitle(title)
        }.accessibilityIdentifier("help.widget." + kind.rawValue)
    }
}

private struct MembershipHelpAccess: View {
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var membership: MembershipCoordinator
    @Environment(\.guardianChildCoordinator) private var child

    var body: some View {
        if household.canOpenMembership && child?.presented != true {
            if let model = membership.model(for: household.membershipSession) {
                MembershipHelpControls(model: model)
            } else if household.membershipSession == nil {
                Text(helpText("Open Household membership to see the annual App Store price when available."))
                    .accessibilityIdentifier("help.membershipPriceGuidance")
            } else {
                Text(helpText("Open Household membership to check your current access."))
            }
            NavigationLink(tr("Household membership")) { MembershipEntryView(household: household, origin: .help) }
                .accessibilityIdentifier("help.openMembership")
        }
    }
}

private struct MembershipHelpControls: View {
    @ObservedObject var model: MembershipModel

    var body: some View {
        if model.displayedAnnualOffer?.canQuoteNewSubscription(contact: model.renewalContactFailed ? nil : model.renewalContact,
                                                            verifiedSandbox: model.verifiedSandboxRenewal) == true {
            Text(helpText("Open Household membership to see the App Store price and renewal period for this offer."))
        }
        if model.showsPurchaserControls {
            Text(helpText("Already paid? Open Household membership and choose Restore Purchases using the Apple account that bought it."))
        } else {
            Text(helpText("Open Household membership to refresh your planning access. The adult who bought the subscription manages it."))
        }
    }
}

struct HelpPrivacyView: View {
    @EnvironmentObject private var household: HouseholdModel
    private let configuration = HelpConfiguration.fromBundle()
    var body: some View {
        WorkingForm {
            Section {
                Text(helpText("This iPhone stores your private lists, pantry inventory, dinners, comparisons, capture reviews and pickup records. Joining a household keeps them private. If you use iCloud Backup for this app, your backup may include records such as saved lists and comparisons."))
                Text(helpText("An export can include private notes and the names of people you shared with. Preview it before choosing a recipient."))
            } header: {
                Text(helpText("Your private workspace")).marketJournalTitle(.title2).textCase(nil)
            }
            Section(helpText("Policy and terms")) {
                if let name = configuration.operatorName {
                    LabeledContent(helpText("Operator"), value: name).accessibilityIdentifier("help.policy.operator")
                }
                Text(helpText("When Resend delivers a sign-in code, it processes the recipient’s email address and the message containing the code. If you email support, Cloudflare Email Routing forwards your address, message and any attachments to the operator’s Gmail inbox so the operator can respond."))
                Text(helpText("This guide describes the app’s data controls. The operator’s privacy policy and terms are separate pages."))
                if let url = configuration.privacyURL { Link(helpText("Privacy policy"), destination: url) }
                if let url = configuration.termsURL { Link(helpText("Terms of use"), destination: url) }
            }
            Section(helpText("When you connect or share")) {
                PrivateListSharingGuide()
                Text(helpText("Account sign-in sends account information to the identity provider. Explicit household actions send the account, request, shop, budget or instruction fields needed for that action. The service checks the household, role and shop permissions."))
            }
            Section(helpText("Reminders and feedback")) {
                Text(helpText("You can search the USDA FoodKeeper guide offline. In My Pantry, you can save a date to check food quality and choose a daily reminder. The reminder can appear on your Lock Screen. It asks you to open My Pantry and omits food names."))
                Text(helpText("Optional pickup feedback stays in your local pickup record. It is not sent to an analytics service. You can turn the prompt off in Settings and remove a saved response from its pickup."))
                Text(helpText("Optional household measurement is separate. With explicit consent, the service stores the response codes you review, the shop identity, eligible week and notice version, and can match membership status to study retention. Existing local feedback, grocery text, prices and member names are not sent. Manage or withdraw that consent in Settings."))
            }
            Section(helpText("Regional age checks")) {
                Text(helpText("If Apple requires an age range and the regional check is enabled, the app asks whether you’ll share it. The app uses the response on this iPhone to decide whether to open your workspace. It keeps the check result in memory and sends no age range to your household."))
            }
            Section(helpText("Sharing specific information")) {
                Text(helpText("If you report household content, the service records your reason, which item and version you reported, your member ID and the sender’s ID when known. You can submit the report without sharing the wording, or choose up to 1,000 characters for the review team to read. Reports expire after the period the operator sets for review. Blocking a sender in your household sends no message text."))
                Text(helpText("If last calls are available, the shopper can set a cutoff that eligible adults see in the app. The service records your response and whether you mute the invitation. Requests after the cutoff go to the next trip."))
                Text(helpText("If you request a private review of your authority to delete a child’s account, the service uses the details you provide to verify your request. It keeps a case number, account or enrollment references, status and dates. You can check the case and its expiry in Guardian controls. A separate deletion receipt confirms when the account has been erased."))
                Text(helpText("The household service saves a shopper’s question with the contributor’s request. When you save shared instructions for a cook, it stores the wording and your member ID. If you mark the instructions as sent, it also saves the recipient you entered and the time."))
                Text(helpText("When you confirm a receipt for the household pantry, adults with pantry access can see the store, purchase date, any reference you enter, and each selected line’s original wording, food, quantities, storage location and price if entered. The original file stays on this iPhone."))
                Text(helpText("When you choose Read recipe for a web link, this iPhone requests the page directly from the recipe website. The site sees the page address you requested, including any query parameters, your IP address and an identifier for the app’s recipe reader. A site the link redirects you to receives the same kinds of information."))
                Text(helpText("When you save a recipe in Household Tonight, you send its ingredients, portions, selected pantry batches and any reviewed restrictions or package details to the household service. Adults with pantry access can see the recipe title and ingredients when the meal appears as a suggestion."))
                Text(helpText("When you share a reaction to a meal you shopped for, the household service saves it with your member ID. For up to 90 days, Household Tonight can use your latest reaction to that version of the recipe to break ties between dinner suggestions for you. To withdraw your reactions, open Household pantry and choose Review my shared meal feedback."))
                Text(helpText("If the household receipt save is unconfirmed, this iPhone keeps a protected copy of the reviewed details. Check the household pantry before retrying the same change. Clearing the retry leaves any receipt the household already saved in place."))
                Text(helpText("A cook link exposes only its granted fields. A static message or exported file is a separate copy under the recipient’s control. Review the destination and private fields before sharing."))
                Text(helpText("If Apple tells Room in the Cart that a guardian withdrew permission for an App Store download, the service saves a receipt to recognize repeated notices. The receipt contains the notice ID, the time Apple signed it and whether it came from the live or test App Store. It contains no age range, download ID or household account."))
                Text(helpText("For annual subscriptions in Mexico, the purchasing adult can enable renewal emails in Household membership. Our email provider, Resend, processes that adult’s verified sign-in address and the renewal message to deliver the notice. Other household members cannot see the address or manage these emails. Manage or cancel the subscription with Apple."))
                Text(helpText("Apple handles subscription payment credentials. The app and household service use transaction evidence to deliver and restore membership; they do not receive your payment card or bank account number."))
            }
            Section(helpText("Photos and speech")) {
                Text(helpText("Saving a draft during line review keeps all recognized receipt text, including unselected lines, in protected storage on this iPhone. Saving a put-away draft keeps every line in that review, including lines you skip, along with the amounts and storage choices you entered. Finish or discard the draft to remove it. To view the original photo or PDF again, select it from its source."))
                Text(helpText("Ordinary dictation and photo text recognition run on this iPhone. Your private evidence photos are saved in protected local storage. Apple may retrieve a selected iCloud photo. You can include reviewed photos in an encrypted recovery file."))
                Text(helpText("If product references are available, an adult can choose to share a description, brand, size or barcode with the named shopper. When photo sharing is enabled separately, the service receives only the crop you review, without location metadata. An authorized moderator reviews it before the shopper can see it. You can remove a shared reference. Access expires within seven days."))
                Text(helpText("When online assistance is available, an authorized adult can review and send a selected excerpt, a cropped image or a separate voice recording to OpenAI through Room in the Cart. Listen to the recording or inspect the crop before sending. You can keep using the local editor."))
                Text(helpText("The household service counts online assistance requests for your account to enforce the daily limit. It also keeps a code for each request to prevent processing it twice. The service can remove these records once they are more than 24 hours old."))
                Text(helpText("Looking up a barcode in Open Food Facts sends the barcode, app version and the app’s support email to that service. It also sees your IP address. Its privacy policy says it keeps visitor IP addresses and logs for three years for security, technical analysis and measuring popularity. You can enter the product name and package size yourself."))
                Text(helpText("For optional online language help, review what will go to OpenAI through Room in the Cart. Depending on the task, this can include your wording, possible matches, or selected meal titles and reasons. For a FoodKeeper match, you share the label wording and the names and IDs of the guide entries shown. You choose whether to use a suggestion."))
            }
            Section(helpText("Export and deletion")) {
                Text(helpText("Open History, then Export or recover records to preview an export, recover a file or review local deletion. Removing local work does not remove copies you already saved or sent."))
                Text(helpText("Household account deletion has its own scope and status. Review it in household controls. Signing out or leaving a household is separate from deleting an account, and deleting an account does not cancel an Apple subscription. Manage that subscription through Apple."))
                Text(helpText("Deleting your account erases the household receipt lines you submitted. To prevent the same lines from being imported again, the service keeps receipt identification codes and the positions of the erased lines. These records omit the printed wording."))
                NavigationLink(helpText("Open household and account controls")) { HouseholdSettingsView(model: household) }
            }
        }.navigationTitle(helpText("Privacy and data"))
    }
}

struct HelpSupportView: View {
    @Environment(\.openURL) private var openURL
    @State private var emailUnavailable = false
    @State private var copiedAddress = false
    @AccessibilityFocusState private var emailRecoveryFocused: Bool
    private let configuration = HelpConfiguration.fromBundle()
    private let diagnostics = SupportDiagnostics(systemVersion: UIDevice.current.systemVersion,
        language: Bundle.main.preferredLocalizations.first ?? "unknown")
    var body: some View {
        WorkingForm {
            Section(helpText("Get help")) {
                Text(helpText("Describe the steps, what you expected and what happened. Leave out grocery details, budgets, names, receipts, sign-in codes and invitation links."))
                if let url = configuration.supportEmailURL, let address = configuration.supportEmailAddress {
                    Button {
                        openURL(url) { opened in
                            emailUnavailable = !opened
                            copiedAddress = false
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(helpText("Email support"))
                            Text(address).font(.subheadline).foregroundStyle(Theme.secondary)
                        }.frame(minHeight: 44)
                    }.accessibilityIdentifier("help.support.email")
                    if emailUnavailable {
                        Label(helpText("Couldn’t open an email app. Copy the address to use in another app."),
                              systemImage: "envelope.badge")
                            .accessibilityFocused($emailRecoveryFocused)
                            .onAppear { emailRecoveryFocused = true }
                        Button {
                            UIPasteboard.general.string = address
                            copiedAddress = true
                        } label: {
                            Label(helpText(copiedAddress ? "Email address copied" : "Copy email address"),
                                  systemImage: copiedAddress ? "checkmark" : "doc.on.doc")
                                .frame(minHeight: 44)
                        }.accessibilityIdentifier("help.support.copyEmail")
                    } else {
                        Text(helpText("Choose your email app and review the message before sending. No message is sent automatically."))
                    }
                }
                if let url = configuration.supportURL { Link(helpText("Open support"), destination: url).accessibilityIdentifier("help.support.open") }
                else if configuration.supportEmailURL == nil { Text(helpText("Online support is unavailable. You can read the help articles here or share your support summary.")) }
                NavigationLink(helpText("Read offline help")) { HelpCenterView() }
                FamilyPermissionGuideLink(title: GuardianCopy.text("Child permissions"))
            }
            Section(helpText("Review support summary")) {
                Text(helpText("This summary contains only the app version, build, iOS version, interface language, build environment and whether service and membership configuration are present. It contains no groceries, money, account or device identifiers, credentials, logs or photos."))
                Text(diagnostics.text).font(.caption.monospaced()).textSelection(.enabled)
                    .accessibilityIdentifier("help.support.summary")
                ShareLink(item: diagnostics.text) { Label(helpText("Share support summary"), systemImage: "square.and.arrow.up") }
                    .accessibilityIdentifier("help.support.share")
                Text(helpText("Nothing is sent automatically. Review the summary and choose its destination in the share sheet. A personal recovery file is a separate private export; support does not need it by default."))
            }
        }.navigationTitle(helpText("Support"))
    }
}

private struct AboutRoomInTheCartView: View {
    @State private var replay: BrandCartMotion.Cue?
    @State private var showingCaption = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                BrandCartMotion(cue: replay, kind: .aboutReplay)
                    .frame(width: 144, height: 144)
                    .accessibilityHidden(true)
                Text(verbatim: "Room in the Cart")
                    .marketJournalTitle(.largeTitle)
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Text(helpText("Version") + " " + version)
                        .foregroundStyle(Theme.secondary)
                }
                if reduceMotion {
                    DisclosureGroup(helpText("View cart illustration"), isExpanded: $showingCaption) {
                        Text(helpText("A pale pear rests behind the rim of a plum cart with two wheels."))
                    }
                    .disclosureGroupStyle(LabeledFormDisclosureStyle(label: helpText("View cart illustration"), identifier: "about.viewIllustration"))
                } else {
                    Button { replay = .init() } label: {
                        Label(helpText("Replay the pear"), systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(PrimaryAction())
                    .accessibilityIdentifier("about.replay")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .workingSurface()
        .navigationTitle(helpText("About"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(ht("Done")) { dismiss() }.accessibilityIdentifier("about.done")
            }
        }
        .onChange(of: phase) { _, value in if value != .active { replay = nil } }
        .onChange(of: reduceMotion) { _, value in if value { replay = nil } }
        .onDisappear { replay = nil }
    }
}
