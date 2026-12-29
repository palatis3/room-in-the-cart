import CoreDomain
import Foundation
import Combine

/// A combination is a private worksheet. Only the selected foods and the adult's
/// optional targets survive saving. Look up free balances again on every review.
struct PrivateMealIdea: Codable, Equatable, Identifiable {
    struct Food: Codable, Equatable, Identifiable {
        let id: UUID
        let name: String
        var amount = ""
        var unit: UnitOfMeasure = .count

        var target: Quantity? {
            guard let number = ThreeFoods.Food.number(amount), number > .zero else { return nil }
            return Quantity(amount: number, unit: unit, originalLiteral: amount)
        }

        var valid: Bool {
            WholePantryMeals.validName(name) && amount.count <= 12 && (amount.isEmpty || target != nil)
        }

        func shortfall(in balances: [UUID: Quantity]) -> Quantity? {
            guard let available = balances[id] else { return nil }
            return recipePortionShortfall(required: target, measurements: [available])
        }
    }

    let id: UUID
    let style: WholePantryMeals.Style
    var foods: [Food]

    var valid: Bool {
        (2...6).contains(foods.count) && Set(foods.map(\.id)).count == foods.count &&
            Set(foods.map { TonightMealModel.Food.nameKey($0.name) }).count == foods.count &&
            foods.allSatisfy(\.valid)
    }

    func sameCombination(as other: Self) -> Bool {
        style == other.style && foods.count == other.foods.count &&
            foods.allSatisfy { food in other.foods.contains { $0.id == food.id && $0.name == food.name } }
    }

    func current(in identities: [String: UUID]) -> Bool {
        foods.allSatisfy { identities[$0.name] == $0.id }
    }
}

@MainActor final class PrivateMealIdeaStore: ObservableObject {
    private struct File: Codable {
        let version: Int
        let origin: UUID
        let owner: String
        let drafts: [PrivateMealIdea]
    }
    private let folder: URL
    private static let sizeLimit = 262_144
    @Published private(set) var generation = UUID()

    init(folder: URL) { self.folder = folder }

    private func file(_ scope: PantryDigestScope) -> URL {
        folder.appendingPathComponent(scope.origin.uuidString, isDirectory: true)
            .appendingPathComponent(scope.owner + ".json")
    }

    func read(_ access: PantryDigestAccess) throws -> [PrivateMealIdea] {
        guard access.authorized() else { throw PantryDigestFailure.changed }
        let path = file(access.scope)
        guard FileManager.default.fileExists(atPath: path.path) else { return [] }
        try PantryArchiveFiles.requireDirectory(path.deletingLastPathComponent())
        let data = try PantryArchiveFiles.read(path, maximum: Self.sizeLimit)
        let value = try JSONDecoder().decode(File.self, from: data)
        guard value.version == 1, value.origin == access.scope.origin, value.owner == access.scope.owner,
              value.drafts.count <= 64, Set(value.drafts.map(\.id)).count == value.drafts.count,
              value.drafts.allSatisfy(\.valid), access.authorized() else { throw PantryDigestFailure.invalid }
        return value.drafts
    }

    func replace(_ expected: PrivateMealIdea?, with next: PrivateMealIdea?, access: PantryDigestAccess) throws {
        var drafts = try read(access)
        guard let id = (expected ?? next)?.id,
              drafts.first(where: { $0.id == id }) == expected else { throw PantryDigestFailure.changed }
        drafts.removeAll { $0.id == id }
        if let next {
            guard next.id == id, next.valid, expected?.sameCombination(as: next) != false,
                  !drafts.contains(where: { $0.sameCombination(as: next) }) else { throw PantryDigestFailure.invalid }
            guard drafts.count < 64 else { throw PantryDigestFailure.capacity }
            drafts.append(next)
        }
        guard access.authorized() else { throw PantryDigestFailure.changed }
        let path = file(access.scope)
        if drafts.isEmpty {
            try FileManager.default.removeItem(at: path)
        } else {
            let value = File(version: 1, origin: access.scope.origin, owner: access.scope.owner, drafts: drafts)
            let data = try JSONEncoder().encode(value)
            guard data.count <= Self.sizeLimit else { throw PantryDigestFailure.capacity }
            try PantryArchiveFiles.directory(path.deletingLastPathComponent(), create: true)
            try data.write(to: path, options: [.atomic, .completeFileProtection])
            try PantryArchiveFiles.protect(path, permissions: 0o600)
        }
        generation = UUID()
    }

    // A draft may include a name from any erased batch, including on partial erasure.
    func erase(origin: UUID) throws {
        let directory = folder.appendingPathComponent(origin.uuidString, isDirectory: true)
        if FileManager.default.fileExists(atPath: directory.path) {
            try PantryArchiveFiles.requireDirectory(directory)
            try FileManager.default.removeItem(at: directory)
        }
        generation = UUID()
    }
}
