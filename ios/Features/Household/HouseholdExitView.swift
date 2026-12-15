import SwiftUI
import HouseholdClient

struct HouseholdExitView: View {
    @ObservedObject var account: HouseholdModel
    @ObservedObject var exit: HouseholdExitModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = false

    private var subject: String? {
        guard !account.locked, account.projection?.grantId == nil else { return nil }
        return account.identity?.subject
    }
    var body: some View {
        WorkingForm {
            Section {
                Text(ht("Leaving ends your access to one household and its shared views. You keep your account, other memberships and private records. Your App Store subscription is managed separately."))
                    .listRowBackground(DinnerTint.honey)
            }
            if let subject {
                if let pending = exit.pending {
                    HouseholdSettingsSection(ht("Saved exit request"), symbol: "clock") {
                        Text(verbatim: pending.householdLabel).marketJournalTitle(.title3).privacySensitive()
                        Button(ht("Retry the saved exit request")) { Task { await finish(await exit.send(subject: subject)) } }
                    }
                } else {
                    HouseholdSettingsSection(ht("Your households"), symbol: "person.2") {
                        Button { Task { await exit.review(subject: subject) } } label: {
                            JournalActionLabel(ht("Review current memberships"), systemImage: "arrow.clockwise")
                        }.buttonStyle(.plain)
                        if let preview = exit.preview {
                            if !preview.adult { Text(ht("Only an adult account can leave a household here.")) }
                            else {
                                let active = preview.households.filter { $0.state == "active" }
                                if active.isEmpty { Text(ht("This account has no active household memberships.")) }
                                ForEach(active, id: \.householdId) { household in
                                    Button { exit.select(household) } label: {
                                        HouseholdSelectionLabel(title: household.label, isSelected: exit.selected?.householdId == household.householdId)
                                    }.disabled(preview.reauthenticationRequired)
                                }
                            }
                        }
                    }
                    if let selected = exit.selected {
                        HouseholdSettingsSection(ht("Review household exit"), symbol: "rectangle.portrait.and.arrow.right") {
                            HouseholdResponsibilities(household: selected, choices: $exit.choices, eraseChildren: false)
                            if !selected.soleGuardianChildren.isEmpty {
                                Text(ht("Resolve sole guardianship before leaving. Leaving a household cannot erase a child profile."))
                                if account.projection?.household.id == selected.householdId, let lifecycle = account.lifecycle, !lifecycle.isHelper {
                                    NavigationLink(ht("Guardian controls")) { HouseholdGuardianView(model: lifecycle) }
                                }
                            }
                            Button(ht("Leave this household…"), role: .destructive) { confirming = true }.disabled(!exit.canLeave)
                        }
                    }
                }
                if exit.needsSignIn {
                    if account.emailOTPEnabled {
                        Text(ht("Sign in again with a new email code before leaving a household."))
                        Button(ht("Sign out to verify again")) { Task { await account.signOut(); dismiss() } }
                    } else { Text(ht("You need a new email code to leave this household. Email verification is unavailable.")) }
                }
            } else { Text(ht("Sign in to your adult account to review household memberships.")) }
            if let notice = exit.notice { Section { Text(notice).listRowBackground(DinnerTint.lavender) } }
            if exit.busy { ProgressView(ht("Checking service…")) }
        }
        .disabled(exit.busy || account.busy)
        .navigationTitle(ht("Leave a household"))
        .task(id: subject) {
            confirming = false
            if let subject { await exit.review(subject: subject) } else { exit.clear() }
        }
        .alert(ht("Leave this household?"), isPresented: $confirming) {
            Button(ht("Cancel"), role: .cancel) {}
            Button(ht("Confirm household exit"), role: .destructive) {
                if let subject { Task { await finish(await exit.confirm(subject: subject)) } }
            }
        } message: { if let selected = exit.selected { Text(String.localizedStringWithFormat(ht("Your membership in %@ will end and the reviewed choices will apply."), selected.label)) } }
    }
    private func finish(_ intent: HouseholdExitIntent?) async {
        if let intent { await account.householdExited(intent) }
        else if let pending = exit.pending { await account.hideExitingScope(pending) }
    }
}
