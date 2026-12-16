import CoreDomain
import CoreImage.CIFilterBuiltins
import SwiftUI

func leftoverLabelText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "LeftoverLabels")
}

/// Only the printed fields go into the shared image. The QR contains the
/// opaque code alone. Keep reservation names, recipients and shelf notes out.
struct LeftoverLabelCard: View {
    let label: LeftoverLabel
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: label.name)
                .marketJournalTitle(.title2)
                .fixedSize(horizontal: false, vertical: true)
            Label(pantryLocationName(label.location), systemImage: label.location.batchSymbol)
                .font(.headline)
            LabeledContent(cookCompletionText("Cooked at"),
                value: label.cookedAt.formatted(date: .abbreviated, time: .shortened))
                .font(.subheadline)
            VStack(spacing: 6) {
                LabeledContent(leftoverLabelText("Portions"), value: pantryBatchAmount(label.portions))
                LabeledContent(leftoverLabelText("Reserved"), value: pantryBatchAmount(label.reserved))
                Divider()
                LabeledContent(leftoverLabelText("Available when labeled"), value: pantryBatchAmount(label.available))
                    .font(.headline)
            }
            .monospacedDigit().padding(12)
            .foregroundStyle(Theme.onSelection)
            .background(Theme.selection, in: RoundedRectangle(cornerRadius: 12))
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(spacing: 10))
            layout {
                if let qr = Self.qrImage(label.code) {
                    Image(uiImage: qr).interpolation(.none).resizable()
                        .frame(width: 90, height: 90)
                        .padding(10).background(.white, in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: label.code.text).font(.subheadline.monospaced().weight(.bold))
                        .accessibilityLabel(leftoverLabelText("Private code"))
                        .accessibilityValue(Text(verbatim: label.code.text).speechSpellsOutCharacters())
                    Text(leftoverLabelText("Check before serving. Open Leftover labels in My Pantry on this device."))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(Theme.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pantryPaper()
    }

    private static let qrContext = CIContext()

    static func qrImage(_ code: LeftoverCode) -> UIImage? {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(code.payload.utf8)
        generator.correctionLevel = "M"
        guard let result = generator.outputImage?.samplingNearest().transformed(by: CGAffineTransform(scaleX: 16, y: 16)),
              let image = qrContext.createCGImage(result, from: result.extent) else { return nil }
        return UIImage(cgImage: image)
    }

    static func export(_ label: LeftoverLabel) -> UIImage? {
        // Give paper a stable width and appearance while letting long dish names wrap.
        let content = LeftoverLabelCard(label: label)
            .frame(width: 360).fixedSize(horizontal: false, vertical: true)
            .environment(\.colorScheme, .light)
            .environment(\.dynamicTypeSize, .medium)
            .background(.white)
            .overlay(RoundedRectangle(cornerRadius: 23).strokeBorder(Color.gray, lineWidth: 0.75))
        let renderer = ImageRenderer(content: content)
        renderer.scale = 4
        return renderer.uiImage
    }
}

/// Keep the cutout at most four inches wide on a full sheet.
private final class LeftoverLabelPage: UIPrintPageRenderer {
    private let image: UIImage
    init(image: UIImage) { self.image = image; super.init() }
    override var numberOfPages: Int { 1 }
    override func drawContentForPage(at pageIndex: Int, in rect: CGRect) {
        let size = image.size
        let scale = min(min(rect.width, 288) / size.width, rect.height / size.height)
        image.draw(in: CGRect(origin: rect.origin, size: CGSize(width: size.width * scale, height: size.height * scale)))
    }
}

struct LeftoverLabelActions: View {
    let label: LeftoverLabel
    @StateObject private var printSession = GroceryPrintSession()
    @Environment(\.scenePhase) private var scene
    @State private var exported: UIImage?
    @State private var failed = false

    var body: some View {
        Section {
            if let exported {
                Button {
                    guard scene == .active else { return }
                    printSession.present(LeftoverLabelPage(image: exported))
                } label: {
                    PantryRouteLabel(leftoverLabelText("Print label"), systemImage: "printer")
                }.disabled(printSession.active).accessibilityIdentifier("leftovers.print")
                let image = Image(uiImage: exported)
                ShareLink(item: image, preview: SharePreview(leftoverLabelText("Container label"), image: image)) {
                    PantryRouteLabel(leftoverLabelText("Share label"), systemImage: "square.and.arrow.up")
                }.accessibilityIdentifier("leftovers.share")
            } else if failed {
                Text(leftoverLabelText("Couldn’t prepare this label. Reopen it to try again."))
            } else {
                ProgressView().task {
                    exported = LeftoverLabelCard.export(label)
                    failed = exported == nil
                }
            }
        } footer: {
            Text(leftoverLabelText("Anyone with the image can read the label. Only this private pantry can use its code."))
        }
        .onDisappear { printSession.dismiss() }
        .onChange(of: scene) { _, phase in if phase == .background { printSession.dismiss() } }
        .alert(ledgerText("Printing is unavailable"), isPresented: $printSession.showError) {
            Button(ledgerText("Done")) {}
        }
    }
}
