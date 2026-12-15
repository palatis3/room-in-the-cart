import SwiftUI
import HouseholdClient

struct HouseholdDevicesView: View {
    @StateObject private var model: HouseholdDevicesModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var selected: ManagedHouseholdDevice?
    @AccessibilityFocusState private var resultFocused: Bool
    init(model: HouseholdDevicesModel) { _model = StateObject(wrappedValue: model) }
    var body: some View {
        ScrollViewReader { reader in
            inventory
                .onChange(of: model.message) { _, value in
                    guard value != nil else { return }
                    reader.scrollTo("household.devices.result", anchor: .center)
                    resultFocused = true
                }
        }
    }

    private var inventory: some View {
        WorkingForm {
            if model.live && !model.suspended {
                Section {
                    if let scope = model.inventoryScope {
                        Text(scope == "guardian_children"
                             ? DeviceManagementCopy.text("Devices for children under your verified guardianship.")
                             : DeviceManagementCopy.text("Enrolled access for this household. Each reference identifies one enrollment."))
                            .font(.headline)
                            .listRowBackground(DinnerTint.sage)
                    }
                    Text(DeviceManagementCopy.text("A person may have several enrollments on one phone or browser. Use the enrollment date and reference to choose the access to end."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    Button { Task { await model.load() } } label: {
                        JournalActionLabel(DeviceManagementCopy.text("Refresh devices"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.plain).disabled(model.busy || model.blocked)
                    .accessibilityIdentifier("household.devices.refresh")
                }
                if let pending = model.pending {
                    HouseholdSettingsSection(DeviceManagementCopy.text("Device action awaiting confirmation"), symbol: "clock") {
                        LabeledContent(DeviceManagementCopy.text("Device reference"), value: String(pending.targetDeviceID.suffix(8)))
                            .monospacedDigit().privacySensitive()
                        Text(DeviceManagementCopy.text("The result is not confirmed. Retry the same device action to confirm whether access ended."))
                            .listRowBackground(DinnerTint.honey)
                        Button(DeviceManagementCopy.text("Retry the same revocation")) { Task { await model.retry() } }.disabled(model.busy || model.blocked)
                            .accessibilityIdentifier("household.devices.retry")
                    }
                }
                if model.inventoryScope != nil, model.devices.isEmpty, model.nextCursor == nil,
                   !model.busy, !model.blocked, model.message == nil, model.pending == nil {
                    Text(DeviceManagementCopy.text("No devices are listed for this access."))
                }
                ForEach(model.devices) { device in
                    Section {
                        Text(verbatim: device.memberAlias).marketJournalTitle(.title3).privacySensitive()
                            .accessibilityIdentifier("household.devices.alias.\(device.id)")
                        LabeledContent(DeviceManagementCopy.text("Device reference"), value: String(device.id.suffix(8)))
                            .monospacedDigit().privacySensitive()
                        LabeledContent(DeviceManagementCopy.text("Enrolled"), value: date(device.createdAt))
                        if device.isCurrentDevice {
                            Text(DeviceManagementCopy.text("This device. Use Sign out in household settings to end this enrollment."))
                                .listRowBackground(DinnerTint.lavender)
                        }
                        if let revoked = device.revokedAt {
                            LabeledContent(DeviceManagementCopy.text("Access revoked"), value: date(revoked))
                                .accessibilityIdentifier("household.devices.revoked.\(device.id)")
                        } else {
                            Text(DeviceManagementCopy.text("Active enrollment"))
                                .font(.body.weight(.medium)).foregroundStyle(Theme.action)
                                .accessibilityIdentifier("household.devices.active.\(device.id)")
                            if !device.isCurrentDevice {
                                Button(DeviceManagementCopy.text("Revoke this device"), role: .destructive) { selected = device }
                                    .disabled(model.busy || model.pending != nil || model.blocked)
                                    .accessibilityValue(Text(verbatim: device.memberAlias + " · " + String(device.id.suffix(8))))
                                    .accessibilityIdentifier("household.devices.revoke.\(device.id)")
                            }
                        }
                    }
                }
                if model.nextCursor != nil {
                    Button(DeviceManagementCopy.text("More devices")) { Task { await model.load(more: true) } }.disabled(model.busy || model.blocked)
                        .accessibilityIdentifier("household.devices.more")
                }
                if let message = model.message {
                    Section {
                        Text(message).listRowBackground(DinnerTint.lavender)
                            .accessibilityFocused($resultFocused).accessibilityIdentifier("household.devices.result")
                            .id("household.devices.result")
                    }
                }
                if model.busy { ProgressView().accessibilityLabel(DeviceManagementCopy.text("Checking device access")) }
            } else { Text(DeviceManagementCopy.text("Return to household settings to review current access.")) }
        }
        .navigationTitle(DeviceManagementCopy.text("Household devices"))
        .task { await model.load() }
        .onDisappear { model.invalidate() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.resume() } } else { selected = nil; model.suspend() }
        }
        // A confirmationDialog can become a popover and omit its cancel action.
        // This destructive review always needs a visible, explicit way to cancel.
        .alert(DeviceManagementCopy.text("Revoke this enrolled device?"), isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
            if let device = selected {
                Button(DeviceManagementCopy.text("Revoke this device"), role: .destructive) { selected = nil; Task { await model.revoke(device) } }
                    .accessibilityIdentifier("household.devices.confirm")
            }
            Button(DeviceManagementCopy.text("Cancel"), role: .cancel) { selected = nil }
                .accessibilityIdentifier("household.devices.cancel")
        } message: {
            if let device = selected {
                Text(String.localizedStringWithFormat(DeviceManagementCopy.text("%@ · reference %@. This ends this enrollment's online reads, queued writes and web access. Other devices and household membership stay active."), device.memberAlias, String(device.id.suffix(8))))
            }
        }
    }
    private func date(_ value: String) -> String {
        let parser = ISO8601DateFormatter(); parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = parser.date(from: value) ?? ISO8601DateFormatter().date(from: value)
        return date?.formatted(date: .abbreviated, time: .shortened) ?? value
    }
}
