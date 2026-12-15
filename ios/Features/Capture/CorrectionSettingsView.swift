import SwiftUI

/// Settings uses the same optional, device-local spelling store as capture.
/// A runtime identity and live ledger are required; no account ID or recovered
/// document can select a correction profile through this screen.
@MainActor struct CorrectionSettingsView: View {
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var corrections = CaptureCorrectionsModel()

    private enum Selection: Hashable {
        case language(String)
        case previous(CaptureCorrectionScope)
    }
    @State private var selection = Selection.language(CaptureCorrectionScope.appLanguage())
    @State private var boundContext: Context?
    @State private var working = false
    @State private var requestedDisableContext: Context?
    @State private var outcome: CorrectionSettingsOutcome?
    @State private var outcomeRevision = 0
    @AccessibilityFocusState private var outcomeFocused: Bool

    private struct Context: Equatable, Hashable {
        let actorID: UUID
        let subject: String?
        let householdID: String?
        let memberID: String?
        let role: String?
        let workspaceID: UUID
        let scope: CaptureCorrectionScope
    }

    private var context: Context? {
        guard scenePhase == .active, ledger.ready, !ledger.hasPendingLedgerDeletion,
              let workspaceID = ledger.sourceWorkspaceID,
              let identity = CapturePrivateIdentity.current(access: access, household: household) else { return nil }
        let profile = "local:" + workspaceID.uuidString
        let scope: CaptureCorrectionScope
        switch selection {
        case .previous(let previous) where previous.profileID == profile: scope = previous
        case .language(let language): scope = CaptureCorrectionScope(profileID: profile, localeIdentifier: language)
        default: scope = CaptureCorrectionScope(profileID: profile, localeIdentifier: CaptureCorrectionScope.appLanguage())
        }
        return Context(actorID: identity.actorID, subject: identity.subject, householdID: identity.householdID,
            memberID: identity.memberID, role: identity.role, workspaceID: workspaceID, scope: scope)
    }
    private var displayedSelection: Selection {
        guard let scope = context?.scope, scope.isPreviousRegion else {
            return .language(context?.scope.localeIdentifier ?? CaptureCorrectionScope.appLanguage())
        }
        return .previous(scope)
    }
    private var previousRegions: [CaptureCorrectionScope] {
        // Keep the selected row identifiable after its last file is deleted.
        if let scope = context?.scope, scope.isPreviousRegion, !corrections.previousRegions.contains(scope) {
            return corrections.previousRegions + [scope]
        }
        return corrections.previousRegions
    }
    private var authorized: Bool {
        context != nil && boundContext == context && corrections.scope == context?.scope
    }

    var body: some View {
        ScrollViewReader { scroll in
            WorkingForm {
                if authorized {
                    Section {
                        let languageTitle = captureText("Spelling language")
                        journalStackedMenu(languageTitle, value: selectedLanguageName, id: "corrections.language") {
                            Picker(languageTitle, selection: Binding(get: { displayedSelection }, set: { selection = $0 })) {
                                Text(captureText("English spellings")).tag(Selection.language("en-US"))
                                Text(captureText("Spanish spellings")).tag(Selection.language("es-US"))
                                ForEach(Array(previousRegions.enumerated()), id: \.element) { index, region in
                                    Text(regionLabel(region, index: index)).tag(Selection.previous(region))
                                }
                            }
                            .pickerStyle(.inline)
                        }
                        if !previousRegions.isEmpty {
                            Text(captureText("Earlier regions have their own saved spellings. Select a region to review or delete them. New captures use the app language."))
                                .font(.subheadline)
                        }
                    } footer: {
                        Text(captureText("These spellings belong to this private workspace and the selected language. They stay on this iPhone."))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let outcome {
                        Section {
                            Label {
                                Text(outcome == .disabled && context?.scope.isPreviousRegion == true
                                     ? captureText("Saved spellings for this earlier region were deleted.") : outcome.text)
                                    .font(.body.weight(.medium))
                                    .fixedSize(horizontal: false, vertical: true)
                            } icon: {
                                Image(systemName: outcome == .unconfirmed ? "questionmark.circle" : "checkmark.circle")
                                    .foregroundStyle(outcome == .unconfirmed ? Theme.warning : Theme.action)
                                    .accessibilityHidden(true)
                            }
                            .id("corrections.result")
                            .accessibilityIdentifier("corrections.result")
                            .accessibilityFocused($outcomeFocused)
                        } header: {
                            HistoryHeading(captureText("Spelling result"), symbol: "info.circle")
                        }
                    }
                    if !corrections.failed && (context?.scope.isPreviousRegion != true || corrections.snapshot.enabled) {
                        Section {
                            let title = captureText("Remember product spellings on this device")
                            let enabled = corrections.snapshot.enabled
                            // A tap on either part requests the change. The switch
                            // reflects the saved preference until deletion is confirmed.
                            Button { changeSpellingMemory(to: !enabled) } label: {
                                HStack {
                                    Text(title).font(.body.weight(.medium))
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Toggle(title, isOn: .constant(enabled))
                                        .toggleStyle(.switch).labelsHidden().allowsHitTesting(false)
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityRepresentation {
                                Toggle(title, isOn: Binding(get: { enabled }, set: changeSpellingMemory))
                                    .toggleStyle(.switch)
                            }
                            .disabled(working)
                            .accessibilityIdentifier("corrections.enabled")
                        } header: {
                            HistoryHeading(captureText("Optional spelling memory"), symbol: "textformat.abc")
                        } footer: {
                            Text(captureText("Choose which spellings to remember when reviewing an item. Turning this off deletes the saved spellings for this language. Your earlier records keep their original wording."))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !corrections.failed {
                        Section {
                            if corrections.snapshot.entries.isEmpty {
                                Text(captureText("No saved spellings for this language."))
                                    .foregroundStyle(Theme.secondary)
                            }
                            ForEach(corrections.snapshot.entries) { entry in
                                spellingRow(entry)
                            }
                        } header: {
                            HistoryHeading(captureText("Saved spellings"), symbol: "list.bullet")
                        }
                    }
                    if corrections.failed {
                        Section {
                            Label(captureText("Spelling settings could not be updated. Reload them before trying again."), systemImage: "exclamationmark.circle")
                                .foregroundStyle(Theme.error)
                            Button(captureText("Reload spelling memory")) { reload() }.frame(minHeight: 44).disabled(working)
                            Button(captureText("Turn off and delete these spellings"), role: .destructive) {
                                requestDisable()
                            }.frame(minHeight: 44).disabled(working).accessibilityIdentifier("corrections.deleteUnreadable")
                        }
                    }
                } else if context != nil {
                    ProgressView(captureText("Opening spelling memory…"))
                } else {
                    Text(captureText("Open your current private workspace to manage spelling memory. It is unavailable while access is locked or local deletion is pending."))
                }
            }
                .navigationTitle(captureText("Spelling corrections"))
                .navigationBarTitleDisplayMode(.inline)
                .privacySensitive()
                // A long list may leave the result row outside the mounted viewport.
                .task(id: outcomeRevision) { await focusOutcome(using: scroll) }
                .task(id: context) {
                    corrections.invalidate(); boundContext = nil; working = false; requestedDisableContext = nil
                    outcome = nil; outcomeFocused = false
                    guard let selected = context else { return }
                    await corrections.bind(selected.scope, includePreviousRegions: true)
                    guard !Task.isCancelled, context == selected, corrections.scope == selected.scope else { return }
                    boundContext = selected
                }
                // The live context check hides old entries before a replacement task
                // loads its own scope. A cancelled task must not clear a newer load.
                .onDisappear { corrections.invalidate(); boundContext = nil; requestedDisableContext = nil; outcome = nil; outcomeFocused = false }
                .alert(captureText("Turn off spelling memory?"), isPresented: Binding(
                    get: { requestedDisableContext != nil && requestedDisableContext == context },
                    set: { if !$0 { requestedDisableContext = nil } }
                ), presenting: requestedDisableContext) { requested in
                    Button(captureText("Turn off and delete these spellings"), role: .destructive) {
                        guard requested == context else { return }
                        perform(.disable)
                    }
                    Button(captureText("Cancel"), role: .cancel) {}
                        .accessibilityIdentifier("corrections.cancelDisable")
                } message: { requested in
                    Text(selectedLanguageName + "\n\n" + captureText(requested.scope.isPreviousRegion
                        ? "This deletes only the saved spellings for this earlier region."
                        : "This deletes remembered spellings for this private workspace and selected language. Other languages and previously saved records stay as they are."))
                }
        }
    }

    private func spellingRow(_ entry: CaptureCorrection) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Text(verbatim: entry.original).foregroundStyle(Theme.secondary)
                    Image(systemName: "arrow.forward").font(.caption.bold()).foregroundStyle(Theme.action)
                    Text(verbatim: entry.replacement).font(.headline)
                }
                .fixedSize()
                VStack(alignment: .leading, spacing: 4) {
                    Text(captureText("Original spelling")).font(.caption).foregroundStyle(Theme.secondary)
                    Text(verbatim: entry.original)
                    Text(captureText("Remembered spelling")).font(.caption).foregroundStyle(Theme.secondary)
                    Text(verbatim: entry.replacement).font(.headline)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .textSelection(.enabled)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([captureText("Original spelling"), entry.original,
                                 captureText("Remembered spelling"), entry.replacement].joined(separator: ", "))
            Button(role: .destructive) { perform(.forget(entry)) } label: {
                Text(captureText("Forget spelling"))
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(working)
            .accessibilityLabel(CorrectionSettingsOutcome.forgetLabel(entry))
            .accessibilityIdentifier("corrections.forget." + entry.id.uuidString)
        }
    }

    private var selectedLanguageName: String {
        switch displayedSelection {
        case .language(let language):
            return language.hasPrefix("es") ? captureText("Spanish spellings") : captureText("English spellings")
        case .previous(let region):
            return regionLabel(region, index: previousRegions.firstIndex(of: region) ?? 0)
        }
    }

    private func regionLabel(_ region: CaptureCorrectionScope, index: Int) -> String {
        let language = Locale(identifier: CaptureCorrectionScope.appLanguage())
        let label = region.localeIdentifier == "und" ? String(index + 1)
            : language.localizedString(forIdentifier: region.localeIdentifier) ?? region.localeIdentifier
        return captureText("Earlier region") + " · " + label
    }

    private func changeSpellingMemory(to enabled: Bool) {
        guard enabled != corrections.snapshot.enabled else { return }
        if enabled { perform(.enable) }
        else { requestDisable() }
    }

    private func requestDisable() {
        guard authorized, !working, let context else { return }
        requestedDisableContext = context
    }

    private func perform(_ action: CorrectionSettingsAction) {
        guard authorized, !working, let selected = context else { return }
        working = true; outcome = nil; outcomeFocused = false
        Task {
            guard authorized, context == selected else { return }
            switch action {
            case .enable: await corrections.setEnabled(true)
            case .disable: await corrections.setEnabled(false)
            case .forget(let entry): await corrections.forget(entry.id)
            }
            guard context == selected, boundContext == selected else { return }
            working = false
            outcome = .resolve(action, snapshot: corrections.snapshot, failed: corrections.failed)
            outcomeRevision += 1
        }
    }
    private func reload() {
        guard authorized, !working, let selected = context else { return }
        working = true; outcome = nil; outcomeFocused = false
        Task {
            guard context == selected else { return }
            await corrections.bind(selected.scope, includePreviousRegions: true)
            guard context == selected, boundContext == selected else { return }
            working = false
            outcome = corrections.failed ? .unconfirmed : .reloaded
            outcomeRevision += 1
        }
    }

    private func focusOutcome(using scroll: ScrollViewProxy) async {
        guard authorized, let selected = context, outcome != nil else { return }
        // Wait for the durable result row and any confirmation dismissal to
        // enter the view tree. Scrolling is immediate, including Reduce Motion.
        await Task.yield()
        guard !Task.isCancelled, authorized, context == selected, outcome != nil else { return }
        scroll.scrollTo("corrections.result", anchor: .center)
        await Task.yield()
        guard !Task.isCancelled, authorized, context == selected, outcome != nil else { return }
        outcomeFocused = true
    }
}

struct CorrectionSettingsLink: View {
    var body: some View {
        NavigationLink { CorrectionSettingsView() } label: {
            HistoryRouteLabel(captureText("Spelling corrections"), symbol: "textformat.abc", tint: DinnerTint.sage)
        }
        .accessibilityIdentifier("settings.corrections")
    }
}
