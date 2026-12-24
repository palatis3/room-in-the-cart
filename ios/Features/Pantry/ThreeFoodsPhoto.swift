import CoreDomain
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import Vision

private func foodPhotoText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "ThreeFoodsPhoto")
}

private func foodPhotoFormat(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: foodPhotoText(key), locale: .current, arguments: arguments)
}

/// Only reviewed vocabulary leaves the Vision worker. Never substitute a
/// prepared food for a generic label or extract ingredients from a sentence.
enum PhotoFood: CaseIterable, Hashable, Sendable {
    case eggs, spinach, tortillas, potatoes, tomatoes, peas, corn, cornKernels
    case beans, cookedBeans, rice, cookedRice, pasta, shortPasta, tomatoSauce
    case cheese, shreddedCheese, bread, slicedBread, cabbage, shreddedCabbage
    case milk, apples, bananas, carrots, onions, avocado, lettuce, lemons

    var name: String {
        switch self {
        case .eggs: dinnerText("Eggs")
        case .spinach: dinnerText("Spinach")
        case .tortillas: dinnerText("Tortillas")
        case .potatoes: dinnerText("Potatoes")
        case .tomatoes: dinnerText("Tomatoes")
        case .peas: dinnerText("Peas")
        case .corn: pantryText("Corn")
        case .cornKernels: dinnerText("Corn kernels")
        case .beans: dinnerText("Beans")
        case .cookedBeans: dinnerText("Cooked beans")
        case .rice: foodPhotoText("Rice")
        case .cookedRice: dinnerText("Cooked rice")
        case .pasta: foodPhotoText("Pasta")
        case .shortPasta: dinnerText("Dry short pasta")
        case .tomatoSauce: dinnerText("Tomato sauce")
        case .cheese: pantryText("Cheese")
        case .shreddedCheese: dinnerText("Shredded cheese")
        case .bread: pantryText("Bread")
        case .slicedBread: dinnerText("Sliced bread")
        case .cabbage: pantryText("Cabbage")
        case .shreddedCabbage: dinnerText("Shredded cabbage")
        case .milk: listCostText("Milk")
        case .apples: pantryText("Apples")
        case .bananas: listCostText("Bananas")
        case .carrots: foodPhotoText("Carrots")
        case .onions: foodPhotoText("Onions")
        case .avocado: foodPhotoText("Avocado")
        case .lettuce: foodPhotoText("Lettuce")
        case .lemons: foodPhotoText("Lemons")
        }
    }

    private var labels: String {
        switch self {
        case .eggs: "egg|eggs|huevo|huevos"
        case .spinach: "spinach|espinaca|espinacas"
        case .tortillas: "tortilla|tortillas"
        case .potatoes: "potato|potatoes|papa|papas|patatas"
        case .tomatoes: "tomato|tomatoes|jitomate|jitomates|tomate|tomates"
        case .peas: "pea|peas|chicharos|guisantes"
        case .corn: "corn|maiz|elote"
        case .cornKernels: "corn kernels|granos de maiz|granos de elote"
        case .beans: "beans|frijoles"
        case .cookedBeans: "cooked beans|frijoles cocidos"
        case .rice: "rice|arroz"
        case .cookedRice: "cooked rice|arroz cocido"
        case .pasta: "pasta"
        case .shortPasta: "dry short pasta|pasta corta seca"
        case .tomatoSauce: "tomato sauce|salsa de tomate|salsa de jitomate"
        case .cheese: "cheese|queso"
        case .shreddedCheese: "shredded cheese|queso rallado"
        case .bread: "bread|pan"
        case .slicedBread: "sliced bread|pan rebanado"
        case .cabbage: "cabbage|repollo|col"
        case .shreddedCabbage: "shredded cabbage|repollo rallado|col rallada"
        case .milk: "milk|leche"
        case .apples: "apple|apples|manzana|manzanas"
        case .bananas: "banana|bananas|platano|platanos"
        case .carrots: "carrot|carrots|zanahoria|zanahorias"
        case .onions: "onion|onions|cebolla|cebollas"
        case .avocado: "avocado|avocados|aguacate|aguacates"
        case .lettuce: "lettuce|lechuga"
        case .lemons: "lemon|lemons|limon amarillo|limones amarillos"
        }
    }

    private static let lookup = Dictionary(uniqueKeysWithValues: allCases.flatMap { food in
        food.labels.split(separator: "|").map { (String($0), food) }
    })

    /// Collapse exact bilingual duplicates without rewriting a shopper's edit.
    static func reviewKey(_ name: String) -> String {
        let canonical = lookup[ThreeFoods.key(name)]?.name ?? name
        return ThreeFoods.Food(name: canonical).selectionKey
    }

    // A scene classifier cannot establish cooking state, contents of a
    // container, or whether a product is suitable for a dietary restriction.
    private static let visual: Set<PhotoFood> = [
        .apples, .bananas, .carrots, .onions, .avocado, .lettuce, .lemons,
        .potatoes, .tomatoes, .cabbage, .spinach, .corn, .eggs
    ]

    struct Reading: Sendable {
        let label: String
        let confidence: Float
        init(_ label: String, _ confidence: Float) {
            self.label = label
            self.confidence = confidence
        }
    }

    struct Suggestion: Equatable, Sendable {
        let food: PhotoFood
        let fromLabel: Bool
    }

    static func suggestions(text: [Reading], objects: [Reading]) -> [Suggestion] {
        var result: [Suggestion] = []
        var seen = Set<PhotoFood>()
        for (labels, fromLabel) in [(text, true), (objects, false)] {
            for reading in labels.prefix(CaptureLimits.lines) {
                guard reading.confidence >= (fromLabel ? 0.75 : 0.9), reading.confidence <= 1,
                      reading.label.utf8.count <= 100, !reading.label.contains(where: \.isNewline) else { continue }
                var name = reading.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                if fromLabel {
                    // Discard the printed size without parsing or forwarding it.
                    name = name.replacingOccurrences(of: #"\s+\d+(?:[.,]\d+)?\s*(?:g|kg|ml|l|oz|lb|lbs)$"#,
                                                     with: "", options: .regularExpression)
                    name = name.replacingOccurrences(of: #"^\d{1,2}\s+"#, with: "", options: .regularExpression)
                }
                guard let food = lookup[name], fromLabel || visual.contains(food), seen.insert(food).inserted else { continue }
                result.append(Suggestion(food: food, fromLabel: fromLabel))
                if result.count == 3 { return result }
            }
        }
        return result
    }
}

struct PhotoFoodReview: Identifiable {
    let id = UUID()
    let fromLabel: Bool
    var name: String {
        didSet { if name != oldValue { confirmed = false } }
    }
    var confirmed = false

    init(_ suggestion: PhotoFood.Suggestion) {
        name = suggestion.food.name
        fromLabel = suggestion.fromLabel
    }

    var validName: String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 160, trimmed.contains(where: \.isLetter),
              trimmed.allSatisfy({ $0.isLetter || " ’'-".contains($0) }) else { return nil }
        return trimmed
    }

    static func approved(_ rows: [Self], slots: Int) -> [String]? {
        let selected = rows.filter(\.confirmed)
        guard !selected.isEmpty, selected.count <= min(3, slots) else { return nil }
        let names = selected.compactMap(\.validName)
        guard names.count == selected.count, Set(names.map(PhotoFood.reviewKey)).count == names.count else { return nil }
        return names
    }
}

enum PhotoFoodVision {
    /// Serialize cancellation with switching from OCR to classification.
    private final class Work: @unchecked Sendable {
        private let lock = NSLock()
        private var request: VNRequest?
        private var cancelled = false

        func run(_ request: VNRequest, image: CGImage) throws {
            lock.lock()
            let stop = cancelled
            if !stop { self.request = request }
            lock.unlock()
            guard !stop else { throw CancellationError() }
            try Task.checkCancellation()
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let active = request
            lock.unlock()
            active?.cancel()
        }
    }

    private static func thumbnail(_ data: Data) throws -> CGImage {
        guard !data.isEmpty, data.count <= CaptureLimits.imageBytes,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1, let type = CGImageSourceGetType(source),
              [UTType.jpeg.identifier, UTType.png.identifier, UTType.heic.identifier, UTType.heif.identifier].contains(type as String),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 30_000_000 / height,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2200, kCGImageSourceShouldCache: false
              ] as CFDictionary) else { throw CaptureFailure.imageUnavailable }
        return image
    }

    static func read(_ data: Data) async throws -> [PhotoFood.Suggestion] {
        try Task.checkCancellation()
        let work = Work()
        let job = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let image = try thumbnail(data)
            let text = VNRecognizeTextRequest()
            text.recognitionLevel = .accurate
            text.usesLanguageCorrection = false
            text.automaticallyDetectsLanguage = true
            let languages = (try? text.supportedRecognitionLanguages()) ?? []
            text.recognitionLanguages = languages.filter { $0.hasPrefix("en") || $0.hasPrefix("es") }
            var labels = [PhotoFood.Reading]()
            var available = false
            if !text.recognitionLanguages.isEmpty, (try? work.run(text, image: image)) != nil {
                available = true
                labels = (text.results ?? []).prefix(CaptureLimits.lines).compactMap {
                    guard let best = $0.topCandidates(1).first else { return nil }
                    return PhotoFood.Reading(best.string, best.confidence)
                }
            }
            try Task.checkCancellation()
            let recognized = PhotoFood.suggestions(text: labels, objects: [])
            if recognized.count == 3 { return recognized }
            let objects = VNClassifyImageRequest()
            var matches = [PhotoFood.Reading]()
            if (try? work.run(objects, image: image)) != nil {
                available = true
                matches = (objects.results ?? []).filter { $0.confidence >= 0.9 }
                    .map { PhotoFood.Reading($0.identifier, $0.confidence) }
            }
            try Task.checkCancellation()
            guard available else { throw CaptureFailure.onDeviceUnavailable }
            return PhotoFood.suggestions(text: labels, objects: matches)
        }
        return try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: {
            job.cancel()
            work.cancel()
        })
    }
}

struct ThreeFoodsPhotoButton: View {
    let availableSlots: Int
    let onReviewed: ([String]) -> Void
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var ledger: LedgerModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene
    @State private var session: Owner?

    private struct Owner: Identifiable, Equatable {
        let id: UUID
        let householdGeneration: UUID
        let adult: CapturePrivateIdentity
        let workspace: UUID
        let slots: Int
    }

    private var owner: Owner? {
        guard availableSlots > 0, UIApplication.shared.isProtectedDataAvailable, child?.presented != true,
              household.projection?.grantId == nil, !household.guardianChildOnly,
              ledger.ready, !ledger.isRecoveredCopy, !ledger.hasPendingLedgerDeletion,
              let workspace = ledger.sourceWorkspaceID,
              let adult = CapturePrivateIdentity.current(access: access, household: household) else { return nil }
        return Owner(id: access.generation, householdGeneration: household.generation,
                     adult: adult, workspace: workspace, slots: min(3, availableSlots))
    }

    var body: some View {
        if availableSlots > 0 {
            Button {
                if scene == .active { session = owner }
            } label: {
                WorkingRouteLabel(foodPhotoText("Check a fridge or shelf photo"), systemImage: "photo")
            }
            .disabled(owner == nil || scene != .active)
            .accessibilityIdentifier("three.photo")
            .sheet(item: $session) { source in
                ThreeFoodsPhotoSheet(slots: source.slots, current: { source == owner && session == source }) { names in
                    guard scene == .active, source == owner, session == source else { return }
                    session = nil
                    onReviewed(names)
                }
            }
            .onChange(of: owner) { _, next in if session != next { session = nil } }
            .onChange(of: scene) { _, next in if next == .background { session = nil } }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                session = nil
            }
        }
    }
}

private struct ThreeFoodsPhotoSheet: View {
    let slots: Int
    let current: @MainActor () -> Bool
    let apply: ([String]) -> Void
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @State private var selection: PhotosPickerItem?
    @State private var rows: [PhotoFoodReview] = []
    @State private var notice: String?
    @FocusState private var focused: UUID?

    private var active: Bool { scene == .active && current() }

    var body: some View {
        NavigationStack {
            WorkingForm {
                if current() {
                    Section {
                        PhotosPicker(selection: $selection, matching: .images, preferredItemEncoding: .current) {
                            WorkingRouteLabel(foodPhotoText("Choose one photo"), systemImage: "photo.badge.plus")
                        }
                        .disabled(!active || selection != nil)
                        .accessibilityIdentifier("three.photo.choose")
                        if selection != nil {
                            ProgressView(foodPhotoText("Looking for foods on this iPhone…"))
                        } else if let notice {
                            Text(verbatim: notice).foregroundStyle(Theme.secondary)
                        }
                    } footer: {
                        Text(foodPhotoText("Room checks the photo on this iPhone without saving it. Only the names you confirm go into the empty spaces. Your pantry stays the same."))
                    }
                    if selection == nil && !rows.isEmpty { review }
                }
            }
            .privacySensitive()
            .opacity(active ? 1 : 0).accessibilityHidden(!active).allowsHitTesting(active)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(foodPhotoText("Check food names"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ledgerText("Cancel")) { clear(); dismiss() }
                }
            }
            .keyboardDoneAction(visible: focused != nil, title: ledgerText("Done")) { focused = nil }
        }
        .task(id: selection) {
            if let selection { await read(selection) }
        }
        .onChange(of: scene) { _, phase in
            if phase == .background { clear(); dismiss() }
        }
        .onDisappear { clear() }
    }

    @ViewBuilder private var review: some View {
        let approved = PhotoFoodReview.approved(rows, slots: slots)
        Section {
            Text(foodPhotoText("Fix any mistakes, then confirm only foods you have. Check amounts, dates and condition yourself."))
            ForEach($rows) { $row in
                VStack(alignment: .leading, spacing: 6) {
                    let title = foodPhotoText(row.fromLabel ? "Possible name from a label" : "Possible name from the picture")
                    WorkingField(title, onTitleTap: { focused = row.id }) {
                        workingTextField(title, text: $row.name, axis: .vertical)
                            .textFieldStyle(WorkingInputStyle()).autocorrectionDisabled()
                            .focused($focused, equals: row.id)
                    }
                    if let name = row.validName {
                        Toggle(foodPhotoFormat("I have %@", name), isOn: $row.confirmed)
                    } else {
                        Text(foodPhotoText("Enter just the food name. Leave out numbers and dates.")).foregroundStyle(Theme.warning)
                    }
                }
            }
            if rows.filter(\.confirmed).count > slots {
                Text(foodPhotoFormat("Empty spaces left · %lld", Int64(slots))).foregroundStyle(Theme.warning)
            } else if rows.contains(where: \.confirmed) && approved == nil {
                Text(foodPhotoText("Confirm each food only once.")).foregroundStyle(Theme.warning)
            }
            Button(foodPhotoText("Use confirmed names")) {
                guard active, selection == nil, let names = PhotoFoodReview.approved(rows, slots: slots) else { return }
                focused = nil
                apply(names)
            }
            .buttonStyle(PrimaryAction(journal: true))
            .disabled(!active || approved == nil)
            .accessibilityIdentifier("three.photo.apply")
        }
    }

    private func clear() {
        selection = nil
        rows = []
        notice = nil
    }

    private func read(_ item: PhotosPickerItem) async {
        guard current(), scene != .background, item == selection else { return }
        rows = []
        notice = nil
        focused = nil
        defer { if !Task.isCancelled && selection == item { selection = nil } }
        do {
            guard let transfer = try await item.loadTransferable(type: SelectedPhotoTransfer.self) else {
                throw CaptureFailure.imageUnavailable
            }
            guard !Task.isCancelled, current(), scene != .background, item == selection else { return }
            let found = try await PhotoFoodVision.read(transfer.data)
            guard !Task.isCancelled, current(), scene != .background, item == selection else { return }
            rows = found.map(PhotoFoodReview.init)
            if rows.isEmpty {
                notice = foodPhotoText("No clear food names found. Try a closer photo or go back and type them.")
            }
        } catch {
            guard !Task.isCancelled, current(), scene != .background, item == selection else { return }
            notice = foodPhotoText("Couldn’t read this photo. Try a smaller, clearer image or go back and type the names.")
        }
    }
}
