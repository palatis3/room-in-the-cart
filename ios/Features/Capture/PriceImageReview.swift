import CoreDomain
import CryptoKit
import PhotosUI
import SwiftUI

struct PriceImageReview: View {
    enum Purpose { case shelf, checkout }
    let purpose: Purpose
    var currency: Currency = .groceryDefault()
    let authorized: () -> Bool
    var acceptShelf: (PriceImageLine) -> Void = { _ in }
    var acceptCheckout: (ReviewedCheckoutImage) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var photo: PhotosPickerItem?
    @State private var loadedPhoto: PhotosPickerItem?
    @State private var lines: [PriceImageLine] = []
    @State private var sourcePreview: Data?
    @State private var sourceDigest: Data?
    @FocusState private var focusedAmount: ReviewedCheckoutImage.Field?
    @State private var loading = false
    @State private var notice: String?
    @State private var selections: [ReviewedCheckoutImage.Field: Int] = [:]
    @State private var amounts: [ReviewedCheckoutImage.Field: String] = [:]
    @State private var inclusions: [ReviewedCheckoutImage.Field: ReviewedCheckoutImage.Inclusion] = [:]

    var body: some View {
        WorkingForm {
            PhotosPicker(selection: $photo, matching: .images, preferredItemEncoding: .current) {
                if sourcePreview == nil {
                    HistoryPanel(pantryText("Choose a price image"),
                        detail: captureText(purpose == .shelf ? "Choose a shelf label, then check the printed price." :
                            "Compare each amount with your checkout screenshot."),
                        pose: purpose == .shelf ? .search : .math, accessory: "photo")
                } else {
                    WorkingRouteLabel(pantryText("Choose a price image"), systemImage: "photo")
                        .padding(.horizontal)
                }
            }
            .buttonStyle(DinnerPress()).listRowInsets(EdgeInsets())
            .accessibilityLabel(pantryText("Choose a price image"))
            .accessibilityIdentifier("priceImage.choose")
            if loading { ProgressView(captureText("Preparing text for review…")) }
            if let notice { Text(verbatim: notice).foregroundStyle(Theme.warning) }
            if let image = sourcePreview, let digest = sourceDigest, authorized() {
                DisclosureGroup(captureText("Compare with the original")) {
                    if let preview = UIImage(data: image) {
                        Image(uiImage: preview).resizable().scaledToFit()
                            .accessibilityLabel(captureText("Selected source photo"))
                    }
                }
                let reviewed = lines
                let originals = reviewed.map(\.wording) + (reviewed.count < 200 ? [""] : [])
                AssistedImageLines(wording: originals, image: image, purpose: purpose == .shelf ? .shelf : .checkout, authorized: {
                    authorized() && sourceDigest == digest && lines == reviewed
                }) { index, reading in
                    guard originals.indices.contains(index) else { throw ScanFailure.stale }
                    let item = try PriceImageLine(digest: digest, ordinal: index, wording: originals[index], uncertain: true, reviewedReading: reading)
                    guard !lines.contains(where: { $0.ordinal != index && $0.reviewedReading?.cropDigest == reading.cropDigest }) else { throw ScanFailure.stale }
                    if index == lines.count {
                        lines.append(item)
                    } else { lines[index] = item }
                    // A corrected crop may name a different charge. Ask the shopper to assign it again.
                    for field in ReviewedCheckoutImage.Field.allCases where selections[field] == index {
                        selections[field] = nil
                        amounts[field] = nil
                        inclusions[field] = nil
                    }
                }
            }
            if authorized(), !lines.isEmpty {
                if purpose == .shelf {
                    Section {
                        ForEach(lines, id: \.ordinal) { line in
                            Button { guard authorized() else { return }; acceptShelf(line); dismiss() } label: {
                                VStack(alignment: .leading) {
                                    if !line.wording.isEmpty {
                                        Text(verbatim: line.wording).font(.system(.body, design: .monospaced)).foregroundStyle(Theme.ink)
                                    }
                                    if let reading = line.reviewedReading { ReviewedImageWordingLabel(reading: reading) }
                                    if line.uncertain {
                                        Text(pantryText("Uncertain image wording")).font(.subheadline).foregroundStyle(Theme.warning)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                        }
                    } header: {
                        HistoryHeading(pantryText("Choose the printed price line"), symbol: "tag")
                    }
                } else {
                    if lines.contains(where: { !PrintedCurrencyEvidence($0.effectiveWording).permits(currency) }) {
                        Text(pantryFormat("Some printed prices use a different currency. Only amounts in %@ can be added to this shop.", currency.rawValue))
                            .foregroundStyle(Theme.warning)
                    }
                    ForEach(ReviewedCheckoutImage.Field.allCases, id: \.self) { field in
                        Section {
                            Picker(pantryText("Printed wording"), selection: Binding(
                                get: { selections[field] ?? -1 }, set: { index in
                                    guard selections[field] != index else { return }
                                    selections[field] = index
                                    let suggested = lines.indices.contains(index) ? ReviewedCheckoutImage.proposedAmount(for: field, from: lines[index], currency: currency) : nil
                                    amounts[field] = suggested.map { NSDecimalNumber(decimal: Decimal($0.minorUnits) / 100).stringValue }
                                    inclusions[field] = nil
                                }
                            )) {
                                Text(pantryText("Not shown")).tag(-1)
                                ForEach(lines, id: \.ordinal) { line in Text(verbatim: line.effectiveWording).tag(line.ordinal) }
                            }
                            .accessibilityIdentifier("priceImage.line." + field.rawValue)
                            if let index = selections[field], lines.indices.contains(index) {
                                let line = lines[index]
                                if !line.wording.isEmpty {
                                    ReceiptPaperLine(wording: line.wording)
                                }
                                if let reading = line.reviewedReading { ReviewedImageWordingLabel(reading: reading) }
                                if line.uncertain {
                                    Text(pantryText("Uncertain image wording")).font(.subheadline).foregroundStyle(Theme.warning)
                                }
                                let amountLabel = pantryFormat("Shown amount (%@), blank if unknown", currency.rawValue)
                                WorkingField(amountLabel) {
                                    TextField(amountLabel, text: Binding(
                                        get: { amounts[field] ?? "" }, set: { amounts[field] = $0 }), prompt: Text(""))
                                        .textFieldStyle(WorkingInputStyle())
                                        .keyboardType(.decimalPad)
                                        .focused($focusedAmount, equals: field)
                                        .accessibilityIdentifier("priceImage.amount." + field.rawValue)
                                }
                                .disabled(!PrintedCurrencyEvidence(line.effectiveWording).permits(currency))
                                if field != .total {
                                    Picker(pantryText("Relation to displayed total"), selection: Binding(
                                        get: { inclusions[field] ?? .unknown }, set: { inclusions[field] = $0 }
                                    )) {
                                        ForEach(ReviewedCheckoutImage.Inclusion.allCases, id: \.self) { value in Text(priceImageInclusion(value)).tag(value) }
                                    }
                                }
                            }
                        } header: {
                            HistoryHeading(priceImageField(field), symbol: field == .total ? "sum" : "receipt")
                        }
                    }
                    Button(pantryText("Use reviewed screenshot")) {
                        guard authorized() else { return }
                        do {
                            guard authorized() else { return }
                            let charges = try ReviewedCheckoutImage.Field.allCases.compactMap { field -> ReviewedCheckoutImage.Charge? in
                                guard let i = selections[field], lines.indices.contains(i) else { return nil }
                                let raw = (amounts[field] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                                let amount = raw.isEmpty ? nil : try Money(decimal: raw.replacingOccurrences(of: locale.decimalSeparator ?? ".", with: "."), currency: currency)
                                guard amount == nil || PrintedCurrencyEvidence(lines[i].effectiveWording).permits(currency) else { throw ScanFailure.needsReview }
                                return .init(field: field, amount: amount, inclusion: inclusions[field] ?? .unknown, line: lines[i])
                            }
                            acceptCheckout(try .init(charges: charges))
                            dismiss()
                        } catch { notice = pantryText("Review the selected lines and amounts.") }
                    }
                    .buttonStyle(PrimaryAction())
                    .accessibilityIdentifier("priceImage.reviewCheckout")
                }
            }
        }
        .navigationTitle(purpose == .shelf ? pantryText("Shelf label") : pantryText("Checkout screenshot"))
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(pantryText("Cancel")) { dismiss() } } }
        .keyboardDoneAction(visible: focusedAmount != nil, title: pantryText("Done"), identifier: "priceImage.done") { focusedAmount = nil }
        .privacySensitive()
        .onChange(of: authorized()) { _, allowed in
            if !allowed {
                photo = nil; loadedPhoto = nil; sourcePreview = nil; sourceDigest = nil; lines = []
                selections = [:]; amounts = [:]; inclusions = [:]; notice = nil
                dismiss()
            }
        }
        .task(id: photo) {
            // Returning from crop review must preserve the shopper’s assignments and edited wording.
            if let photo, photo == loadedPhoto, authorized() { return }
            loadedPhoto = nil
            sourcePreview = nil; sourceDigest = nil
            lines = []; selections = [:]; amounts = [:]; inclusions = [:]; notice = nil
            guard let photo, authorized() else { loading = false; return }
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            do {
                guard let selected = try await photo.loadTransferable(type: SelectedPhotoTransfer.self) else { throw ScanFailure.invalidImage }
                let data = try selected.data
                let digest = Data(SHA256.hash(data: data))
                let evidence: CaptureEvidence
                do { evidence = try await OnDeviceTextCapture().recognize(data) }
                catch {
                    let preview = try await Task.detached(priority: .userInitiated) { try ScanImageNormalizer.normalize(data) }.value
                    guard !Task.isCancelled, authorized() else { return }
                    loadedPhoto = photo
                    sourcePreview = preview; sourceDigest = digest
                    notice = pantryText("Choose a line from the source photo or enter the wording manually.")
                    return
                }
                let uncertain = Set(evidence.uncertainLines)
                let recognized = try evidence.text.split(separator: "\n").enumerated().map { ordinal, value in
                    try PriceImageLine(digest: digest, ordinal: ordinal, wording: String(value), uncertain: uncertain.contains(String(value)))
                }
                guard !Task.isCancelled, authorized() else { return }
                loadedPhoto = photo
                sourcePreview = evidence.previewImageData
                sourceDigest = digest
                lines = recognized
                if purpose == .checkout {
                    let proposals = ReviewedCheckoutImage.proposals(from: recognized, currency: currency)
                    selections = proposals.mapValues { $0.line.ordinal }
                    amounts = proposals.compactMapValues { charge in
                        charge.amount.map { NSDecimalNumber(decimal: Decimal($0.minorUnits) / 100).stringValue }
                    }
                }
            } catch {
                guard !Task.isCancelled, authorized() else { return }
                notice = pantryText("Couldn’t read this image. Choose another image or enter the evidence manually.")
            }
        }
    }
}

func priceImageField(_ field: ReviewedCheckoutImage.Field) -> String {
    switch field {
    case .subtotal: pantryText("Printed subtotal")
    case .discount: pantryText("Printed discount")
    case .tax: pantryText("Printed tax")
    case .tip: pantryText("Printed tip")
    case .fee: pantryText("Printed fee")
    case .total: pantryText("Printed total")
    }
}

func priceImageInclusion(_ value: ReviewedCheckoutImage.Inclusion) -> String {
    switch value {
    case .unknown: pantryText("Inclusion unknown")
    case .included: pantryText("Included in displayed total")
    case .additional: pantryText("Additional to displayed total")
    }
}
