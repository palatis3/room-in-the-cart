import SwiftUI
import CoreDomain

func errandText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "GuestErrand")
}

struct GuestErrandView: View {
    @ObservedObject var model: LedgerModel
    @State private var vault: GuestErrandVault
    @State private var revision: UUID
    @State private var ids: [UUID]
    @Environment(\.shoppingListAuthorization) private var authorize
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var pickup: PickupModel
    private var pantry = ShoppingDinnerPantry()
    @State private var ticket: GuestErrandTicket?
    @State private var link: URL?
    @State private var answers: [GuestErrandAnswer]?
    @State private var selected: Set<UUID> = []
    @State private var busy = false
    @State private var status: String?

    init(model: LedgerModel, vault: GuestErrandVault, revision: UUID, ids: [UUID]) {
        self.model = model
        _vault = State(initialValue: vault)
        _revision = State(initialValue: revision)
        _ids = State(initialValue: ids)
    }

    private var current: Bool {
        authorize() && !model.isRecoveredCopy && !household.guardianChildOnly && household.projection?.grantId == nil
            && model.sourceWorkspaceID == vault.workspace && model.shop?.id == vault.shop
            && CapturePrivateIdentity.current(access: access, household: household)?.mealFeedbackOwner == vault.persona
    }
    // Revocation and review remain available to the original adult on a frozen
    // trip. Only publishing, sharing and applying require edit authority.
    private var editable: Bool {
        current && pickup.canEditPrivateShoppingList(vault.shop) && !model.hasPendingPantryProjection
    }
    private var writable: Bool { editable && !model.saving && !model.hasPendingSave }
    private var client: GuestErrandClient { GuestErrandClient(origin: vault.origin) }

    private func preview(_ revision: UUID, _ ids: [UUID]) -> [GuestErrandItem]? {
        guard current, let shop = model.shop, shop.revisionID == revision else { return nil }
        let excluded = pantry.status(in: shop, ledger: model).excludedFromBuying
        return GuestErrandItem.preview(in: shop, ids: ids, excluding: excluded)
    }

    var body: some View {
        WorkingForm {
            if current {
                if let status { Text(verbatim: status).accessibilityIdentifier("guestErrand.status") }
                if busy { ProgressView() }
                if let ticket {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        active(ticket, now: context.date)
                    }
                    Button(errandText("Withdraw link and discard reply"), role: .destructive) {
                        Task { await perform(.revoke, ticket) }
                    }.disabled(busy)
                } else if let items = preview(revision, ids) {
                    Section(errandText("Only these groceries will be shared")) {
                        ForEach(items.indices, id: \.self) { index in Text(verbatim: items[index].label) }
                    }
                    Text(errandText("Room will receive these names and amounts. Anyone with the link, including someone it’s forwarded to, can see them and send one reply. The link expires in one hour."))
                    Text(errandText("Come back here on this iPhone to check or withdraw it. Withdrawing can’t erase copies someone already made. No changes reach your list until you approve them."))
                    Button(errandText("Create one-hour link")) {
                        Task { await create(items) }
                    }.buttonStyle(PrimaryAction()).disabled(!writable || busy)
                } else {
                    Text(errandText("Go back and select 1–12 common groceries. Custom names, restrictions, partial picks and unresolved amounts stay private."))
                }
                if model.hasPendingSave || model.error != nil { LedgerSaveStatus(model: model) }
            }
        }
        .privacySensitive()
        .navigationTitle(errandText("Helper link"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard current else { return }
            do {
                let stored = try vault.current()
                if stored != ticket { resetReview() }
                ticket = stored
            }
            catch { status = errandText("Unlock this iPhone and try again.") }
        }
    }

    @ViewBuilder private func active(_ ticket: GuestErrandTicket, now: Date) -> some View {
        if ticket.expires <= now {
            Text(errandText("Time is up. Check the link to confirm it has closed."))
        } else if let items = preview(ticket.revision, ticket.ids) {
            Section {
                Text(ticket.expires, style: .time)
            } header: { Text(errandText("Expires at")) }
            if let answers {
                Text(errandText("Confirm what the helper picked up. Only the Found items you select will be checked off. All other items stay open."))
                ForEach(items.indices, id: \.self) { index in
                    let id = ticket.ids[index]
                    let label = items[index].label
                    switch answers[index] {
                    case .found:
                        Toggle(isOn: Binding(get: { selected.contains(id) }, set: { on in
                            if on { selected.insert(id) } else { selected.remove(id) }
                        })) { Text(verbatim: label + " · " + errandText("Found")) }
                        .disabled(busy)
                    case .short: Text(verbatim: label + " · " + errandText("Short"))
                    case .skipped: Text(verbatim: label + " · " + errandText("Skipped"))
                    }
                }
                Button(errandText("Check selected items and close")) {
                    Task { await perform(.accept, ticket) }
                }.disabled(selected.isEmpty || !writable || busy)
            } else {
                ForEach(items.indices, id: \.self) { index in Text(verbatim: items[index].label) }
                if let link {
                    ShareLink(item: link) { Label(errandText("Share helper link"), systemImage: "square.and.arrow.up") }
                        .disabled(busy || !writable)
                } else {
                    Text(errandText("The share link is shown only when created. Withdraw this one before sending a new link."))
                }
            }
        } else {
            Text(errandText("The list changed. Withdraw this link and review the groceries again."))
        }
        Button(errandText("Check for a reply")) { Task { await perform(.review, ticket) } }.disabled(busy)
    }

    private func create(_ items: [GuestErrandItem]) async {
        guard !busy, writable, preview(revision, ids) == items else { return }
        busy = true
        defer { busy = false }
        status = nil
        do {
            guard try vault.current() == nil else { ticket = try vault.current(); return }
            let owner = try GuestErrandClient.ownerKey()
            let reply = try await client.send(.create, .init(owner: owner, reviewed: true, items: items))
            guard let key = reply.guest, key.count == 64, key.allSatisfy({ $0.isHexDigit && $0.isASCII }),
                  let expires = reply.expires, expires > Date().timeIntervalSince1970, writable,
                  preview(revision, ids) == items else {
                _ = try? await client.send(.revoke, .init(owner: owner))
                throw GuestErrandError.inaccessible
            }
            let created = GuestErrandTicket(owner: owner, revision: revision, ids: ids, expires: Date(timeIntervalSince1970: expires))
            do { try vault.save(created) }
            catch {
                _ = try? await client.send(.revoke, .init(owner: owner))
                throw error
            }
            ticket = created
            link = URL(string: vault.origin.absoluteString + "/v1/errand#" + key)
        } catch { status = errandText("No link to share. Check your connection or try later.") }
    }

    private func clear(_ ticket: GuestErrandTicket) throws {
        try vault.remove(ticket)
        resetReview()
    }

    private func resetReview() {
        self.ticket = nil
        link = nil
        answers = nil
        selected = []
    }

    private func perform(_ action: GuestErrandClient.Action, _ ticket: GuestErrandTicket) async {
        guard !busy, current, self.ticket == ticket else { return }
        busy = true
        defer { busy = false }
        status = nil
        do {
            guard try vault.current() == ticket else {
                resetReview()
                status = errandText("This link has expired or closed. Your list is unchanged.")
                return
            }
            if action == .accept {
                try await accept(ticket)
                return
            }
            let reply = try await client.send(action, .init(owner: ticket.owner))
            guard current, try vault.current() == ticket else { return }
            switch action {
            case .review:
                if let values = reply.answers {
                    guard values.count == ticket.ids.count else { throw GuestErrandError.inaccessible }
                    link = nil
                    answers = values
                } else { status = errandText("No reply yet.") }
            case .revoke:
                guard reply.closed == true else { throw GuestErrandError.inaccessible }
                try clear(ticket)
                status = errandText("Link withdrawn. Your list is unchanged.")
            case .accept, .create: return
            }
        } catch GuestErrandError.ended {
            guard current else { return }
            try? clear(ticket)
            status = errandText("This link has expired or closed. Your list is unchanged.")
        } catch { status = errandText("Couldn’t confirm the link status. Check your connection and try again.") }
    }

    private func accept(_ ticket: GuestErrandTicket) async throws {
        guard let answers, !selected.isEmpty else { return }
        let chosen = selected
        // LedgerModel calls this again during its own save and on retries. Its
        // own saving/pending flags are expected to be true at that point.
        let authorized: @MainActor () -> Bool = {
            editable && ticket.expires > Date() && (try? vault.current()) == ticket
        }
        let result = try await GuestErrandAcceptance.run(reviewed: answers, canApply: {
            writable && authorized() && preview(ticket.revision, ticket.ids) != nil
        }, read: {
            try await client.send(.review, .init(owner: ticket.owner)).answers
        }, save: {
            await model.editShop(key: "guest-errand-" + ticket.revision.uuidString, shopID: vault.shop,
                                 authorize: authorized) { shop in
                let excluded = pantry.status(in: shop, ledger: model).excludedFromBuying
                try ticket.apply(answers, selected: chosen, in: &shop, excluding: excluded)
            }
        }, close: {
            guard writable, authorized() else { throw GuestErrandError.inaccessible }
            do {
                let reply = try await client.send(.accept, .init(owner: ticket.owner, answers: answers))
                guard reply.closed == true else { throw GuestErrandError.inaccessible }
            } catch GuestErrandError.ended {
                // The local commit succeeded just as the link expired.
            }
            guard current else { throw GuestErrandError.inaccessible }
            try clear(ticket)
        })
        guard current else { return }
        switch result {
        case .unchanged: status = errandText("Couldn’t finish saving. Review the list and retry before the link expires.")
        case .applied: status = errandText("Selected groceries checked off.")
        case .appliedNeedsClose: status = errandText("Items saved. Withdraw the link to discard the reply.")
        }
    }
}
