import SwiftUI
import HouseholdClient

struct AccountDeletionView: View {
    @ObservedObject var account: HouseholdModel
    @ObservedObject var deletion: AccountDeletionModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = false
    @State private var removing: DeletionReceipt?

    private var subject: String? {
        guard !account.locked, account.projection?.grantId == nil else { return nil }
        return account.identity?.subject
    }
    private var visibleReceipts: [DeletionReceipt] {
        guard !account.locked else { return [] }
        return deletion.receipts.filter { account.identity == nil || $0.subject == subject }
    }
    var body: some View {
        WorkingForm {
            if account.guardianRuntimeScope != nil {
                Section { GuardianChildDeletionLink(household: account) }
            } else if account.accountAccess != .existingAccountDeletion {
                Section { Text(GuardianCopy.text("To manage a child’s account, sign in to your guardian account, choose the child’s household, and open Guardian controls.")) }
                GuardianDeletionSupportSection()
            }
            AccountDeletionScope()
            ForEach(visibleReceipts) { receipt in receiptSection(receipt) }
            if let subject {
                if visibleReceipts.isEmpty || visibleReceipts.allSatisfy({ deletion.missing.contains($0.id) }) {
                    reviewSection(subject)
                }
                if deletion.needsSignIn {
                    Section {
                        if account.emailOTPEnabled {
                            Text(ht("Sign in again with a new email code, then review deletion within five minutes."))
                            Button(ht("Sign out to verify again")) {
                                Task { await account.signOut(); dismiss() }
                            }
                        } else { Text(ht("You need a new email code to delete your account. Email verification is unavailable.")) }
                    }
                }
            } else if account.accountAccess != .existingAccountDeletion {
                Section {
                    Text(account.locked ? ht("Unlock household access to review your account.") :
                            ht("Sign in to your adult account to review deletion. Saved receipts can be checked after sign-out."))
                }
            }
            if let notice = deletion.notice { Section { Text(notice).listRowBackground(DinnerTint.lavender) } }
            if deletion.busy { ProgressView(ht("Checking service…")) }
        }
        .disabled(deletion.busy || account.busy)
        .navigationTitle(ht("Account deletion"))
        .task(id: subject) {
            confirming = false
            deletion.clearReview()
            deletion.readReceipts()
            if let subject, visibleReceipts.isEmpty { await deletion.review(subject: subject) }
        }
        .alert(ht("Permanently delete this account?"), isPresented: $confirming) {
            Button(ht("Cancel"), role: .cancel) {}
            Button(ht("Request permanent deletion"), role: .destructive) {
                guard let subject else { return }
                Task { await account.submitAccountDeletion(subject: subject) }
            }
        } message: { Text(ht("Once accepted, your request can’t be undone. Your access ends immediately and your household choices apply. Deletions are processed daily at 08:00 UTC. Some requests need more than one run.")) }
        .alert(ht("Remove this receipt from this phone?"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { receipt in
            Button(ht("Cancel"), role: .cancel) {}
            Button(ht("Remove receipt"), role: .destructive) { deletion.forget(receipt) }
        } message: { _ in Text(ht("Removing this receipt ends your ability to check this request on this phone. It does not cancel deletion.")) }
    }

    @ViewBuilder private func reviewSection(_ subject: String) -> some View {
        HouseholdSettingsSection(ht("Review this account"), symbol: "person.crop.circle") {
            if let email = account.identity?.email {
                Text(verbatim: email).font(.headline).privacySensitive().fixedSize(horizontal: false, vertical: true)
            }
            Button { Task { await deletion.review(subject: subject) } } label: {
                JournalActionLabel(ht("Review current responsibilities"), systemImage: "arrow.clockwise")
            }.buttonStyle(.plain)
            if let preview = deletion.preview {
                if let days = preview.verifiedBackupRetentionDays {
                    if days == 1 { Text(ht("Older backups may retain data for up to one day.")) }
                    else { Text(String.localizedStringWithFormat(ht("Older backups may retain data for up to %lld days."), Int64(days))) }
                } else { Text(ht("The service has not supplied a verified backup retention period.")) }
                if !preview.adult { Text(ht("This deletion flow is available to adult accounts only.")) }
                else if !preview.deletionAvailable { Text(ht("Account deletion is currently unavailable. Check again later.")) }
                else if !preview.reauthenticationRequired {
                    ForEach(preview.households, id: \.householdId) { household in
                        HouseholdResponsibilities(household: household, choices: $deletion.choices, eraseChildren: true)
                    }
                    Button(ht("Delete my account…"), role: .destructive) { confirming = true }
                        .disabled(!deletion.canSubmit(subject: subject))
                }
            }
        }
    }

    @ViewBuilder private func receiptSection(_ receipt: DeletionReceipt) -> some View {
        HouseholdSettingsSection(ht("Deletion receipt"), symbol: "doc.text") {
            Text(receipt.created.formatted(date: .abbreviated, time: .shortened))
                .font(.headline).monospacedDigit()
            if let status = deletion.statuses[receipt.id] {
                if status.status == .complete {
                    Text(ht("Deletion complete. The service erased the live account data and confirmed deletion of the sign-in account."))
                        .listRowBackground(DinnerTint.sage)
                    if let expiry = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(status.receiptExpiresAt) {
                        Text(String.localizedStringWithFormat(ht("Receipt available until %@."), expiry.formatted(date: .abbreviated, time: .shortened)))
                    }
                } else {
                    Text(ht("Access to this account has ended. Deletion is still pending. Check this receipt after the next daily run at 08:00 UTC. If it stays pending, open Support in Settings for help."))
                        .listRowBackground(DinnerTint.lavender)
                    if status.appDataErased { Text(ht("Live application data has been erased.")) }
                }
            } else { Text(ht("This device saved a receipt. Check it to learn whether the service accepted the request.")) }
            Button(ht("Check deletion status")) {
                Task { if await deletion.check(receipt) { await account.deletionAccepted(subject: receipt.subject) } }
            }
            if account.pendingSpellingCleanup.contains(receipt.subject) {
                Text(ht("This iPhone could not clear saved product spellings."))
                Button(ht("Retry clearing saved spellings")) {
                    Task { await account.retryDeletedAccountSpellingCleanup(subject: receipt.subject) }
                }
            } else if deletion.statuses[receipt.id]?.status == .complete || deletion.missing.contains(receipt.id) {
                Button(ht("Remove receipt from this phone"), role: .destructive) { removing = receipt }
            }
        }
    }
}

struct AccountDeletionScope: View {
    var body: some View {
        HouseholdSettingsSection(ht("What will be deleted"), symbol: "trash") {
            Text(ht("This permanently deletes your household service account and its private data across all households. Access ends when the service accepts the request. The receipt shows when deletion finishes."))
            Text(ht("Leaving one household only ends that membership. Account deletion applies to every household."))
                .fontWeight(.medium)
        }
        HouseholdSettingsSection(ht("Records that stay available"), symbol: "doc.on.doc") {
            Text(ht("Your private records stay on this phone. Copies you already shared stay with their recipients. Other members keep their own records."))
        }
        HouseholdSettingsSection(ht("App Store subscriptions"), symbol: "creditcard") {
            Text(ht("If you have an App Store subscription, cancel it before deleting your account to avoid future charges. Apple can continue billing after you delete this account."))
                .fontWeight(.medium).listRowBackground(DinnerTint.honey)
            Text(ht("Deleting your account also stops any renewal emails you enabled in Room in the Cart."))
            Link(destination: URL(string: "https://apps.apple.com/account/subscriptions/")!) {
                JournalActionLabel(ht("Manage App Store subscriptions"), systemImage: "arrow.up.forward.app")
            }
        }
    }
}

struct HouseholdResponsibilities: View {
    let household: DeletionPreview.Household
    @Binding var choices: DeletionChoices
    let eraseChildren: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder var body: some View {
        Text(verbatim: household.label).marketJournalTitle(.title3).privacySensitive()
            .listRowBackground(DinnerTint.lavender)
        if household.needsOrganizer {
            choice(ht("Organizer responsibility"), fallback: ht("Archive if I am the last organizer"),
                   adults: household.otherAdults, selection: $choices.organizers[household.householdId])
        }
        ForEach(household.activeShops, id: \.shopId) { shop in
            choice(String.localizedStringWithFormat(ht("Shop %@ · %@"), String(shop.shopId.prefix(8)), phase(shop.phase)), fallback: ht("Close the app’s shop"),
                   adults: household.otherAdults, selection: $choices.shops[.init(household: household.householdId, id: shop.shopId)])
        }
        if !household.activeShops.isEmpty { Text(ht("Closing a shop here does not cancel a retailer order.")) }
        if eraseChildren {
            ForEach(household.soleGuardianChildren, id: \.memberId) { child in
                let target = DeletionChoices.Target(household: household.householdId, id: child.memberId)
                Toggle(String.localizedStringWithFormat(ht("Erase %@’s child profile in this household"), child.alias),
                       isOn: Binding(get: { choices.children.contains(target) }, set: {
                    if $0 { choices.children.insert(target) } else { choices.children.remove(target) }
                })).privacySensitive()
            }
            if !household.soleGuardianChildren.isEmpty { Text(ht("This affects only the listed household profiles where you are the sole verified guardian.")) }
        }
    }

    private func phase(_ value: String) -> String {
        switch value {
        case "draft": ht("Draft shared shop")
        case "frozen": ht("Frozen shared shop")
        case "placed": ht("Order reported placed")
        default: ht("Check current shop status")
        }
    }

    @ViewBuilder private func choice(_ label: String, fallback: String, adults: [DeletionPreview.Adult],
                                     selection: Binding<DeletionChoices.Responsibility?>) -> some View {
        let picker = Picker(label, selection: selection) {
            Text(ht("Choose an action")).tag(nil as DeletionChoices.Responsibility?)
            Text(fallback).tag(Optional(DeletionChoices.Responsibility.archiveOrClose))
            ForEach(adults, id: \.memberId) { adult in
                Text(String.localizedStringWithFormat(ht("Transfer to %@"), adult.alias)).tag(Optional(DeletionChoices.Responsibility.transfer(adult.memberId)))
            }
        }
        .privacySensitive()
        if typeSize.isAccessibilitySize { picker.pickerStyle(.inline) }
        else { picker }
    }

}
