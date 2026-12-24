import CoreText
import CoreTransferable
import PDFKit
import RecordArchive
import UIKit
import UniformTypeIdentifiers

/// The renderer never receives a stored record, its private notes, filing, links or source evidence.
struct CookbookCard: Identifiable, Sendable {
    let id: String
    let title: String
    let yield: String
    let ingredients: [String]
    let steps: [String]
    var chapter = ""
    var note = ""
    var translation = ""
    var photo: Data?

    init(id: String, recipe: ImportedRecipe) {
        self.id = id
        title = recipe.title
        yield = recipe.yieldText
        ingredients = recipe.ingredients
        steps = recipe.steps
    }

    var chapterName: String { chapter.trimmingCharacters(in: .whitespacesAndNewlines) }
    var needsWritingSpace: Bool {
        ingredients.isEmpty && steps.isEmpty && photo == nil &&
        translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var textBytes: Int {
        ([title, yield, chapter, note, translation] + ingredients + steps).reduce(0) { $0 + $1.utf8.count }
    }
}

enum FamilyCookbookPDF {
    static let maxCards = 12
    private static let page = CGRect(x: 0, y: 0, width: 612, height: 792)
    private static let plum = UIColor(red: 0.33, green: 0.15, blue: 0.34, alpha: 1)
    private static let green = UIColor(red: 0.13, green: 0.35, blue: 0.27, alpha: 1)

    /// Chapters follow the first occurrence of each name. Cards keep their selection order within a chapter.
    static func ordered(_ cards: [CookbookCard]) -> [CookbookCard] {
        var seen = Set<String>()
        return cards.map(\.chapterName).filter { seen.insert($0).inserted }.flatMap { name in
            cards.filter { $0.chapterName == name }
        }
    }

    static func render(_ cards: [CookbookCard]) throws -> Data {
        guard (1...maxCards).contains(cards.count), Set(cards.map(\.id)).count == cards.count,
              cards.reduce(0, { $0 + $1.textBytes }) <= 256 * 1024 else { throw ArchiveError.tooLarge }
        var pageNumber = 0
        var failure: Error?
        let data = UIGraphicsPDFRenderer(bounds: page).pdfData { renderer in
            do {
                for card in ordered(cards) {
                    try autoreleasepool {
                        let text = body(card)
                        let framesetter = CTFramesetterCreateWithAttributedString(text)
                        var offset = 0
                        while offset < text.length {
                            try Task.checkCancellation()
                            guard pageNumber < 120 else { throw ArchiveError.tooLarge }
                            pageNumber += 1
                            renderer.beginPage()
                            let context = renderer.cgContext
                            furniture(pageNumber)
                            var top: CGFloat = 76
                            if offset == 0, let bytes = card.photo {
                                guard let image = UIImage(data: bytes) else { throw ArchiveError.unavailable }
                                let scale = min(504 / image.size.width, 196 / image.size.height)
                                let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                                image.draw(in: CGRect(origin: CGPoint(x: page.midX - size.width / 2, y: top), size: size))
                                top += size.height + 16
                            }
                            context.saveGState()
                            context.textMatrix = .identity
                            context.translateBy(x: 0, y: page.height)
                            context.scaleBy(x: 1, y: -1)
                            let path = CGPath(rect: CGRect(x: 54, y: 68, width: 504, height: page.height - top - 68),
                                              transform: nil)
                            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: offset, length: 0), path, nil)
                            CTFrameDraw(frame, context)
                            context.restoreGState()
                            let length = CTFrameGetVisibleStringRange(frame).length
                            guard length > 0 else { throw ArchiveError.invalidRecipe }
                            offset += length
                            if offset == text.length, card.needsWritingSpace {
                                let count = CFArrayGetCount(CTFrameGetLines(frame))
                                guard count > 0 else { throw ArchiveError.invalidRecipe }
                                var baseline = CGPoint.zero
                                CTFrameGetLineOrigins(frame, CFRange(location: count - 1, length: 1), &baseline)
                                let last = page.height - path.boundingBox.minY - baseline.y
                                writingSpace(below: last + 32, in: context)
                            }
                        }
                    }
                }
            } catch { failure = error }
        }
        if let failure { throw failure }
        guard data.count <= 32 * 1024 * 1024 else { throw ArchiveError.tooLarge }
        return data
    }

    /// A recipe saved as a title can become a handwritten family card.
    /// Leave long pages intact and never invent ingredients or directions.
    private static func writingSpace(below top: CGFloat, in context: CGContext) {
        let available = page.height - 84 - top
        guard available >= 210 else { return }
        let labels: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13, weight: .bold), .foregroundColor: green
        ]
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(plum.withAlphaComponent(0.3).cgColor)
        context.setLineWidth(0.8)
        for (index, heading) in ["Ingredients / Ingredientes", "Method / Preparación"].enumerated() {
            let y = top + CGFloat(index) * available / 2
            (heading as NSString).draw(at: CGPoint(x: 54, y: y), withAttributes: labels)
            let rows = Int((available / 2 - 30) / 31)
            for row in 1...rows {
                let baseline = y + 15 + CGFloat(row) * 31
                context.move(to: CGPoint(x: 54, y: baseline))
                context.addLine(to: CGPoint(x: page.width - 54, y: baseline))
            }
            context.strokePath()
        }
    }

    private static func furniture(_ number: Int) {
        let labels: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: green, .kern: 0.9
        ]
        ("FAMILY COOKBOOK  /  RECETARIO FAMILIAR" as NSString).draw(at: CGPoint(x: 54, y: 37), withAttributes: labels)
        ("Page / Página  \(number)" as NSString).draw(at: CGPoint(x: 54, y: 742), withAttributes: labels)
        plum.setFill()
        UIRectFill(CGRect(x: 54, y: 59, width: 504, height: 1))
        UIRectFill(CGRect(x: 54, y: 731, width: 504, height: 0.75))
    }

    private static func body(_ card: CookbookCard) -> NSAttributedString {
        let text = NSMutableAttributedString(string: "")
        func append(_ value: String, font: UIFont = .systemFont(ofSize: 14), color: UIColor = .black, before: CGFloat = 0) {
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 3
            paragraph.paragraphSpacing = 5
            paragraph.paragraphSpacingBefore = before
            text.append(NSAttributedString(string: value + "\n", attributes: [
                .font: font, .foregroundColor: color, .paragraphStyle: paragraph
            ]))
        }
        func heading(_ value: String) {
            append(value, font: .systemFont(ofSize: 13, weight: .bold), color: green, before: 11)
        }
        if !card.chapterName.isEmpty { heading("Chapter / Capítulo   ·   " + card.chapterName) }
        append(card.title, font: UIFont(name: "Georgia-Bold", size: 26) ?? .boldSystemFont(ofSize: 26), color: plum)
        if !card.yield.isEmpty { append("Yield / Porciones   ·   " + card.yield, color: green) }
        if !card.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            heading("Family note / Nota familiar")
            append(card.note, font: UIFont(name: "Georgia-Italic", size: 15) ?? .italicSystemFont(ofSize: 15), color: plum)
        }
        if !card.ingredients.isEmpty {
            heading("Ingredients / Ingredientes")
            for line in card.ingredients { append("•  " + line) }
        }
        if !card.steps.isEmpty {
            heading("Method / Preparación")
            for (index, step) in card.steps.enumerated() { append("\(index + 1).  " + step) }
        }
        if !card.translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            heading("Family translation / Traducción de la familia")
            append(card.translation)
        }
        return text
    }
}

/// Approval belongs to one immutable rendering. A fresh preview always starts with zero approved pages.
struct CookbookReview: Identifiable {
    let id = UUID()
    let document: PDFDocument
    private let bytes: Data
    private let authorize: RecordsToolsModel.Authorization
    private(set) var approved = Set<Int>()
    var hasPermission = false

    init(bytes: Data, authorize: @escaping RecordsToolsModel.Authorization) throws {
        guard let document = PDFDocument(data: bytes), document.pageCount > 0 else { throw ArchiveError.unavailable }
        self.document = document
        self.bytes = bytes
        self.authorize = authorize
    }

    mutating func approve(_ index: Int) {
        guard (0..<document.pageCount).contains(index) else { return }
        approved.insert(index)
    }

    @MainActor var share: CookbookShare? {
        guard hasPermission, approved.count == document.pageCount, authorize() else { return nil }
        return CookbookShare(bytes: bytes, authorize: authorize)
    }
}

struct CookbookShare: Transferable {
    fileprivate let bytes: Data
    fileprivate let authorize: RecordsToolsModel.Authorization

    func export() async throws -> Data {
        guard await authorize() else { throw ArchiveError.staleReview }
        return bytes
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .pdf) { try await $0.export() }
            .suggestedFileName("Family-Cookbook-Recetario.pdf")
    }
}
