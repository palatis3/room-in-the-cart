import CoreDomain
import SwiftUI

func currentStopSourceText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "CurrentStopSearch")
}

struct CurrentStopSearchHit {
    var fields: [ShoppingSearchEvidence] = []
    var spansFields = false
    var photoCue = false

    func contains(_ field: ShoppingSearchEvidence.Field) -> Bool {
        fields.contains { $0.field == field }
    }

    var noteCaption: CurrentStopSourceCaption {
        !spansFields && contains(.lineNote) ? .matchedNote : .note
    }

    var departmentCaption: CurrentStopSourceCaption {
        spansFields ? .savedDepartment : .department
    }

    static let rowEntryLimit = 2

    var originalFields: [ShoppingSearchEvidence] {
        fields.filter { $0.field == .originalEntry || $0.field == .contributionNote }
    }
}

enum CurrentStopSourceCaption: Equatable {
    case name, note, matchedNote, department, savedDepartment, photo, matchedPhoto, earlierPhoto, matchedEarlierPhoto, entry, entryNote

    var title: String {
        switch self {
        case .name: currentStopSourceText("Matching item name")
        case .note: currentStopSourceText("List note")
        case .matchedNote: currentStopSourceText("Matching list note")
        case .savedDepartment: currentStopSourceText("List department")
        case .department: currentStopSourceText("Matching department")
        case .photo: currentStopSourceText("Photo cue")
        case .matchedPhoto: currentStopSourceText("Matching photo cue")
        case .earlierPhoto: currentStopSourceText("Photo cue from an earlier trip")
        case .matchedEarlierPhoto: currentStopSourceText("Matching photo cue from an earlier trip")
        case .entry: currentStopSourceText("Original list entry")
        case .entryNote: currentStopSourceText("Note on original entry")
        }
    }

    var journalKind: JournalSourceKind? {
        switch self {
        case .name, .note, .matchedNote, .entry, .entryNote: .shoppingList
        case .department, .savedDepartment, .photo, .matchedPhoto, .earlierPhoto, .matchedEarlierPhoto: nil
        }
    }

    static func photoCue(for photo: PackageRowPhoto, matched: Bool) -> Self {
        if let original = photo.originalTarget, photo.association != nil,
           original.containerID != photo.target.containerID {
            return matched ? .matchedEarlierPhoto : .earlierPhoto
        }
        return matched ? .matchedPhoto : .photo
    }

    // An arbitrary prefix could omit the qualification that changes the meaning of a note.
    func rowLiteral(_ text: String) -> String {
        text.count > 195 ? currentStopSourceText("Read the full text in Item details.") : text
    }

    func spoken(_ text: String) -> String { title + ", " + rowLiteral(text) }
}

/// Keep the source outside the literal so language changes never rewrite a shopper's words.
struct CurrentStopSourceText: View {
    let caption: CurrentStopSourceCaption
    let literal: String
    var fullText = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            JournalSourceLabel(kind: caption.journalKind, title: caption.title).font(.caption).foregroundStyle(Theme.secondary)
            Text(verbatim: fullText ? literal : caption.rowLiteral(literal))
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}


/// A private dinner is visible in the aisle only while its current occurrence
/// still owns the contribution. A combined row keeps its whole shopping amount.
struct AisleDinner: Identifiable {
    let id: UUID
    let title: String
    let lineIDs: Set<UUID>

    static func choices(in shop: ShoppingLedger) -> [Self] {
        let rows = Set(shop.lines.lazy.filter { !$0.isTrashed && !$0.isHandled }.map(\.id))
        let sources = Dictionary(grouping: shop.contributions.filter { $0.removedAt == nil && rows.contains($0.lineID) }, by: \.id)
        return shop.mealOccurrences.compactMap { meal in
            guard meal.removedAt == nil, !meal.isHidden, meal.carryover == nil else { return nil }
            let ids = Set(meal.ingredientContributionIDs.compactMap { id -> UUID? in
                guard let entries = sources[id], entries.count == 1, let source = entries.first,
                      source.source == .meal(occurrenceID: meal.id) else { return nil }
                return source.lineID
            })
            return ids.isEmpty ? nil : Self(id: meal.id, title: meal.title, lineIDs: ids)
        }
    }

    func combinedAmounts(in shop: ShoppingLedger) -> [UUID: [String]] {
        let active = shop.contributions.filter { $0.removedAt == nil && lineIDs.contains($0.lineID) }
        return Dictionary(grouping: active, by: \.lineID).compactMapValues { members in
            let selected = members.filter { $0.source == .meal(occurrenceID: id) }
            guard !selected.isEmpty && selected.count < members.count else { return nil }
            return selected.map(\.sourceQuantityLabel)
        }
    }

    /// A whole row can include another dinner's demand. Show a row to check,
    /// never assert how much of its unmet demand belongs to any one dinner.
    func stillOnList(in shop: ShoppingLedger, excluding excluded: Set<UUID>) -> [ShoppingLine] {
        shop.lines.filter {
            lineIDs.contains($0.id) && !excluded.contains($0.id) && !$0.isTrashed && !$0.isHandled &&
                !$0.isChecked && $0.dinnerAtHomeAt == nil && $0.eligibleForStop(named: shop.currentStop.name)
        }
    }
}
