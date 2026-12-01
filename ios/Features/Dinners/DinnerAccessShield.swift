import SwiftUI

private struct DinnerAccessShield: ViewModifier {
    @ObservedObject var model: DinnerFeatureModel
    var budget: Bool
    let keepsOrigin: Bool
    @State private var origin: DinnerFeatureModel.ChosenMealsOrigin?

    init(model: DinnerFeatureModel, budget: Bool, keepsOrigin: Bool) {
        self.model = model
        self.budget = budget
        self.keepsOrigin = keepsOrigin
        _origin = State(initialValue: keepsOrigin ? model.chosenMealsOrigin : nil)
    }
    func body(content: Content) -> some View {
        TimelineView(.periodic(from: .now, by: 15)) { _ in
            if keepsOrigin, let origin {
                let access = model.chosenMealsAccess(for: origin, saving: model.store.saving)
                if access == .coveredWhileSaving || (access == .visible && (!budget || model.budgetVisible)) {
                    let covered = access == .coveredWhileSaving
                    ZStack {
                        content.opacity(covered ? 0 : 1).allowsHitTesting(!covered).accessibilityHidden(covered)
                        if covered { ProgressView(ledgerText("Saving…")) }
                    }
                } else { unavailable }
            } else if !keepsOrigin, model.accessAvailable && (!budget || model.budgetVisible) {
                content
            } else { unavailable }
        }
    }
    private var unavailable: some View {
        Text(dinnerText("Planning access changed or expired. Reconnect and review again."))
            .padding().accessibilityIdentifier("dinnerAccessEnded")
    }

}
extension View {
    func dinnerAccess(_ model: DinnerFeatureModel, budget: Bool = false, keepsOrigin: Bool = false) -> some View {
        modifier(DinnerAccessShield(model: model, budget: budget, keepsOrigin: keepsOrigin))
    }
}
