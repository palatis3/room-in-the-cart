import HouseholdClient
import SwiftUI

extension StapleProduct {
    /// Only reviewed words and barcodes enter the existing helper projection.
    /// Neither the private file address nor either photo crosses this boundary.
    func instruction(language: String) -> HelperInstruction {
        var lines = [stapleProductText("First choice", language: language) + " · " + preferred.label]
        if let backup { lines.append(stapleProductText("Backup", language: language) + " · " + backup.label) }
        if ask { lines.append(stapleProductText("Ask before replacing", language: language)) }
        return HelperInstruction(label: name, amount: nil, unit: nil, action: lines.joined(separator: "\n"))
    }
}

struct StapleProductInstructionMenu: View {
    @ObservedObject var model: HouseholdLifecycleModel
    let language: String
    let add: (HelperInstruction) -> Void
    @Environment(\.stapleProducts) private var staples
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var access: WorkspaceAccess
    @Environment(\.guardianChildCoordinator) private var child

    private var allowed: Bool {
        guard model.canShare, let scope = model.scope, let session = staples.session else { return false }
        return model.subject == household.identity?.subject && scope.memberId == household.projection?.memberId &&
            scope.household.id == household.projection?.household.id &&
            StapleProductSession.current(ledger, access, household, child: child) == session
    }

    var body: some View {
        if !staples.byName.isEmpty && allowed {
            Menu {
                ForEach(staples.byName.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { product in
                    Button {
                        guard allowed, staples[product.name] == product, UIApplication.shared.applicationState == .active else { return }
                        add(product.instruction(language: language))
                    } label: {
                        Text(verbatim: product.name)
                        Text(verbatim: product.preferred.label)
                    }
                }
            } label: {
                ShopActionLabel(stapleProductText("Add a pinned product"),
                    detail: stapleProductText("Review names and barcodes before sharing. Allow suggestions so helpers can flag a mismatch."),
                    systemImage: "pin")
            }
            .privacySensitive()
            .accessibilityIdentifier("stapleProduct.share")
        }
    }
}

struct StapleProductMismatch: View {
    @ObservedObject var model: HouseholdLifecycleModel
    let view: HelperView
    let index: Int
    @State private var expanded = false
    @State private var detail = ""

    static func wording(for view: HelperView, index: Int, detail: String) -> String? {
        guard view.canPropose, view.items.indices.contains(index) else { return nil }
        let note = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = "\(index + 1). " + view.items[index].label
        let reason = stapleProductText("The product on the shelf doesn’t match.", language: view.language)
        return [item, reason, note].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var body: some View {
        if model.isHelper, model.helperView == view, model.pendingProposal == nil,
           let message = Self.wording(for: view, index: index, detail: detail) {
            DisclosureGroup(isExpanded: $expanded) {
                TextField(stapleProductText("What did you find? (optional)"), text: $detail, axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(WorkingInputStyle())
                Text(verbatim: message).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                if message.utf16.count > 1000 {
                    Text(ht("Enter a suggestion up to 1,000 characters.")).foregroundStyle(Theme.warning)
                }
                Button(stapleProductText("Send mismatch for review")) {
                    Task {
                        let previous = model.proposalReceipt?.proposalId
                        await model.sendProposal(message, reviewed: view)
                        if model.pendingProposal != nil || model.proposalReceipt.map({ $0.proposalId != previous }) == true {
                            detail = ""
                            expanded = false
                        }
                    }
                }
                .buttonStyle(PrimaryAction(journal: true))
                .disabled(message.utf16.count > 1000 || model.busy)
                .accessibilityIdentifier("stapleProduct.sendMismatch")
            } label: {
                Label(stapleProductText("Flag a product mismatch"), systemImage: "flag")
                    .accessibilityValue(Text(verbatim: view.items[index].label))
            }
            .privacySensitive()
            .accessibilityIdentifier("stapleProduct.flag")
        }
    }
}
