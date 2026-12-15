import SwiftUI
import UIKit

/// A transient crop from the upright page. Vision bounds are converted once to top-left image pixels.
struct ReceiptLineSourceRegion {
    let image: CGImage
    let highlight: CGRect
    let pageHighlight: CGRect

    /// A scanner reference includes the orientation transform used by OCR. Never
    /// fall back to unverified pixel coordinates if that reference is unreadable.
    static func uprightPage(original: UIImage, reference: Data?) -> UIImage? {
        let page: UIImage?
        if let reference { page = UIImage(data: reference) } else { page = original }
        guard let page, page.imageOrientation == .up, page.cgImage != nil else { return nil }
        return page
    }

    init?(page: CGImage, bounds: CGRect) {
        guard let line = ReceiptWordReading.pixels(for: bounds, width: page.width, height: page.height) else { return nil }
        let pageRect = CGRect(x: 0, y: 0, width: page.width, height: page.height)
        let context = line.insetBy(dx: -max(8, line.height * 0.8), dy: -max(6, line.height * 0.55))
            .integral.intersection(pageRect)
        guard !context.isEmpty, let crop = page.cropping(to: context) else { return nil }
        image = crop
        // Both rectangles come from the same rounded pixels on the upright OCR image.
        pageHighlight = CGRect(x: line.minX / pageRect.width, y: line.minY / pageRect.height,
                               width: line.width / pageRect.width, height: line.height / pageRect.height)
        highlight = CGRect(x: (line.minX - context.minX) / context.width,
                           y: (line.minY - context.minY) / context.height,
                           width: line.width / context.width, height: line.height / context.height)
    }
}

/// The ordinary viewer keeps all available source pixels and EXIF orientation.
struct ReceiptInspectionPages {
    enum Destination: Hashable { case original, locator }

    struct Page {
        let image: UIImage
        let region: ReceiptLineSourceRegion?
    }

    let original: Page
    let locator: Page?

    init(original: UIImage, reference: Data?, bounds: CGRect?) {
        self.original = Page(image: original, region: nil)
        if let bounds, let upright = ReceiptLineSourceRegion.uprightPage(original: original, reference: reference),
           let pixels = upright.cgImage, let region = ReceiptLineSourceRegion(page: pixels, bounds: bounds) {
            locator = Page(image: upright, region: region)
        } else {
            locator = nil
        }
    }

    subscript(destination: Destination) -> Page? {
        switch destination {
        case .original: original
        case .locator: locator
        }
    }
}

struct ReceiptReadingEditor: View {
    let line: ReceiptDocumentPage.Line
    let region: ReceiptLineSourceRegion?
    let pageImage: CGImage?
    @Binding var draft: String
    @State private var strongerContrast = false

    var body: some View {
        Section {
            if let region {
                Image(region.image, scale: 1, label: Text(captureText("Original printed line")))
                    .resizable().scaledToFit()
                    .contrast(strongerContrast ? 1.8 : 1)
                    .overlay {
                        GeometryReader { geometry in
                            let box = region.highlight
                            Rectangle().strokeBorder(Theme.action, lineWidth: 2)
                                .frame(width: box.width * geometry.size.width, height: box.height * geometry.size.height)
                                .position(x: box.midX * geometry.size.width, y: box.midY * geometry.size.height)
                        }
                        .accessibilityHidden(true).allowsHitTesting(false)
                    }
                    .accessibilityValue(line.text)
                    .accessibilityIdentifier("receipt.reading.sourceRegion")
                Toggle(captureText("Increase print contrast"), isOn: $strongerContrast)
            }
            WorkingField(captureText("Reviewed line wording")) {
                TextField(captureText("Reviewed line wording"), text: $draft)
                    .textFieldStyle(WorkingInputStyle())
                    .submitLabel(.done)
                    .accessibilityIdentifier("receipt.reading.edit")
            }
            if let pageImage, region != nil {
                ForEach(line.wordReadings, id: \.wording) { choice in
                    if let bounds = choice.bounds,
                       let pixels = ReceiptWordReading.pixels(for: bounds, width: pageImage.width, height: pageImage.height),
                       let cell = pageImage.cropping(to: pixels) {
                        Image(decorative: cell, scale: 1).resizable().scaledToFit()
                            .frame(maxHeight: 52, alignment: .leading).contrast(strongerContrast ? 1.8 : 1)
                            .accessibilityHidden(true)
                    }
                    Button(String(format: captureText("Read “%@” as “%@”"), choice.word, choice.replacement)) {
                        draft = choice.wording
                    }
                }
                .disabled(draft != line.text)
            }
            Button { draft = line.text } label: {
                Label(captureText("Restore original wording"), systemImage: "arrow.uturn.backward")
            }.disabled(draft == line.text)
        } header: {
            HistoryHeading(captureText("Check the print"), symbol: "text.magnifyingglass")
        }
    }
}
