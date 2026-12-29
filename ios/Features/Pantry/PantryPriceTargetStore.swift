import CoreDomain
import CryptoKit
import Foundation
import Combine

struct PantryPriceTarget: Codable, Equatable, Identifiable, Sendable {
    let id: Data
    let sourceID: UUID
    let sourceRevision: Int64
    let minor: Int64
    // Older local records saved only a basis digest. Never infer a currency
    // from this iPhone’s region or retain a product name after erasure.
    let currencyCode: String?

    /// A stable, opaque reference for distinguishing equally priced targets.
    /// It exposes neither the source UUID nor the product digest.
    var reviewCode: String {
        let digest = SHA256.hash(data: Data(sourceID.uuidString.utf8) + id)
        return digest.prefix(4).map { String(format: "%02X", $0) }.joined()
    }

    init(row: PrivatePriceEvidence, minor: Int64) throws {
        guard let basis = PantryPriceBasis(row), Self.range.contains(minor) else { throw PantryDigestFailure.invalid }
        id = try basis.identifier()
        sourceID = row.id
        sourceRevision = row.revision
        self.minor = minor
        currencyCode = basis.currency
    }

    static let range: ClosedRange<Int64> = 0...1_000_000_000_000
    var valid: Bool {
        id.count == 32 && sourceRevision > 0 && Self.range.contains(minor)
            && (currencyCode.map { PrivatePriceEvidence.supportedCurrencies.contains($0) } ?? true)
    }
}

@MainActor final class PantryPriceTargetStore: ObservableObject {
    private struct Document: Codable {
        let version: Int
        let origin: UUID
        let owner: String
        let values: [PantryPriceTarget]
    }

    @Published private(set) var generation = UUID()
    private let folder: URL
    init(folder: URL) { self.folder = folder }
    private func file(_ scope: PantryDigestScope) -> URL {
        folder.appendingPathComponent(scope.origin.uuidString, isDirectory: true).appendingPathComponent(scope.owner + ".json")
    }

    func load(_ scope: PantryDigestScope) throws -> [PantryPriceTarget] {
        let url = file(scope)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let record = try JSONDecoder().decode(Document.self, from: PantryArchiveFiles.read(url, maximum: 65_536))
        guard record.version == 1, record.origin == scope.origin, record.owner == scope.owner,
              record.values.count <= 128, record.values.allSatisfy(\.valid),
              Set(record.values.map(\.id)).count == record.values.count else { throw PantryDigestFailure.invalid }
        return record.values
    }

    func replace(_ previous: PantryPriceTarget?, with value: PantryPriceTarget?,
                 scope: PantryDigestScope, authorized: () -> Bool) throws {
        guard authorized(), let key = previous?.id ?? value?.id else { throw PantryDigestFailure.changed }
        var values = try load(scope)
        guard values.first(where: { $0.id == key }) == previous else { throw PantryDigestFailure.changed }
        values.removeAll { $0.id == key }
        if let value {
            guard value.valid, value.id == key else { throw PantryDigestFailure.invalid }
            guard values.count < 128 else { throw PantryDigestFailure.capacity }
            values.insert(value, at: 0)
        }
        let url = file(scope)
        guard authorized() else { throw PantryDigestFailure.changed }
        if values.isEmpty {
            try FileManager.default.removeItem(at: url)
        } else {
            let data = try JSONEncoder().encode(Document(version: 1, origin: scope.origin, owner: scope.owner, values: values))
            guard data.count <= 65_536 else { throw PantryDigestFailure.capacity }
            try PantryArchiveFiles.directory(url.deletingLastPathComponent(), create: true)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            try PantryArchiveFiles.protect(url, permissions: 0o600)
        }
        generation = UUID()
    }

    func erase(origin: UUID) throws {
        let directory = folder.appendingPathComponent(origin.uuidString, isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
        generation = UUID()
    }
}
