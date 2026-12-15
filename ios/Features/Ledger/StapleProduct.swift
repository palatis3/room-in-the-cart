import CryptoKit
import Foundation

/// A visual shopping preference. It never substitutes for a reviewed purchase,
/// a package conversion, or a stock match.
struct StapleProduct: Codable, Equatable, Sendable, Identifiable {
    struct Scope: Codable, Equatable, Sendable {
        let workspace: UUID
        let owner: String

        init(workspace: UUID, adult: CapturePrivateIdentity) {
            self.workspace = workspace
            let fields = [Optional(adult.actorID.uuidString), adult.subject, adult.householdID, adult.memberID, adult.role]
            let bytes = (try? JSONEncoder().encode(fields)) ?? Data()
            owner = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        }
    }

    struct Choice: Codable, Equatable, Sendable {
        var detail = ""
        var barcode = ""
        var photo: Data?

        var trimmed: Self {
            Self(detail: detail.trimmingCharacters(in: .whitespacesAndNewlines),
                 barcode: barcode.trimmingCharacters(in: .whitespacesAndNewlines), photo: photo)
        }

        var validDetail: Bool { (try? PackageRowPhoto.normalizedCue(detail)) == detail }
        var validBarcode: Bool { barcode.isEmpty || CapturedBarcode.checksGTIN(barcode) }
        var label: String { barcode.isEmpty ? detail : detail + " · " + barcode }

        func validate() throws {
            guard validDetail, validBarcode else { throw ScanFailure.invalidText }
            if let photo {
                guard photo.count <= PackageRowPhoto.maximumBytes, PackageRowPhoto.validThumbnail(photo) else {
                    throw ScanFailure.invalidImage
                }
                try ScanImageNormalizer.validateReference(photo)
            }
        }

        func sameProduct(as other: Self) -> Bool {
            if !barcode.isEmpty, !other.barcode.isEmpty {
                return String(("000000" + barcode).suffix(14)) == String(("000000" + other.barcode).suffix(14))
            }
            return StapleProduct.key(detail) == StapleProduct.key(other.detail) && photo == other.photo
        }
    }

    var id = UUID()
    let scope: Scope
    let name: String
    let preferred: Choice
    let backup: Choice?
    let ask: Bool

    /// Only combine capitalization and extra spaces. In particular, keep
    /// different sizes, accents, and "without" wording separate.
    static func key(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    func validate() throws {
        guard !Self.key(name).isEmpty, name.utf8.count <= 512,
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !preferred.barcode.isEmpty || preferred.photo != nil || Self.key(preferred.detail) != Self.key(name),
              backup?.sameProduct(as: preferred) != true else { throw ScanFailure.invalidText }
        try preferred.validate()
        try backup?.validate()
    }
}
