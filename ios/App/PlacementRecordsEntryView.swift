import SwiftUI

struct PlacementRecordsEntryView: View {
    @ObservedObject var household: HouseholdModel
    @State private var model: PlacementFeatureModel?
    @AccessibilityFocusState private var noticeFocused: Bool
    private var activeNativeAccount: Bool {
        guard !household.locked, household.identity != nil, let scope = household.projection else { return false }
        return scope.enrolled && scope.grantId == nil && ["organizer", "shopper", "contributor"].contains(scope.role)
    }
    var body: some View {
        Group {
            if activeNativeAccount || household.placementEvidenceUnlocked {
                if let model { PlacementEntryView(model: model) }
                else if household.service != nil { ProgressView(PlacementCopy.text("Checking placement records…")) }
                else {
                    JournalList {
                        Text(PlacementCopy.text("Store order outcomes are unavailable on this iPhone."))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                JournalList {
                    if household.canUnlockPlacementEvidence {
                        Section {
                            HistoryPanel(PlacementCopy.text("Open my saved placement records"),
                                         detail: PlacementCopy.text("Open your original saved evidence without fetching the current shopper's private records. This does not restore household authority."),
                                         pose: .book)
                            Button { Task { await household.unlockPlacementEvidence() } } label: {
                                ShopActionLabel(PlacementCopy.text("Unlock saved placement evidence"), systemImage: "lock.open")
                            }
                            .disabled(household.busy).accessibilityIdentifier("placement.unlockLocalEvidence")
                            if let notice = household.placementEvidenceNotice {
                                Text(notice).fixedSize(horizontal: false, vertical: true)
                                    .accessibilityFocused($noticeFocused)
                            }
                        }
                    }
                    Section {
                        NavigationLink {
                            HouseholdSettingsView(model: household, continuesAfterWorkspaceLock: true)
                        } label: {
                            HistoryRouteLabel(PlacementCopy.text("Open household"),
                                              detail: PlacementCopy.text("Connect your household to report an external placement or review a pending report."),
                                              symbol: "house", tint: DinnerTint.sage)
                        }
                    }
                }
            }
        }
        .navigationTitle(PlacementCopy.text("Store order outcomes"))
        .task { if model == nil { model = household.makePlacementModel() } }
        .onChange(of: household.placementEvidenceNotice) { _, notice in noticeFocused = notice != nil }
        .onChange(of: household.projection) { _, _ in model?.enforceRuntime() }
        .onChange(of: household.identity?.subject) { _, _ in model?.enforceRuntime() }
        .onChange(of: household.locked) { _, _ in model?.enforceRuntime() }
        .onChange(of: household.placementEvidenceUnlocked) { _, _ in model?.enforceRuntime() }
    }
}
