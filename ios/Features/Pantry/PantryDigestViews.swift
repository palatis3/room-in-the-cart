import SwiftUI
import Combine
import CoreDomain
import DeviceSurfaces

extension NotificationCenter {
    /// System clock changes can arrive on a worker thread. Deliver on main before SwiftUI subscribes to the output.
    func pantryClockChanges(for name: Notification.Name) -> Publishers.ReceiveOn<Publisher, DispatchQueue> {
        publisher(for: name).receive(on: DispatchQueue.main)
    }
}

struct PantryDigestAccess {
    let scope: PantryDigestScope
    let authorized: @MainActor () -> Bool
    /// Permits a progress indicator only. All data reads and writes use authorized.
    let awaitingSnapshot: @MainActor () -> Bool
    /// Keeps navigation mounted under the privacy cover during a matching system prompt.
    let retainsPresentation: @MainActor () -> Bool

    init(scope: PantryDigestScope, snapshotIsCurrent: @escaping @MainActor () -> Bool = { true },
         retainsPresentation: @escaping @MainActor () -> Bool = { false },
         authorized sameOwner: @escaping @MainActor () -> Bool) {
        self.scope = scope
        authorized = { sameOwner() && snapshotIsCurrent() }
        awaitingSnapshot = { sameOwner() && !snapshotIsCurrent() }
        self.retainsPresentation = retainsPresentation
    }

    @MainActor func canPresent() -> Bool { authorized() || retainsPresentation() }
}
struct PantryDigestPermissionPrompt {
    let scope: PantryDigestScope
    let present: PantryNotificationPresenter

    func presenter(for origin: UUID?) -> PantryNotificationPresenter? {
        scope.origin == origin ? present : nil
    }
}
private struct PantryDigestPermissionPromptKey: EnvironmentKey {
    static let defaultValue: PantryDigestPermissionPrompt? = nil
}
extension EnvironmentValues {
    var pantryDigestPermissionPrompt: PantryDigestPermissionPrompt? {
        get { self[PantryDigestPermissionPromptKey.self] }
        set { self[PantryDigestPermissionPromptKey.self] = newValue }
    }
}
private struct PantryDigestAccessKey: EnvironmentKey { static let defaultValue: PantryDigestAccess? = nil }
extension EnvironmentValues {
    var pantryDigestAccess: PantryDigestAccess? {
        get { self[PantryDigestAccessKey.self] }
        set { self[PantryDigestAccessKey.self] = newValue }
    }
}

extension PantryDigestAccess {
    @MainActor static func current(pickup: PickupModel, access: WorkspaceAccess, household: HouseholdModel,
                                   child: GuardianChildCoordinator,
                                   retainedScope: @escaping @MainActor () -> PantryDigestScope? = { nil }) -> Self? {
        guard UIApplication.shared.isProtectedDataAvailable, !child.presented, pickup.pantryReadIsCurrent,
              let snapshot = pickup.pantrySnapshot, let origin = pickup.sourceWorkspaceID, snapshot.state.workspaceID == origin,
              snapshot.state.active, household.projection?.grantId == nil,
              let identity = CapturePrivateIdentity.current(access: access, household: household) else { return nil }
        let scope = PantryDigestScope(origin: origin, identity: identity)
        guard pickup.pantryRouteAvailable || retainedScope() == scope else { return nil }
        let generation = pickup.privatePantryGeneration
        return PantryDigestAccess(scope: scope, snapshotIsCurrent: { pickup.pantryReadIsCurrent },
            retainsPresentation: { retainedScope() == scope }) {
            UIApplication.shared.isProtectedDataAvailable && pickup.privatePantryGeneration == generation &&
                !child.presented && pickup.pantryRouteAvailable && pickup.sourceWorkspaceID == origin &&
                pickup.pantrySnapshot?.state.workspaceID == origin && pickup.pantrySnapshot?.state.active == true &&
                household.projection?.grantId == nil && CapturePrivateIdentity.current(access: access, household: household) == identity
        }
    }
}

@MainActor struct PantryDigestRuntime: ViewModifier {
    @ObservedObject var pickup: PickupModel
    @ObservedObject var ledger: LedgerModel
    @ObservedObject var access: WorkspaceAccess
    @ObservedObject var household: HouseholdModel
    @ObservedObject var child: GuardianChildCoordinator
    let retainedScope: @MainActor () -> PantryDigestScope?
    @ObservedObject private var store = PantryDigestStore.shared
    @Environment(\.scenePhase) private var scene
    @State private var openScope: PantryDigestScope?
    @State private var shownModel: PantryModel?
    @State private var suspended = false

    @ObservedObject private var home = AdultHomeSummaryStore.shared
    private var context: PantryDigestAccess? {
        guard scene == .active || retainedScope() != nil else { return nil }
        return .current(pickup: pickup, access: access, household: household, child: child, retainedScope: retainedScope)
    }
    private func refreshHome(_ current: PantryDigestAccess?) {
        guard let current, current.authorized(), let snapshot = pickup.pantrySnapshot else { return }
        refreshTonight(current)
        do {
            try home.reconcileOwner(current)
            let now = Date(), zone = TimeZone.current
            let doc = try store.document(current.scope)
            let count = try doc.homeSummaryCount(lots: snapshot.lots, now: now, zone: zone)
            try home.update(.useSoon, access: current, count: count, now: now, zone: zone)
        } catch { try? home.invalidate(.useSoon, origin: current.scope.origin, forget: false) }
    }
    private func refreshTonight(_ current: PantryDigestAccess?) {
        if let current, (try? home.refreshPlannedTonight(access: current, ledger: ledger, pickup: pickup)) == true { return }
        try? home.checkTonightSource(ledger: ledger, pickup: pickup)
    }
    private struct Basis: Equatable {
        let scope: PantryDigestScope?
        let revision: Int64?
        let zone: String
    }
    func body(content: Content) -> some View {
        let current = context
        let scoped = scopeAware(content, current: current)
        let basis = Basis(scope: current?.scope, revision: pickup.pantrySnapshot?.state.revision,
                          zone: TimeZone.current.identifier)
        let reconciled = scoped.task(id: basis) { await reconcile(current) }
        return observingHomeChanges(reconciled, current: current)
            .onChange(of: store.tapped) { _, _ in if let current { acceptTap(current) } }
            .sheet(isPresented: Binding(get: { openScope != nil && current?.scope == openScope && !suspended },
                                       set: { if !$0 { openScope = nil; shownModel = nil } })) {
                if let current, current.scope == openScope, current.authorized(), let shownModel {
                    NavigationStack { PantryDigestList(model: shownModel, access: current) }
                }
            }
    }

    private func scopeAware(_ content: Content, current: PantryDigestAccess?) -> some View {
        // Saved-batch destinations can be pushed from a nested scan or receipt sheet.
        // Keep their household across a save while the digest access rechecks the shelf.
        content.environment(\.pantryDigestAccess, current)
            .environment(\.livePantryHousehold, household)
            .onChange(of: household.deviceReminderPersona) { _, _ in clearScope() }
            .onChange(of: child.presented, initial: true) { _, active in if active { clearScope() } }
            .onChange(of: household.projection?.grantId) { _, grant in if grant != nil { clearScope() } }
            .onChange(of: pickup.sourceWorkspaceID) { previous, next in
                if let previous, next != nil && previous != next { clearScope() }
            }
    }

    private func reconcile(_ current: PantryDigestAccess?) async {
        guard let current, current.authorized(), let snapshot = pickup.pantrySnapshot else { return }
        do {
            try await store.reconcile(current.scope, lots: snapshot.lots)
            guard current.authorized(), !Task.isCancelled else { return }
            refreshHome(current)
            suspended = false
            acceptTap(current)
        } catch { await store.failClosed() }
    }

    struct TonightRefresh: Equatable {
        let ledgerRevision: Int64
        let pantryRevision: Int64?
        let ledgerSaving: Bool
        let pickupSaving: Bool

        func needsRefresh(from previous: Self) -> Bool {
            ledgerRevision != previous.ledgerRevision || pantryRevision != previous.pantryRevision ||
                (previous.ledgerSaving && !ledgerSaving) || (previous.pickupSaving && !pickupSaving)
        }
    }

    private func observingHomeChanges(_ content: some View, current: PantryDigestAccess?) -> some View {
        // A revision and the end of its save often arrive together. Failed
        // saves still need to recheck the widget even if no revision advanced.
        let changes = TonightRefresh(ledgerRevision: ledger.revision, pantryRevision: pickup.pantrySnapshot?.state.revision,
                                     ledgerSaving: ledger.saving, pickupSaving: pickup.saving)
        return content
            .onChange(of: changes) { previous, next in
                if next.needsRefresh(from: previous) { refreshTonight(current) }
            }
            .onChange(of: store.generation) { _, _ in refreshHome(current) }
            .onChange(of: home.generation) { _, _ in refreshHome(current) }
            .onReceive(NotificationCenter.default.pantryClockChanges(for: UIApplication.significantTimeChangeNotification)) { _ in refreshHome(current) }
            .onReceive(NotificationCenter.default.pantryClockChanges(for: .NSSystemTimeZoneDidChange)) { _ in refreshHome(current) }
            .onReceive(NotificationCenter.default.pantryClockChanges(for: .NSCalendarDayChanged)) { _ in refreshHome(current) }
    }

    private func acceptTap(_ access: PantryDigestAccess) {
        guard let token = store.tapped, access.authorized(), let snapshot = pickup.pantrySnapshot else { return }
        store.tapped = nil
        guard var doc = try? store.document(access.scope), doc.enabled else { return }
        doc.reconcile(snapshot.lots)
        let now = Date()
        guard doc.rules.contains(where: { rule in
            guard rule.handle == token, let zone = TimeZone(identifier: doc.digestZone),
                  let day = try? MealDay(date: now, timeZoneIdentifier: zone.identifier) else { return false }
            return day.hasSameCivilDate(as: rule.day)
        }), let model = pickup.makePantryModel() else { return }
        openScope = access.scope; shownModel = model
    }
    private func clearScope() {
        home.revokeAll()
        openScope = nil; shownModel = nil; store.tapped = nil; suspended = true
        Task { await store.failClosed() }
    }
}

struct PantryDigestList: View {
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scene
    @Environment(\.pantryDigestPermissionPrompt) private var notificationPrompt
    @ObservedObject var model: PantryModel
    let access: PantryDigestAccess
    var notificationsOnly = false
    var selectedLotID: UUID?
    var selectedCheckDay: String?
    var filter: PantryShelfFilter = .all
    @State private var returningLot: UUID?
    @AccessibilityFocusState private var focusedBatch: UUID?
    @ObservedObject private var store = PantryDigestStore.shared
    @State private var message: String?
    @State private var busy = false
    @State private var loadedTime = false
    @State private var today = try? MealDay(date: Date(), timeZoneIdentifier: TimeZone.current.identifier)

    private func refreshCheckDay() {
        today = try? MealDay(date: Date(), timeZoneIdentifier: TimeZone.current.identifier)
    }
    @State private var time = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()

    private var originalAccessReady: Bool { scene == .active && access.authorized() }
    private struct ReviewRead: Equatable {
        let authorized: Bool
        let generation: UUID
    }

    var body: some View {
        WorkingForm {
            if originalAccessReady, let snapshot = model.snapshot, snapshot.state.workspaceID == access.scope.origin,
               let doc = currentDocument(snapshot.lots) {
                if notificationsOnly {
                    Section(pantryText("Daily notification")) { notificationSettings(doc) }.disabled(busy)
                } else if let selectedCheckDay {
                    let checks = doc.checks(on: selectedCheckDay, lots: snapshot.lots).filter { filter.includes($0.lot) }
                    Section(checks.first?.checkTitle(now: Date(), zone: .current) ?? pantryText("Foods to check")) {
                        if checks.isEmpty {
                            Text(pantryText("No batches still have this check date."))
                        }
                        ForEach(checks, id: \.lot.id) { check in
                            batchDinnerLink(check, distinguishesBatch: checks.contains {
                                $0.lot.id != check.lot.id && $0.lot.name == check.lot.name && $0.location == check.location
                            }, identifier: "pantry.digest.batch.\(check.lot.id)")
                        }
                    }
                } else {
                    digestSections(doc, lots: snapshot.lots)
                }
            } else if model.busy { ProgressView() }
            else { Text(pantryText("Unlock the authorized private workspace to view pantry food.")) }
        }
        .privacySensitive().navigationTitle(pantryText(notificationsOnly ? "Daily notification" : (selectedCheckDay == nil ? "Use soon" : "Choose a batch")))
        .onReceive(NotificationCenter.default.pantryClockChanges(for: .NSCalendarDayChanged)) { _ in refreshCheckDay() }
        .onReceive(NotificationCenter.default.pantryClockChanges(for: UIApplication.significantTimeChangeNotification)) { _ in refreshCheckDay() }
        .onReceive(NotificationCenter.default.pantryClockChanges(for: .NSSystemTimeZoneDidChange)) { _ in refreshCheckDay() }
        .onAppear {
            refreshCheckDay()
            guard let returningLot else { return }
            self.returningLot = nil
            if UIAccessibility.isVoiceOverRunning, originalAccessReady,
               model.snapshot?.lots.contains(where: { $0.id == returningLot }) == true {
                focusedBatch = returningLot
            }
        }
        .task(id: ReviewRead(authorized: originalAccessReady, generation: model.generation)) {
            guard originalAccessReady else { return }
            refreshCheckDay()
            await model.loadDigestReview { originalAccessReady }
            if !loadedTime, !Task.isCancelled, originalAccessReady, let doc = try? store.document(access.scope) {
                time = Calendar.current.date(bySettingHour: doc.minute / 60, minute: doc.minute % 60, second: 0, of: Date()) ?? time
                loadedTime = true
            }
        }
    }
    @ViewBuilder private func digestSections(_ doc: PantryDigestDocument, lots: [InventoryLot]) -> some View {
        if let selectedLotID, let rule = doc.rules.first(where: { $0.lotID == selectedLotID }),
           let lot = lots.first(where: { $0.id == selectedLotID && filter.includes($0) }) {
            Section {
                batchDinnerLink(.init(lot: lot, rule: rule), distinguishesBatch: false, identifier: "pantry.digest.selectedBatchMeals")
            }
        }
        Section {
            let filtered = lots.filter(filter.includes)
            if !doc.rules.contains(where: { rule in filtered.contains { $0.id == rule.lotID } }) {
                HStack(spacing: 12) {
                    if !typeSize.isAccessibilitySize { PantryPear(pose: .dates, size: 72) }
                    Text(pantryText("Choose a batch in My Pantry and set a check date."))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .pantryPaper()
            }
            ForEach(doc.rules.sorted { $0.day.iso8601 < $1.day.iso8601 }, id: \.lotID) { rule in
                if let lot = filtered.first(where: { $0.id == rule.lotID }) {
                    NavigationLink { PantryDigestDayEditor(model: model, access: access, lot: lot, offersMealIdeas: true) } label: {
                        checkRow(.init(lot: lot, rule: rule))
                    }
                    .accessibilityIdentifier("pantry.digest.day.\(lot.id)")
                }
            }
        } header: {
            Text(pantryText("Foods to check")).marketJournalTitle(.title3)
        }
        Section {
            notificationSettings(doc)
        } header: {
            Text(pantryText("Daily notification")).marketJournalTitle(.title3)
        }.disabled(busy)
        AdultHomeSummaryPreference(kind: .useSoon, access: access)
        Section {
            NavigationLink { TonightEntry() } label: {
                Label(tonightText("Tonight"), systemImage: "fork.knife")
            }
            .accessibilityIdentifier("pantry.digest.tonight")
        }
    }

    private func checkRow(_ check: PantryDigestDocument.HomeCheck) -> some View {
        let day = check.rule.day
        let isToday = today.map { day.hasSameCivilDate(as: $0) } == true
        return HStack(alignment: .top, spacing: 12) {
            if !typeSize.isAccessibilitySize, let date = day.date, let zone = TimeZone(identifier: day.timeZoneIdentifier) {
                let format = Date.FormatStyle(locale: locale, timeZone: zone)
                VStack(spacing: 0) {
                    Text(verbatim: date.formatted(format.month(.abbreviated))).font(.caption.weight(.semibold))
                    Text(verbatim: date.formatted(format.day())).font(.title2.weight(.bold)).monospacedDigit()
                }
                .fixedSize().padding(.horizontal, 5).frame(minWidth: 46, minHeight: 52)
                .foregroundStyle(isToday ? Theme.onAction : Theme.onSelection)
                .background(isToday ? Theme.action : Theme.selection, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: check.lot.name).font(.headline)
                if isToday {
                    Text(pantryText("Check today")).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                }
                Text(verbatim: check.location).font(.subheadline)
                Text(verbatim: check.caption).font(.subheadline).foregroundStyle(Theme.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    private func batchDinnerLink(_ check: PantryDigestDocument.HomeCheck, distinguishesBatch: Bool, identifier: String) -> some View {
        NavigationLink {
            if originalAccessReady, let snapshot = model.snapshot, snapshot.state.workspaceID == access.scope.origin,
               snapshot.lots.contains(where: { $0.id == check.lot.id && filter.includes($0) }),
               currentDocument(snapshot.lots)?.rules.contains(where: {
                   $0.lotID == check.lot.id && (selectedCheckDay == nil || $0.day.iso8601 == selectedCheckDay)
               }) == true {
                TonightEntry(batch: .init(originID: access.scope.origin, lotID: check.lot.id), pantryDiscovery: true)
                    .onAppear { returningLot = check.lot.id }
            } else {
                Text(pantryText("This food is unavailable. Return to My Pantry and refresh."))
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                if !typeSize.isAccessibilitySize {
                    PantrySectionIcon("fork.knife")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(pantryFormat("Find dinners with %@", check.lot.name))
                        .font(Theme.editorialFont(.title3)).foregroundStyle(Theme.action)
                    Text(verbatim: pantryBatchCount(check.lot.count, estimate: check.lot.countWording) + " · " + check.location)
                        .font(.subheadline.weight(.medium)).monospacedDigit()
                    Text(verbatim: check.caption).font(.subheadline).foregroundStyle(Theme.secondary)
                    if distinguishesBatch { Text(verbatim: check.lot.packageBatchLabel).font(.caption) }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        }
        .accessibilityFocused($focusedBatch, equals: check.lot.id)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder private func notificationSettings(_ doc: PantryDigestDocument) -> some View {
        if doc.enabled {
            Button { update(enabled: false) } label: {
                Label(pantryText("Turn off daily notifications"), systemImage: "bell.slash")
            }
            .accessibilityIdentifier("pantry.digest.disable")
        } else {
            Button { update(enabled: true) } label: {
                Label(pantryText("Turn on daily notifications"), systemImage: "bell")
            }
            .accessibilityIdentifier("pantry.digest.enable")
        }
        if let message {
            Text(message).accessibilityIdentifier("pantry.digest.status")
                .accessibilityAddTraits(.updatesFrequently)
        } else if store.notificationsUnavailable {
            Text(pantryText("Notifications are unavailable. Your check dates are still here."))
        }
        DatePicker(pantryText("Digest time"), selection: $time, displayedComponents: .hourAndMinute)
            .accessibilityIdentifier("pantry.digest.time")
        if doc.enabled {
            Button(pantryText("Save digest time")) { update(enabled: true) }
                .accessibilityIdentifier("pantry.digest.enable")
        }
        DisclosureGroup {
            Text(pantryText("One private notification groups foods checked on the same day. Your food names stay in My Pantry."))
            LabeledContent(pantryText("Saved digest time zone"), value: zoneName(doc.digestZone))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(pantryText("Saved digest time zone"))
                .accessibilityValue(zoneName(doc.digestZone))
                .accessibilityIdentifier("pantry.digest.savedZone")
            if doc.digestZone != TimeZone.current.identifier {
                Text(pantryFormat("Saving a new time uses %@.", zoneName(TimeZone.current.identifier)))
            }
            Text(pantryText("Check dates keep their calendar day when you travel. If the clock skips your chosen time, the notification arrives at the next valid time."))
        } label: {
            Text(pantryText("Schedule details"))
        }
    }

    private func zoneName(_ identifier: String) -> String {
        TimeZone(identifier: identifier)?.localizedName(for: .generic, locale: locale) ?? identifier
    }

    private func currentDocument(_ lots: [InventoryLot]) -> PantryDigestDocument? {
        guard var doc = try? store.document(access.scope) else { return nil }
        doc.reconcile(lots)
        return doc
    }
    private func update(enabled: Bool) {
        guard !busy, access.authorized() else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let parts = Calendar.current.dateComponents([.hour,.minute], from: time)
                if enabled && notificationPrompt?.scope != access.scope { throw PantryDigestFailure.changed }
                try await store.setAlerts(access.scope, enabled: enabled, minute: (parts.hour ?? 9) * 60 + (parts.minute ?? 0),
                                          presenting: notificationPrompt?.present) {
                    access.authorized() && model.snapshot?.state.workspaceID == access.scope.origin
                }
                if access.authorized() { message = pantryText(enabled ? "Daily notifications are on." : "Daily notifications are off.") }
            } catch PantryDigestFailure.denied {
                message = pantryText("Notifications are unavailable. Your check dates are still here.")
            } catch { message = pantryText("Could not update the digest. Review and try again.") }
        }
    }
}

struct PantryCheckDayLink: View {
    @ObservedObject var model: PantryModel
    let access: PantryDigestAccess
    let lot: InventoryLot
    @ObservedObject private var store = PantryDigestStore.shared

    var body: some View {
        NavigationLink {
            PantryDigestDayEditor(model: model, access: access, lot: lot)
        } label: {
            if access.authorized(), let rule = try? store.document(access.scope).rules.first(where: { $0.lotID == lot.id }) {
                PantryRouteLabel(pantryText(rule.source == .foodKeeper ? "Storage guide estimate" : "My check day"),
                                 detail: dinnerDay(rule.day), systemImage: "calendar")
            } else {
                PantryRouteLabel(pantryText("My check day"), detail: pantryText("Choose when to check this food."), systemImage: "calendar")
            }
        }.accessibilityIdentifier("pantry.digest.checkDate")
    }
}

struct PantryDigestDayEditor: View {
    @ObservedObject var model: PantryModel
    let access: PantryDigestAccess
    let lot: InventoryLot
    var offersMealIdeas = false
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.openURL) private var openURL
    @State private var alertStatus: PantryDailyAlertStatus?
    @State private var recheck = UUID()
    @State private var date = Date()
    @State private var zone = TimeZone.current
    @State private var message: String?
    @State private var busy = false
    @ObservedObject private var store = PantryDigestStore.shared

    var body: some View {
        WorkingForm {
            if access.authorized(), model.snapshot?.state.workspaceID == access.scope.origin,
               model.snapshot?.lots.first(where: { $0.id == lot.id }) == lot {
                let savedRule = try? store.document(access.scope).rules.first { $0.lotID == lot.id }
                Section {
                    PantryBatchHeading(lot: lot)
                    if let savedRule, savedRule.source == .foodKeeper {
                        let check = PantryDigestDocument.HomeCheck(lot: lot, rule: savedRule)
                        LabeledContent(check.sourceTitle, value: check.dateLabel)
                    }
                    DatePicker(pantryText("Check this food on"), selection: $date, displayedComponents: .date)
                        .environment(\.timeZone, zone)
                        .onChange(of: date) { _, _ in message = nil }
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(zone.identifier, systemImage: "globe").font(.footnote.weight(.medium))
                            Text(pantryText("Choose a day to check the batch. A check date does not indicate food safety."))
                                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        }
                        if !typeSize.isAccessibilitySize { PantryPear(pose: .dates, size: 76) }
                    }
                    .pantryPaper()
                    Button(pantryText("Save check date")) { save(remove: false) }
                        .buttonStyle(PrimaryAction())
                        .accessibilityIdentifier("pantry.digest.saveDate")
                    if let message {
                        Text(message).font(.body.weight(.medium)).accessibilityIdentifier("pantry.digest.dateStatus")
                    }
                }
                if savedRule != nil {
                    dailyAlert

                    Button(pantryText("Remove check date"), role: .destructive) { save(remove: true) }
                }
                if offersMealIdeas {
                    NavigationLink(tonightText("Find meals that use this batch")) {
                        TonightEntry(batch: .init(originID: access.scope.origin, lotID: lot.id), pantryDiscovery: true)
                    }
                    .accessibilityIdentifier("pantry.digest.batchMeals")
                }
            } else { Text(pantryText("This food is unavailable. Return to My Pantry and refresh.")) }
        }
        .disabled(busy).privacySensitive().navigationTitle(pantryText("Batch check date"))
        .task {
            if access.authorized(), let existing = try? store.document(access.scope).rules.first(where: { $0.lotID == lot.id }),
               let day = existing.day.date, let savedZone = TimeZone(identifier: existing.day.timeZoneIdentifier) {
                date = day; zone = savedZone
            }
        }
    }
    private struct AlertRead: Equatable {
        let scene: ScenePhase
        let generation: UUID
        let recheck: UUID
    }

    private var dailyAlert: some View {
        Section(pantryText("Daily notification")) {
            switch alertStatus {
            case .scheduled(let date):
                Text(pantryFormat("Alert scheduled for %@", date.formatted(date: .abbreviated, time: .shortened)))
            case .denied:
                Text(pantryText("Notifications are turned off in iPhone Settings."))
                Button(pantryText("Open notification settings")) {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            case .off, .unscheduled:
                Text(pantryText(alertStatus == .off ? "Daily notifications are off." : "No upcoming alert is scheduled for this date."))
                NavigationLink(pantryText(alertStatus == .off ? "Set up daily alerts" : "Review daily alerts")) {
                    PantryDigestList(model: model, access: access, notificationsOnly: true)
                }.accessibilityIdentifier("pantry.digest.setupFromDate")
            case nil:
                Button(pantryText("Check alert status")) { recheck = UUID() }
            }
        }
        .task(id: AlertRead(scene: scene, generation: store.generation, recheck: recheck)) {
            alertStatus = nil
            guard scene == .active, access.authorized() else { return }
            let value = try? await store.alertStatus(for: lot.id, access: access)
            if !Task.isCancelled, access.authorized() { alertStatus = value }
        }
    }

    private func save(remove: Bool) {
        guard !busy, access.authorized() else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await model.verifyDigestLot(lot, origin: access.scope.origin)
                guard access.authorized() else { throw PantryDigestFailure.changed }
                let day = remove ? nil : try MealDay(date: date, timeZoneIdentifier: zone.identifier)
                try await store.saveDay(access.scope, lot: lot, day: day, authorized: access.authorized)
                if access.authorized() { message = pantryText(remove ? "Check date removed." : "Check date saved.") }
            } catch PantryDigestFailure.capacity {
                message = pantryText("This device can keep check dates for 32 batches. Remove a date before adding another.")
            } catch { message = pantryText("Could not update the digest. Review and try again.") }
        }
    }
}
