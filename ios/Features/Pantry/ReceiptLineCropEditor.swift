import CoreGraphics
import CryptoKit
import HouseholdClient
import SwiftUI

extension ReceiptLineCrop {
    /// Read visible pixels from a normalized source, discard all metadata and limit the outgoing rectangle.
    static func selected(from image: CGImage, rectangle: CGRect) throws -> Self {
        guard rectangle.minX >= 0, rectangle.minY >= 0, rectangle.maxX <= 1, rectangle.maxY <= 1,
              rectangle.width > 0, rectangle.height > 0, rectangle.width * rectangle.height < 1 else { throw ScanFailure.invalidImage }
        let region = CGRect(x: rectangle.minX * CGFloat(image.width), y: rectangle.minY * CGFloat(image.height),
            width: rectangle.width * CGFloat(image.width), height: rectangle.height * CGFloat(image.height)).integral
        guard let part = image.cropping(to: region) else { throw ScanFailure.invalidImage }
        let scale = min(1, 768 / CGFloat(part.width), 240 / CGFloat(part.height))
        let width = Int(CGFloat(part.width) * scale), height = Int(CGFloat(part.height) * scale)
        guard width >= 8, height >= 8 else { throw ScanFailure.invalidImage }
        var data = Data(count: width * height)
        try data.withUnsafeMutableBytes { storage in
            guard let context = CGContext(data: storage.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                throw ScanFailure.invalidImage
            }
            context.interpolationQuality = .high
            context.draw(part, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return try Self(width: width, height: height, pixels: data)
    }

    func sourceDigest(in image: CGImage, rectangle: CGRect) -> Data {
        let region = CGRect(x: rectangle.minX * CGFloat(image.width), y: rectangle.minY * CGFloat(image.height),
            width: rectangle.width * CGFloat(image.width), height: rectangle.height * CGFloat(image.height)).integral
        let geometry = [image.width, image.height, Int(region.minX), Int(region.minY), Int(region.width), Int(region.height), width, height]
        var hash = SHA256()
        hash.update(data: Data(("gray8/" + geometry.map(String.init).joined(separator: "/") + "/").utf8))
        hash.update(data: pixels)
        return Data(hash.finalize())
    }

    var previewImage: CGImage? {
        guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: .init(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

struct ReceiptLineCropEditor: View {
    let image: CGImage
    let select: (ReceiptLineCrop, Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var top = 0.35
    @State private var bottom = 0.55
    @State private var left = 0.02
    @State private var right = 0.98
    @State private var failed = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var errorFocused: Bool

    private var area: CGRect { CGRect(x: left, y: top, width: right-left, height: bottom-top) }

    var body: some View {
        NavigationStack {
            GeometryReader { bounds in
                // Leave a usable scrolling region for the controls even when a
                // large label or the error would otherwise fill the entire sheet.
                let compact = bounds.size.height < 500 || typeSize.isAccessibilitySize
                VStack(spacing: 0) {
                    source
                        .frame(maxWidth: .infinity, maxHeight: min(260, bounds.size.height * 0.30))
                        .padding(.horizontal, 16)
                    WorkingForm {
                        Section {
                            Text(pantryText("Frame only the printed line. Leave out personal details and nearby lines."))
                                .font(.callout).fixedSize(horizontal: false, vertical: true)
                            edge("Top edge", $top, 0...max(0, bottom-0.04))
                            edge("Bottom edge", $bottom, min(1, top+0.04)...1)
                            edge("Left edge", $left, 0...max(0, right-0.04))
                            edge("Right edge", $right, min(1, left+0.04)...1)
                        }
                        if compact {
                            Section { previewControls }
                        }
                    }
                    if !compact {
                        previewControls
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .background(Theme.surface)
                    }
                }
            }
            .background(Theme.canvas)
            .navigationTitle(pantryText("Choose the printed line"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(pantryText("Cancel")) { dismiss() } } }
        }.privacySensitive()
    }

    private var previewControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            if failed {
                Text(pantryText("Choose a smaller box around a legible line."))
                    .foregroundStyle(Theme.warning)
                    .accessibilityFocused($errorFocused)
            }
            Button(pantryText("Preview this crop")) {
                do {
                    let crop = try ReceiptLineCrop.selected(from: image, rectangle: area)
                    select(crop, crop.sourceDigest(in: image, rectangle: area))
                    dismiss()
                } catch {
                    failed = true
                    errorFocused = true
                }
            }
            .buttonStyle(PrimaryAction(journal: true))
            .accessibilityIdentifier("receipt.assistance.previewCrop")
            Text(pantryText("Previewing the crop won’t send it to OpenAI."))
                .font(.footnote).foregroundStyle(Theme.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // Keep the source in view while the edge controls scroll, including at large text sizes.
    private var source: some View {
        Image(image, scale: 1, label: Text(pantryText("Source image with selected rectangle")))
            .resizable().scaledToFit()
            .overlay {
                Canvas { context, size in
                    let box = area.applying(CGAffineTransform(scaleX: size.width, y: size.height))
                    var dimming = Path(CGRect(origin: .zero, size: size))
                    dimming.addRect(box)
                    context.fill(dimming, with: .color(.black.opacity(0.58)), style: FillStyle(eoFill: true))
                    context.stroke(Path(box), with: .color(.black), lineWidth: 3)
                    context.stroke(Path(box), with: .color(.white), lineWidth: 1.5)
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
    }

    private func edge(_ title: String, _ value: Binding<Double>, _ bounds: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ShopValuePair {
                Text(pantryText(title)).font(.body.weight(.medium))
                Text(value.wrappedValue.formatted(.percent.precision(.fractionLength(0))))
                    .monospacedDigit().foregroundStyle(Theme.secondary)
            }.accessibilityHidden(true)
            Slider(value: Binding(get: { value.wrappedValue }, set: {
                value.wrappedValue = min(bounds.upperBound, max(bounds.lowerBound, $0))
            }), in: 0...1)
            .frame(minHeight: 44)
            .accessibilityLabel(pantryText(title))
        }
    }
}
