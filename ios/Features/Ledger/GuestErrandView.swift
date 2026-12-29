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
    @Environment(\.scenePhase) private var scene
    @State private var visible = false
    @State private var refresh = GuestErrandRefresh()
    @State private var partials: [UUID: String] = [:]
    @State private var noneFound: Set<UUID> = []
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

    private var foreground: Bool { visible && scene == .active && current }
    private var waitingRevision: UUID? {
        guard foreground, let ticket, !refresh.paused, answers == nil,
              ticket.revision == model.shop?.revisionID else { return nil }
        return ticket.revision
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
        .task(id: waitingRevision) { await refreshWhileWaiting() }
        .onDisappear { visible = false }
        .onChange(of: current) { _, allowed in
            if allowed { loadTicket() } else { resetReview() }
        }
        .onAppear {
            visible = true
            loadTicket()
        }
    }

    private func refreshWhileWaiting() async {
        guard let ticket, waitingRevision != nil else { return }
        while refresh.enabled && ticket.expires > Date() {
            do { try await Task.sleep(for: .seconds(GuestErrandRefresh.interval)) }
            catch { return }
            guard !Task.isCancelled, self.ticket == ticket, waitingRevision == ticket.revision else { return }
            if refresh.reserve(visible: foreground, waiting: answers == nil, busy: busy, expires: ticket.expires, now: Date()) {
                await perform(.review, ticket)
            }
        }
    }

    private func loadTicket() {
        guard current else { return }
        do {
            let stored = try vault.current()
            if stored != ticket { resetReview() }
            ticket = stored
        } catch {
            resetReview()
            status = errandText("Unlock this iPhone and try again.")
        }
    }

    @ViewBuilder private func active(_ ticket: GuestErrandTicket, now: Date) -> some View {
        if ticket.expires <= now {
            Text(errandText("Time is up. Check the link to confirm it has closed."))
        } else if let items = preview(ticket.revision, ticket.ids) {
            Section {
                Text(ticket.expires, style: .time)
            } header: { Text(errandText("Expires at")) }
            if let answers, answers.count == items.count {
                replyRows(answers, ticket: ticket, items: items)
            } else {
                Text(errandText(refresh.enabled
                    ? "Checking every 30 seconds while this screen is open, up to ten times."
                    : "Automatic checks stopped. Check for a reply when you’re ready."))
                    .font(.footnote)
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
        if answers == nil || ticket.expires <= now {
            Button(errandText("Check for a reply")) { Task { await perform(.review, ticket) } }.disabled(busy)
        }
    }

    @ViewBuilder private func replyRows(_ answers: [GuestErrandAnswer], ticket: GuestErrandTicket, items: [GuestErrandItem]) -> some View {
        let packages = model.shop?.itemPackages ?? [:]
        let valid = items.indices.allSatisfy { index in
            let id = ticket.ids[index]
            guard let input = partials[id] else { return true }
            return GuestErrandPartial(items[index], packages: packages[id] ?? [])?.preview(input) != nil
        }
        Text(errandText("Select the items you want to check off. If your helper found less, ask how much. Enter that amount here only after you confirm it."))
        ForEach(items.indices, id: \.self) { index in
            let id = ticket.ids[index]
            let item = items[index]
            switch answers[index] {
            case .found:
                Toggle(isOn: Binding(get: { selected.contains(id) }, set: { on in
                    if on { selected.insert(id) } else { selected.remove(id) }
                })) { Text(verbatim: item.label + " · " + errandText("Found")) }
            case .short:
                shortRow(item, id: id, partial: GuestErrandPartial(item, packages: packages[id] ?? []))
            case .skipped:
                Text(verbatim: item.label + " · " + errandText("Skipped"))
            }
        }.disabled(!writable || busy)
        if selected.isEmpty && partials.isEmpty {
            Button(errandText("Close reply without changing the list")) {
                Task { await perform(.accept, ticket, closeOnly: true) }
            }.disabled(busy || model.hasPendingSave || model.saving)
            .accessibilityIdentifier("guestErrand.closeUnchanged")
        } else {
            Button(errandText("Save picks and close reply")) {
                Task { await perform(.accept, ticket) }
            }.disabled(!valid || !writable || busy)
            .accessibilityIdentifier("guestErrand.savePicks")
        }
    }

    private enum ShortChoice { case open, none, part }

    @ViewBuilder private func shortRow(_ item: GuestErrandItem, id: UUID, partial: GuestErrandPartial?) -> some View {
        let choice = Binding<ShortChoice>(get: {
            if partials[id] != nil { return .part }
            return noneFound.contains(id) ? .none : .open
        }, set: { value in
            if value == .none { noneFound.insert(id) } else { noneFound.remove(id) }
            if value == .part { partials[id] = partials[id] ?? "" } else { partials[id] = nil }
        })
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: item.label + " · " + errandText("Short")).font(.headline)
            Picker(errandText("You confirmed"), selection: choice) {
                Text(errandText("Leave open")).tag(ShortChoice.open)
                Text(errandText("None found")).tag(ShortChoice.none)
                if partial != nil { Text(errandText("Part found")).tag(ShortChoice.part) }
            }
            .pickerStyle(.menu)
            .accessibilityLabel(Text(verbatim: item.name + " · " + errandText("You confirmed")))
            if let partial, let input = partials[id] {
                let title = tripFormat("Amount picked (%@)", partial.unit)
                if case .measured(let measure) = partial, let note = measure.packNote {
                    Text(verbatim: note).font(.footnote)
                }
                WorkingField(title) {
                    TextField(title, text: Binding(get: { partials[id] ?? "" }, set: { partials[id] = $0 }))
                        .textFieldStyle(WorkingInputStyle()).keyboardType(.numbersAndPunctuation)
                        .accessibilityLabel(Text(verbatim: item.name + " · " + title))
                        .accessibilityIdentifier("guestErrand.partial." + id.uuidString)
                }
                if let review = partial.preview(input) {
                    LabeledContent(errandText("Picked up"), value: review.picked)
                    LabeledContent(errandText("Still needed"), value: review.remaining)
                        .font(.body.weight(.semibold)).accessibilityIdentifier("guestErrand.remaining")
                } else {
                    Text(errandText("Enter less than the requested amount and more than zero. Count items and packs in whole numbers."))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                }
            } else if partial == nil {
                Text(errandText("This item stays open. Review the quantity in your list.")).font(.footnote)
            }
        }
    }

    private func create(_ items: [GuestErrandItem]) async {
        guard !busy, foreground, writable, preview(revision, ids) == items else { return }
        busy = true
        defer { busy = false }
        status = nil
        do {
            guard try vault.current() == nil else { ticket = try vault.current(); return }
            let owner = try GuestErrandClient.ownerKey()
            let reply = try await client.send(.create, .init(owner: owner, reviewed: true, items: items))
            guard let key = reply.guest, key.count == 64, key.allSatisfy({ $0.isHexDigit && $0.isASCII }),
                  let expires = reply.expires, expires > Date().timeIntervalSince1970, foreground, writable,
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
        partials = [:]
        noneFound = []
        refresh = GuestErrandRefresh()
        status = nil
    }

    private func perform(_ action: GuestErrandClient.Action, _ ticket: GuestErrandTicket, closeOnly: Bool = false) async {
        guard !busy, foreground, !Task.isCancelled, self.ticket == ticket else { return }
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
                if closeOnly { try await closeUnchanged(ticket) }
                else { try await accept(ticket) }
                return
            }
            if action == .review && ticket.expires <= Date() { throw GuestErrandError.ended }
            let reply = try await client.send(action, .init(owner: ticket.owner))
            guard current, self.ticket == ticket, try vault.current() == ticket else { return }
            switch action {
            case .review:
                guard foreground, !Task.isCancelled else { return }
                if let values = try ticket.review(reply) {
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
            guard current, self.ticket == ticket else { return }
            try? clear(ticket)
            status = errandText("This link has expired or closed. Your list is unchanged.")
        } catch {
            guard foreground, !Task.isCancelled, self.ticket == ticket else { return }
            refresh.pause()
            status = errandText("Couldn’t confirm the link status. Check your connection and try again.")
        }
    }

    /// The v1 accept operation compares the immutable answers atomically.
    /// With no local changes, there is no ledger write to authorize or retry.
    private func closeUnchanged(_ ticket: GuestErrandTicket) async throws {
        guard let answers, selected.isEmpty, partials.isEmpty, ticket.expires > Date(),
              !model.saving, !model.hasPendingSave, preview(ticket.revision, ticket.ids) != nil else { return }
        let reply = try await client.send(.accept, ticket.closeCommand(answers))
        guard current, self.ticket == ticket, reply.closed == true else { throw GuestErrandError.inaccessible }
        try clear(ticket)
        status = errandText("Reply closed. Your list is unchanged.")
    }

    private func accept(_ ticket: GuestErrandTicket) async throws {
        guard let answers, !selected.isEmpty || !partials.isEmpty else { return }
        let chosen = selected
        let amounts = partials
        // LedgerModel calls this again during its own save and on retries. Its
        // own saving/pending flags are expected to be true at that point.
        let authorized: @MainActor () -> Bool = {
            editable && ticket.expires > Date() && (try? vault.current()) == ticket
        }
        let maySave: @MainActor () -> Bool = {
            authorized() && preview(ticket.revision, ticket.ids) != nil
        }
        let result = try await GuestErrandAcceptance.run(reviewed: answers, canApply: {
            foreground && writable && self.ticket == ticket && maySave()
        }, read: {
            let reply = try await client.send(.review, .init(owner: ticket.owner))
            return try ticket.review(reply)
        }, save: {
            await model.editShop(key: "guest-errand-" + ticket.revision.uuidString, shopID: vault.shop,
                                 authorize: maySave) { shop in
                let excluded = pantry.status(in: shop, ledger: model).excludedFromBuying
                try ticket.apply(answers, selected: chosen, partials: amounts, in: &shop, excluding: excluded)
            }
        }, close: {
            guard writable, authorized() else { throw GuestErrandError.inaccessible }
            do {
                let reply = try await client.send(.accept, ticket.closeCommand(answers))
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
        case .applied: status = errandText("Picks saved. Any remaining amounts stay on the list.")
        case .appliedNeedsClose: status = errandText("Items saved. Withdraw the link to discard the reply.")
        }
    }
}
