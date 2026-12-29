import HouseholdClient
import SwiftUI

/// The automatic shelf and all recipe checks run on the device. This separate,
/// voluntary ranking step is unavailable until both release switches are on.
@MainActor struct PantryIdeaAssistance<LocalActions: View>: View {
    @ObservedObject var model: TonightMealModel
    let current: () -> Bool
    let open: (UUID) -> Void
    @ViewBuilder let localActions: () -> LocalActions
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene
    @Environment(\.pantryDigestAccess) private var pantry
    @Environment(\.locale) private var locale
    @State private var availableFor: Gate?
    // Section rows are created lazily. The presented sheet must consult the
    // current visit even if its presenter was rendered before the button tap.
    @StateObject private var session = ReviewSession()

    @MainActor private final class ReviewSession: ObservableObject {
        @Published var presented: Visit?
    }

    private struct Gate: Equatable {
        let adult: CapturePrivateIdentity
        let generation: UUID
        let scope: ReceiptAssistanceScope?
        let preview: Bool
    }
    private struct Visit: Identifiable {
        let id = UUID()
        let gate: Gate
        let input: TonightMealModel.Input
        let options: PantryIdeaRequest.Selection
        let whole: WholePantryMeals?
        let pantry: PantryDigestAccess
    }
    private var localAccess: PantryDigestAccess? {
        guard let pantry, pantry.scope.origin == model.input?.basis.originID,
              scene == .active, UIApplication.shared.applicationState == .active,
              !household.guardianChildOnly, !model.busy, !model.failed, current(), pantry.authorized()
        else { return nil }
        return pantry
    }
    private var gate: Gate? {
        guard localAccess != nil,
              UIApplication.shared.isProtectedDataAvailable, !household.guardianChildOnly,
              child?.presented != true, household.projection?.grantId == nil, current(),
              let adult = CapturePrivateIdentity.current(access: access, household: household)
        else { return nil }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--preview-pantry-ideas") ||
            ProcessInfo.processInfo.arguments.contains("--preview-whole-pantry") {
            return Gate(adult: adult, generation: household.generation, scope: nil, preview: true)
        }
        #endif
        guard PantryIdeaRequest.onlineAllowed(setting: Bundle.main.object(forInfoDictionaryKey: "PantryIdeasOnline")),
              let subject = adult.subject, let house = adult.householdID, let member = adult.memberID,
              household.service != nil else { return nil }
        return Gate(adult: adult, generation: household.generation,
            scope: .init(subject: subject, householdID: house, memberID: member, shopID: household.projection?.shopId),
            preview: false)
    }
    private var selection: PantryIdeaRequest.Selection? {
        let language = locale.language.languageCode?.identifier == "es" ? "es" : "en"
        if let existing = PantryIdeaRequest.selection(model, locale: language) { return existing }
        // New combinations can be useful even when the bundled catalog has no match.
        return .init(locale: language, options: [])
    }
    private func whole(_ options: PantryIdeaRequest.Selection) -> WholePantryMeals? {
        WholePantryMeals.snapshot(model, locale: options.locale, recipes: options.options)
    }
    private var legacyPreview: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--preview-pantry-ideas")
        #else
        return false
        #endif
    }
    private func valid(_ visit: Visit) -> Bool {
        session.presented?.id == visit.id && visit.pantry.authorized() && gate == visit.gate && model.input == visit.input && selection == visit.options &&
            (visit.whole == nil || whole(visit.options) == visit.whole)
    }

    var body: some View {
        let identity = gate
        localActions()
        .task(id: identity) {
            guard identity != availableFor else { return }
            availableFor = nil
            guard let identity else { return }
            if identity.preview { availableFor = identity; return }
            guard let service = household.service, let scope = identity.scope,
                  (try? await service.languageAssistanceAvailable(purpose: WholePantryMeals.purpose, scope: scope)) == true,
                  identity == gate, !Task.isCancelled else { return }
            availableFor = identity
        }
        .onChange(of: identity) { _, new in
            if session.presented?.gate != new { session.presented = nil }
        }
        .onChange(of: model.input) { _, new in
            if session.presented?.input != new { session.presented = nil }
        }
        .sheet(item: $session.presented) { visit in
            if let snapshot = visit.whole {
                WholePantryReview(snapshot: snapshot, preview: visit.gate.preview, access: visit.pantry, authorized: { valid(visit) },
                    send: { payload in
                        guard valid(visit) else { throw PantryIdeaRequest.Failure.expired }
                        #if DEBUG
                        if visit.gate.preview {
                            return .init(version: 3, requestID: payload.requestID,
                                dishes: snapshot.matches(payload.foods).prefix(3).map(\.code),
                                ideas: [.init(style: .bowl, foods: [0, 1])])
                        }
                        #endif
                        guard !visit.gate.preview, let service = household.service, let scope = visit.gate.scope
                        else { throw PantryIdeaRequest.Failure.invalid }
                        return try await service.languageSuggestion(purpose: WholePantryMeals.purpose,
                            body: JSONEncoder().encode(payload), scope: scope)
                    }, open: { choice in
                        guard valid(visit), visit.options.options.contains(choice) else { return }
                        session.presented = nil
                        open(choice.id)
                    })
            } else {
            PantryIdeaReview(options: visit.options, preview: visit.gate.preview, authorized: { valid(visit) },
                send: { payload in
                    guard valid(visit) else { throw PantryIdeaRequest.Failure.expired }
                    #if DEBUG
                    if visit.gate.preview {
                        let dishes = visit.options.matches(Set(payload.ingredients)).prefix(3).map(\.code)
                        return .init(requestID: payload.requestID, dishes: dishes)
                    }
                    #endif
                    guard !visit.gate.preview, let service = household.service, let scope = visit.gate.scope
                    else { throw PantryIdeaRequest.Failure.invalid }
                    return try await service.languageSuggestion(purpose: PantryIdeaRequest.purpose,
                        body: JSONEncoder().encode(payload), scope: scope)
                }, open: { choice in
                    guard valid(visit), visit.options.options.contains(choice) else { return }
                    session.presented = nil
                    open(choice.id)
                })
            }
        }
        // Saved drafts do not depend on the online build flag or on a new request.
        if let local = localAccess, let input = model.input {
            let generation = household.generation
            SavedMealIdeasLink(model: model, access: local, current: {
                generation == household.generation && local.authorized() &&
                    localAccess?.scope == local.scope && model.input == input
            })
        }
        if let identity, identity == availableFor, let options = selection, let input = model.input,
           legacyPreview ? !options.options.isEmpty : whole(options) != nil {
            Section {
                Button {
                    guard gate == identity, let pantry = localAccess, selection == options, model.input == input else { return }
                    let allFoods = legacyPreview ? nil : whole(options)
                    guard legacyPreview || allFoods != nil else { return }
                    session.presented = Visit(gate: identity, input: input, options: options, whole: allFoods, pantry: pantry)
                } label: {
                    WorkingRouteLabel(pantryText(identity.preview ? "Preview meal ranking on this iPhone" : "Get ideas from my whole kitchen"),
                        detail: pantryText(identity.preview ? "Local example. Nothing is sent." : "Optional. Review exactly what you’ll share first."),
                        systemImage: "list.number")
                }.accessibilityIdentifier("pantryIdeas.choose")
            }
        }
    }
}

@MainActor private struct PantryIdeaReview: View {
    let options: PantryIdeaRequest.Selection
    let preview: Bool
    let authorized: () -> Bool
    let send: (PantryIdeaRequest.Payload) async throws -> PantryIdeaRequest.Reply
    let open: (PantryIdeaRequest.Option) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var selected: Set<String> = []
    @State private var reviewedAt: Date?
    @State private var task: Task<Void, Never>?
    @State private var results: [PantryIdeaRequest.Option]?
    @State private var failed = false
    @State private var attempt = UUID()
    @State private var closed = false

    private var active: Bool { !closed && scene == .active && authorized() }

    var body: some View {
        NavigationStack {
            WorkingForm {
                if !active {
                    Text(pantryText("Your pantry changed. Return to the latest dinner ideas."))
                } else if let results {
                    Section(pantryText(preview ? "Local example" : "OpenAI suggestions")) {
                        if results.isEmpty {
                            Text(pantryText("No match for that combination. Your other dinner ideas are still here."))
                        } else {
                            Text(pantryText("Check ingredients and amounts before cooking."))
                                .foregroundStyle(Theme.secondary)
                            ForEach(results) { result in
                                Button { if active { open(result) } } label: {
                                    WorkingRouteLabel(result.title, systemImage: "fork.knife")
                                }.accessibilityIdentifier("pantryIdeas.result." + result.code)
                            }
                        }
                    }
                } else if failed {
                    Text(pantryText("Couldn’t get suggestions. Your on-device dinner ideas are still available."))
                } else {
                    selectionSection
                }
                Button(pantryText("Back to on-device ideas")) { close() }.accessibilityIdentifier("pantryIdeas.back")
            }
            .navigationTitle(pantryText(preview ? "Local example" : "Optional meal ideas"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(pantryText("Cancel")) { close() }
                }
            }
            .privacySensitive()
        }
        .onChange(of: scene) { _, phase in if phase != .active { close() } }
        .onDisappear { clear() }
    }

    @ViewBuilder private var selectionSection: some View {
        let reviewing = reviewedAt != nil
        Section {
            Text(pantryText(preview ? "This example stays on this iPhone. No request will be sent."
                : "OpenAI will rank dinner ideas using only the ingredient codes you choose and the language shown. No amounts, places, photos or account details are shared."))
            LabeledContent(pantryText("Language"), value: options.locale == "es" ? "Español (es)" : "English (en)")
            ForEach((reviewing ? selected : options.offered).sorted(), id: \.self) { token in
                if let title = PantryIdeaRequest.terms[token] {
                    let label = VStack(alignment: .leading, spacing: 4) {
                        Text(pantryText(title)).font(.headline)
                        Text(verbatim: token).font(.footnote.monospaced()).foregroundStyle(Theme.secondary)
                    }.fixedSize(horizontal: false, vertical: true)
                    if reviewing { label.accessibilityElement(children: .combine) }
                    else {
                        Toggle(isOn: Binding(get: { selected.contains(token) }, set: { enabled in
                            guard reviewedAt == nil, task == nil else { return }
                            if enabled && selected.count < 8 { selected.insert(token) }
                            else if !enabled { selected.remove(token) }
                        })) { label }
                        .disabled(!selected.contains(token) && selected.count >= 8)
                        .accessibilityIdentifier("pantryIdeas.select." + token)
                    }
                }
            }
            if reviewing {
                if task != nil { ProgressView(pantryText("Finding dinner ideas…")) }
                else {
                    Button(pantryText(preview ? "Run local example" : "Send to OpenAI")) { submit() }
                        .buttonStyle(PrimaryAction()).accessibilityIdentifier("pantryIdeas.send")
                    Button(pantryText("Edit selection")) { reviewedAt = nil }
                }
            } else {
                if selected.count >= 2 && options.matches(selected).isEmpty {
                    Text(pantryText("Choose two ingredients that appear in the same dinner."))
                }
                Button(pantryText("Review selection")) { reviewedAt = Date() }.buttonStyle(PrimaryAction())
                    .disabled(options.matches(selected).isEmpty).accessibilityIdentifier("pantryIdeas.review")
            }
        } header: {
            Text(pantryText(reviewing ? "Check your selection" : "Choose 2 to 8 ingredients"))
        }
    }

    private func submit() {
        guard active, task == nil, let reviewedAt else { return }
        let now = Date()
        guard (0...300).contains(now.timeIntervalSince(reviewedAt)),
              let payload = try? options.makePayload(selected, consent: true, now: now)
        else { self.reviewedAt = nil; return }
        let token = UUID()
        attempt = token
        task = Task { @MainActor in
            defer { if token == attempt { task = nil } }
            guard active, !Task.isCancelled, token == attempt else { return }
            do {
                let response = try await options.rank(payload, current: { active && token == attempt }, send: send)
                guard active, !Task.isCancelled, token == attempt else { return }
                results = response
            } catch {
                if active, !Task.isCancelled, token == attempt { failed = true }
            }
        }
    }
    private func clear() {
        closed = true
        attempt = UUID()
        task?.cancel()
        task = nil
        selected = []
        reviewedAt = nil
        results = nil
    }
    private func close() { clear(); dismiss() }
}
