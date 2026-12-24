import CoreDomain
import LocalStore
import SwiftUI

func receiptSplitText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "ReceiptSplit")
}

func receiptSplitFormat(_ key: String, _ value: String) -> String {
    String(format: receiptSplitText(key), locale: .current, value)
}

private struct SplitPeople: View {
    let people: [String]
    let valid: (String) -> Bool
    let add: (String) -> Void
    let remove: (String) -> Void
    @State private var name = ""

    var body: some View {
        Section {
            ForEach(people, id: \.self) { person in
                HStack {
                    Text(verbatim: person)
                    Spacer()
                    Button { remove(person) } label: { Image(systemName: "minus.circle").frame(width: 44, height: 44) }
                        .accessibilityLabel(receiptSplitFormat("Remove %@", person))
                        .buttonStyle(.borderless)
                }
            }
            HStack {
                TextField(receiptSplitText("First name or nickname"), text: $name)
                    .autocorrectionDisabled().textInputAutocapitalization(.words)
                    .onSubmit(addPerson)
                Button(receiptSplitText("Add"), action: addPerson)
                    .buttonStyle(.borderless).disabled(!valid(name)).frame(minHeight: 44)
            }
            if !name.isEmpty && !valid(name) {
                Text(receiptSplitText("Use a different name with 1–40 characters.")).foregroundStyle(Theme.warning)
            }
        } header: {
            HistoryHeading(receiptSplitText("People"), symbol: "person.2")
        } footer: {
            Text(receiptSplitText("Include yourself. Only names and agreed totals can be shared."))
        }
    }

    private func addPerson() {
        guard valid(name) else { return }
        add(name)
        name = ""
    }
}

struct ReceiptRequestEditor: View {
    @Binding var requests: ReceiptRequests
    let shop: ShoppingLedger
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        JournalList {
            HistoryPanel(shop.title, detail: receiptSplitText("Choose who asked for each item. After shopping, save the receipt in Pantry and return here to compare it. Names clear when you change lists, lock the app or switch apps."), pose: .book, tint: DinnerTint.sage)
            SplitPeople(people: requests.people, valid: { requests.alias($0) != nil },
                        add: { requests.add($0) }, remove: { requests.remove($0) })
            if !requests.people.isEmpty {
                Section(receiptSplitText("Choose one or more people")) {
                    ForEach(shop.lines.filter { !$0.isTrashed && !$0.isHandled }) { line in
                        let names = requests.names(for: line.id)
                        let value = names.isEmpty ? receiptSplitText("Unassigned") : names.formatted(.list(type: .and))
                        let item = "#\(line.originalOrder + 1) · " + line.name
                        let title = line.inStorePickedAt == nil ? item : receiptSplitFormat("Picked · %@", item)
                        journalStackedMenu(title, value: value, id: "split.request.\(line.id)") {
                            ForEach(requests.people, id: \.self) { person in
                                Toggle(person, isOn: Binding(get: { requests.names(for: line.id).contains(person) },
                                    set: { _ in requests.toggle(person, line: line.id) }))
                            }
                        }.menuActionDismissBehavior(.disabled)
                    }
                }
            }
        }
        .privacySensitive()
        .navigationTitle(receiptSplitText("Who asked for what?")).navigationBarTitleDisplayMode(.inline)
        .toolbar { Button(ledgerText("Done")) { dismiss() } }
    }
}

private extension ReceiptSplit.Adjustment {
    var label: String {
        switch self {
        case .tax: receiptSplitText("Tax")
        case .discount: receiptSplitText("Discount")
        case .refund: receiptSplitText("Refund")
        case .fee: receiptSplitText("Fee")
        }
    }
}

private extension ReceiptSplit.Line {
    var label: String {
        if let printed { return "#\(printed.ordinal + 1) · " + printed.name }
        return adjustment?.label ?? ""
    }
}

private struct SplitAmounts: View {
    let shares: [ReceiptSplit.Share]
    let currency: String
    var body: some View {
        ForEach(shares, id: \.name) { share in
            ShopValuePair {
                Text(verbatim: share.name)
                Text(verbatim: receiptMoney(share.amount, currencyCode: currency)).font(.headline).monospacedDigit()
            }.accessibilityElement(children: .combine)
        }
    }
}

struct ReceiptSplitReview: View {
    @Binding var split: ReceiptSplit
    @ObservedObject var model: PantryModel
    let header: ReviewedReceiptHeader
    let authorize: @MainActor () -> Bool
    let verify: @MainActor () async throws -> Bool
    @State private var editing: ReceiptSplit.Line?
    @State private var agreed: ReceiptSplit?
    @State private var checking = false
    @State private var failed = false
    @State private var sharing = false

    var body: some View {
        JournalList {
            if authorize() {
                review
            } else {
                Text(receiptJourneyText("The receipt changed. Open it again from your list."))
            }
        }
        .privacySensitive()
        .navigationTitle(receiptSplitText("Split this receipt")).navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .disabled(checking)
        .sheet(item: $editing) { line in
            if authorize() {
                NavigationStack {
                    SplitLineEditor(line: line, people: split.requests.people, currency: header.currencyCode,
                                    save: { updated, status in
                                        if authorize() { split.review(updated, as: status) }
                                        editing = nil
                                    }, remove: {
                                        if authorize() { split.removeAdjustment(line.id) }
                                        editing = nil
                                    })
                }
            }
        }
        .sheet(isPresented: $sharing) {
            if authorize(), let text = split.export(agreed: agreed) {
                PickupActivitySheet(text: text) { _, _ in sharing = false }
            }
        }
        .onChange(of: split) { _, _ in agreed = nil; failed = false }
    }

    @ViewBuilder private var review: some View {
        let balance = split.balance()
        Section {
            HistoryPanel(split.total.map(money) ?? receiptSplitText("Receipt total"),
                         detail: [header.merchant, header.purchaseDay, header.currencyCode].compactMap { $0 }.joined(separator: " · "),
                         pose: .book, tint: DinnerTint.sage)
            if split.savedTotal == nil {
                TextField(receiptSplitText("Enter the printed total"), text: $split.enteredTotal)
                    .keyboardType(.decimalPad).monospacedDigit()
            }
            if let balance {
                ProgressView(value: Double(split.lines.count - balance.unresolved), total: Double(max(1, split.lines.count))) {
                    Text(receiptSplitFormat("Lines to review · %@", balance.unresolved.formatted()))
                }.tint(Theme.action)
                if let remainder = balance.remainder, remainder != 0 {
                    Text(receiptSplitFormat("Receipt minus entered lines · %@", money(remainder)))
                        .font(.headline).monospacedDigit().foregroundStyle(Theme.warning)
                } else if split.total == nil {
                    Text(receiptSplitText("Check the total before sharing.")).foregroundStyle(Theme.warning)
                }
            } else {
                Text(receiptSplitText("These amounts are too large to split.")).foregroundStyle(Theme.warning)
            }
        } footer: {
            Text(receiptSplitText("This split stays here until you close the comparison or change receipts. No money moves."))
        }
        SplitPeople(people: split.requests.people, valid: { split.requests.alias($0) != nil },
                    add: { split.requests.add($0) }, remove: { split.removePerson($0) })
        Section {
            ForEach(split.lines) { line in
                Button { editing = line } label: { lineLabel(line) }
                    .accessibilityIdentifier("split.line.\(line.id)")
            }
            Menu {
                ForEach(ReceiptSplit.Adjustment.allCases, id: \.self) { kind in
                    Button(kind.label) { editing = ReceiptSplit.Line(kind) }
                }
            } label: {
                ShopActionLabel(receiptSplitText("Add tax, a discount, a refund or a fee"), systemImage: "plus.circle")
            }
        } header: {
            HistoryHeading(receiptSplitText("Who pays for each line?"), symbol: "receipt")
        } footer: {
            Text(receiptSplitText("Only add amounts missing from the saved lines. Check for discounts already included in prices."))
        }
        if let balance {
            Section(receiptSplitText("Totals for confirmed lines")) {
                if let text = split.export(agreed: agreed) {
                    Text(verbatim: text).font(.callout).monospacedDigit().shopPaper()
                    Button { Task { await share() } } label: {
                        ShopActionLabel(receiptSplitText("Share agreed totals"), systemImage: "square.and.arrow.up")
                    }.accessibilityIdentifier("split.share")
                    if checking { ProgressView() }
                    if failed { Text(receiptJourneyText("The receipt changed. Open it again from your list.")) }
                } else {
                    SplitAmounts(shares: balance.totals, currency: header.currencyCode)
                    if balance.ready {
                        Button(receiptSplitText("Confirm everyone agrees")) { agreed = split }
                            .buttonStyle(PrimaryAction()).accessibilityIdentifier("split.confirm")
                    } else {
                        Text(receiptSplitText("Assign lines to at least two people, resolve every dispute and match the receipt total to share."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                }
            }
        }
    }

    private func lineLabel(_ line: ReceiptSplit.Line) -> some View {
        let names = split.requests.people.filter(line.owners.contains)
        let status = line.status == .disputed ? receiptSplitText("Disputed") :
            (line.status == .confirmed ? receiptSplitText("Confirmed") : receiptSplitText("Review"))
        return VStack(alignment: .leading, spacing: 5) {
            ShopValuePair {
                Text(verbatim: line.label).foregroundStyle(Theme.ink)
                Text(line.amount.map(money) ?? pantryText("Paid price unknown")).font(.headline).monospacedDigit()
            }
            if let pick = line.pick {
                Text(receiptSplitFormat("Picked · %@", pick)).foregroundStyle(Theme.secondary).font(.subheadline)
            }
            Label([status, names.formatted(.list(type: .and))].filter { !$0.isEmpty }.joined(separator: " · "),
                  systemImage: line.status == .confirmed ? "checkmark.circle.fill" : "circle.dashed")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(line.status == .disputed ? Theme.warning : Theme.action)
        }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 5)
            .multilineTextAlignment(.leading).accessibilityElement(children: .combine)
    }

    private func money(_ value: Int64) -> String { receiptMoney(value, currencyCode: header.currencyCode) }

    private func share() async {
        guard !checking, authorize(), agreed == split else { return }
        checking = true
        defer { checking = false }
        let current = try? await verify()
        guard current == true, authorize(), agreed == split else { failed = true; return }
        sharing = true
    }
}

private struct SplitLineEditor: View {
    @State var line: ReceiptSplit.Line
    let people: [String]
    let currency: String
    let save: (ReceiptSplit.Line, ReceiptSplit.Line.Status) -> Void
    let remove: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let shares = line.shares(people)
        JournalList {
            Section {
                Text(verbatim: line.label).marketJournalTitle(.title2)
                if let pick = line.pick {
                    Text(receiptSplitFormat("Picked · %@", pick))
                }
                if !line.requestedBy.isEmpty {
                    Text(receiptSplitFormat("Requested by %@", line.requestedBy.formatted(.list(type: .and))))
                        .foregroundStyle(Theme.secondary)
                }
                if let saved = line.printed?.paidMinor {
                    Text(verbatim: receiptMoney(saved, currencyCode: currency)).font(.title3.bold()).monospacedDigit()
                } else {
                    TextField(receiptSplitFormat("Printed amount in %@", currency), text: $line.entered)
                        .keyboardType(.decimalPad).monospacedDigit()
                    if line.printed?.kind == .chargeOrReturn {
                        Toggle(receiptSplitText("Subtract this credit"), isOn: $line.credit)
                    }
                    if line.credit { Text(receiptSplitText("Enter a positive amount. We’ll subtract it.")) }
                    if !line.entered.isEmpty && line.amount == nil {
                        Text(receiptSplitText("Use dollars or pesos and whole cents.")).foregroundStyle(Theme.warning)
                    }
                }
            }
            Section(receiptSplitText("Choose one or more people")) {
                if people.isEmpty { Text(receiptSplitText("Go back and add names first.")) }
                ForEach(people, id: \.self) { person in
                    Toggle(person, isOn: Binding(get: { line.owners.contains(person) }, set: { selected in
                        if selected { line.owners.insert(person) } else { line.owners.remove(person) }
                    }))
                }
                if people.count > 1 {
                    Button(receiptSplitText("Split among everyone")) { line.owners = Set(people) }
                }
            }
            if let shares {
                Section {
                    SplitAmounts(shares: shares, currency: currency)
                } footer: {
                    if shares.count > 1 {
                        Text(receiptSplitText("Extra cents go to the first people shown, one cent each. Credits follow the same order."))
                    }
                }
            }
            Section {
                Button(receiptSplitText("Confirm this line")) { save(line, .confirmed) }
                    .buttonStyle(PrimaryAction()).disabled(shares == nil)
                    .accessibilityIdentifier("split.confirmLine")
                Button(receiptSplitText("Keep open as disputed")) { save(line, .disputed) }
                if line.adjustment != nil {
                    Button(receiptSplitText("Remove adjustment"), role: .destructive, action: remove)
                }
            }
        }
        .privacySensitive().navigationTitle(receiptSplitText("Review line")).navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Cancel")) { dismiss() } } }
    }
}
