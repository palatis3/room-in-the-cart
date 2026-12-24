import AVFoundation
import CoreTransferable
import ImageIO
import UniformTypeIdentifiers

/// A clip is a temporary source for visible recipe text. Only reviewed
/// excerpts may enter the same private editor used for a pasted caption.
struct RecipeClipExcerpt: Identifiable, Sendable, Equatable {
    let second: Int
    var text: String
    var selected = false
    var startsNewDish = false
    var id: Int { second }
}

struct RecipeClip: Sendable, Transferable {
    let excerpts: [RecipeClipExcerpt]
    static let maxBytes = 64 * 1024 * 1024
    static let maxSeconds: Double = 90
    static let sampleLimit = 12

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            // The file belongs to the picker. Complete extraction inside
            // the import closure so we never copy or retain the clip.
            try await Self.read(received.file)
        }
    }

    static func samplePoints(for seconds: Double) throws -> [Double] {
        guard seconds.isFinite, seconds > 0, seconds <= maxSeconds else { throw ScanFailure.tooLarge }
        let count = min(sampleLimit, max(1, Int(seconds)))
        return (0..<count).map { (Double($0) + 0.5) * seconds / Double(count) }
    }

    static func append(_ text: String, second: Int, to excerpts: inout [RecipeClipExcerpt]) throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // Never collapse different quantities, or measurement casing.
        let key: (String) -> [Substring] = { $0.split(whereSeparator: \.isWhitespace) }
        // Repeated subtitles from an adjacent frame are one excerpt. Two
        // recipes may legitimately call for exactly the same ingredient.
        if let previous = excerpts.last, key(previous.text) == key(text) { return }
        guard excerpts.count < sampleLimit, second >= 0, second <= Int(maxSeconds),
              !excerpts.contains(where: { $0.second == second }) else { throw ScanFailure.invalidText }
        try ScanLimits.text(text)
        excerpts.append(.init(second: second, text: text))
    }

    static func combined(_ excerpts: [RecipeClipExcerpt], with caption: String) throws -> String {
        let chosen = excerpts.filter(\.selected)
        guard !chosen.isEmpty, chosen.count <= sampleLimit else { throw ScanFailure.invalidText }
        var result = caption
        for excerpt in chosen {
            let clean = excerpt.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { throw ScanFailure.invalidText }
            try ScanLimits.text(clean)
            let separator = result.isEmpty ? "" : (excerpt.startsNewDish ? "\n---\n" : "\n")
            result += separator + clean
            try ScanLimits.text(result)
        }
        return result
    }

    static func read(_ file: URL) async throws -> RecipeClip {
        guard file.isFileURL else { throw ScanFailure.unavailable }
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink == false, let size = info.fileSize,
              (1...maxBytes).contains(size) else { throw ScanFailure.tooLarge }
        try Task.checkCancellation()
        let asset = AVURLAsset(url: file, options: [
            AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
        ])
        let duration = try await asset.load(.duration)
        let points = try samplePoints(for: duration.seconds)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ScanFailure.unavailable }
        let sizeInPixels = try await track.load(.naturalSize)
        guard sizeInPixels.width > 0, sizeInPixels.height > 0, max(sizeInPixels.width, sizeInPixels.height) <= 4096,
              sizeInPixels.width * sizeInPixels.height <= 9_000_000 else { throw ScanFailure.tooLarge }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1440, height: 1440)
        let tolerance = CMTime(seconds: 0.2, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        var excerpts = [RecipeClipExcerpt]()
        for point in points {
            try Task.checkCancellation()
            let time = CMTime(seconds: point, preferredTimescale: 600)
            let image = try await generator.image(at: time).image
            let bytes = try jpeg(image)
            do {
                let reading = try await OnDeviceTextCapture().recognize(bytes)
                try append(reading.text, second: Int(point), to: &excerpts)
            } catch CaptureFailure.noText { continue }
        }
        try Task.checkCancellation()
        guard !excerpts.isEmpty else { throw CaptureFailure.noText }
        return RecipeClip(excerpts: excerpts)
    }

    private static func jpeg(_ image: CGImage) throws -> Data {
        let bytes = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw CaptureFailure.imageUnavailable }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw CaptureFailure.imageUnavailable }
        return bytes as Data
    }
}
