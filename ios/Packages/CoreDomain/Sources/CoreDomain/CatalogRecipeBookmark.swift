import Foundation

/// A local adult's reference to a published catalog edition. The authoritative
/// recipe text stays in the app bundle, including editions retained for reading.
public struct CatalogRecipeBookmark: Codable, Equatable, Hashable, Sendable {
    public let owner: String
    public let recipeID: UUID
    public let revision: Int

    public init(owner: String, recipeID: UUID, revision: Int) {
        self.owner = owner
        self.recipeID = recipeID
        self.revision = revision
    }

    /// An ordinary update may retain an earlier edition for reading. Removal
    /// from the readable catalog withdraws the content even while offline.
    public func recipe(in readableCatalog: [MealTemplate], workspace: LedgerWorkspace) -> MealTemplate? {
        let edition = readableCatalog.filter { $0.id == recipeID && $0.revision == revision }
        guard edition.count == 1, let recipe = edition.first,
              BundledDinnerRegistry.contains(recipe, in: edition, workspace: workspace) else { return nil }
        return recipe
    }
}

public extension LedgerWorkspace {
    mutating func saveCatalogRecipe(_ recipe: MealTemplate, owner: String, currentCatalog: [MealTemplate]) throws {
        guard BundledDinnerRegistry.contains(recipe, in: currentCatalog, workspace: self) else {
            throw DinnerPlanningError.stalePreview
        }
        try addCatalogBookmark(CatalogRecipeBookmark(owner: owner, recipeID: recipe.id, revision: recipe.revision))
    }

    /// Undo an explicit removal while the exact published edition remains readable.
    mutating func restoreCatalogRecipe(_ bookmark: CatalogRecipeBookmark, owner: String, readableCatalog: [MealTemplate]) throws {
        guard bookmark.owner == owner else { throw DinnerPlanningError.forbidden }
        guard bookmark.recipe(in: readableCatalog, workspace: self) != nil else { throw DinnerPlanningError.stalePreview }
        try addCatalogBookmark(bookmark)
    }

    private mutating func addCatalogBookmark(_ bookmark: CatalogRecipeBookmark) throws {
        guard !catalogRecipeBookmarks.contains(bookmark) else { return }
        try Self.validateBookmark(bookmark)
        guard catalogRecipeBookmarks.count < 2000 else { throw LedgerError.invalid("catalogRecipeBookmarks") }
        catalogRecipeBookmarks.append(bookmark)
    }

    mutating func removeCatalogRecipe(_ bookmark: CatalogRecipeBookmark, owner: String) throws {
        guard bookmark.owner == owner else { throw DinnerPlanningError.forbidden }
        catalogRecipeBookmarks.removeAll { $0 == bookmark }
    }

    internal func validateCatalogRecipeBookmarks() throws {
        guard catalogRecipeBookmarks.count <= 2000, Set(catalogRecipeBookmarks).count == catalogRecipeBookmarks.count
        else { throw LedgerError.invalid("catalogRecipeBookmarks") }
        for bookmark in catalogRecipeBookmarks { try Self.validateBookmark(bookmark) }
    }

    private static func validateBookmark(_ bookmark: CatalogRecipeBookmark) throws {
        guard bookmark.owner.utf8.count == 64, bookmark.owner.utf8.allSatisfy({
            (48...57).contains($0) || (97...102).contains($0)
        }), bookmark.revision >= 1 else { throw LedgerError.invalid("catalogRecipeBookmark") }
    }
}
