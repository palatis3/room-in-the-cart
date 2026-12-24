import SwiftUI
import PhotosUI
import PDFKit
import RecordArchive

func cookbookText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "FamilyCookbook")
}

struct FamilyCookbookButton: View {
    @ObservedObject var model: RecordsToolsModel
    let recipes: [RecoveredRecord]
    @State private var composing = false

    var body: some View {
        Button { composing = true } label: {
            HistoryRouteLabel(cookbookText("Make a family cookbook"),
                detail: cookbookText("Print one recipe card or collect several in a bilingual PDF."), symbol: "book.closed")
        }
        .accessibilityIdentifier("cookbook.start")
        .sheet(isPresented: $composing) { FamilyCookbook(model: model, recipes: recipes) }
    }
}

private struct FamilyCookbook: View {
    @ObservedObject var model: RecordsToolsModel
    let recipes: [RecoveredRecord]
    @Environment(\.dismiss) private var dismiss
    @State private var cards: [CookbookCard] = []
    @State private var photoTarget: String?
    @State private var photo: PhotosPickerItem?
    @State private var review: CookbookReview?
    @State private var preparing = false
    @State private var error: String?
    @State private var discard = false
    @FocusState private var editing: Bool

    var body: some View {
        NavigationStack {
            WorkingForm {
                Section {
                    HistoryPanel(cookbookText("From our kitchen"),
                        detail: cookbookText("Choose recipes you can share. We keep your wording and add headings in English and Spanish."),
                        pose: .book)
                    Text(cookbookText("The PDF includes the title, yield, ingredients and steps. Saved notes, categories and source links stay private."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
                ForEach($cards) { $card in
                    cardEditor($card)
                }
                Section {
                    ForEach(recipes.filter { item in !cards.contains { $0.id == item.id } }) { saved in
                        Button {
                            guard cards.count < FamilyCookbookPDF.maxCards, let bytes = saved.record.nativePayload,
                                  let recipe = try? JSONDecoder().decode(ImportedRecipe.self, from: bytes).validated()
                            else { error = cookbookText("Reopen your saved recipes and try again."); return }
                            cards.append(CookbookCard(id: saved.id, recipe: recipe))
                        } label: {
                            Label(recordsTitle(saved.record), systemImage: "plus.circle")
                                .frame(minHeight: 44, alignment: .leading)
                        }
                        .disabled(cards.count == FamilyCookbookPDF.maxCards)
                        .accessibilityIdentifier("cookbook.add." + saved.id)
                    }
                } header: {
                    HistoryHeading(cookbookText("Choose recipes"), symbol: "books.vertical")
                } footer: {
                    Text(cookbookText("Choose up to 12 recipes. Matching chapter names group recipes in the order you select them."))
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(cookbookText("Family cookbook"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(recordsText("Cancel")) { if cards.isEmpty { dismiss() } else { discard = true } }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !cards.isEmpty && !editing {
                    Button { preparing = true } label: {
                        if preparing || photo != nil {
                            ProgressView()
                        } else {
                            Label(cookbookText("Review PDF"), systemImage: "doc.richtext")
                        }
                    }
                    .buttonStyle(PrimaryAction(journal: true)).padding().background(.bar)
                    .accessibilityIdentifier("cookbook.preview")
                }
            }
            .keyboardDoneAction(visible: editing, title: ledgerText("Done"), identifier: "cookbook.done") { editing = false }
            .disabled(preparing || photo != nil)
            .task(id: preparing) { if preparing { await prepare() } }
            .task(id: photo) { if let photo, let photoTarget { await addPhoto(photo, to: photoTarget) } }
            .sheet(item: $review) { value in CookbookPreview(review: value) }
            .alert(cookbookText("Family cookbook"), isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } }
            )) { Button(ledgerText("Done")) {} } message: { Text(verbatim: error ?? "") }
            .confirmationDialog(cookbookText("Discard this cookbook draft?"), isPresented: $discard, titleVisibility: .visible) {
                Button(cookbookText("Discard draft"), role: .destructive) { dismiss() }
                Button(recordsText("Cancel"), role: .cancel) {}
            } message: { Text(cookbookText("Your saved recipes and original photos will stay the same.")) }
        }
        .interactiveDismissDisabled(!cards.isEmpty)
        .privacySensitive()
        .onChange(of: model.recoveredRecords) { _, records in
            if !recipes.allSatisfy(records.contains) { review = nil; cards = []; dismiss() }
        }
    }

    private func cardEditor(_ card: Binding<CookbookCard>) -> some View {
        let id = card.wrappedValue.id
        return Section {
            if card.wrappedValue.needsWritingSpace {
                Label(cookbookText("Only a title? The printed card leaves room to write the recipe by hand."),
                      systemImage: "pencil").font(.subheadline).foregroundStyle(Theme.secondary)
            }
            TextField(cookbookText("Chapter, such as Sunday dinners"), text: card.chapter)
                .focused($editing)
                .accessibilityIdentifier("cookbook.chapter")
            TextField(cookbookText("Write a family note"), text: card.note, axis: .vertical)
                .lineLimit(2...8).focused($editing)
                .accessibilityIdentifier("cookbook.note")
            TextField(cookbookText("Add your translation (optional)"), text: card.translation, axis: .vertical)
                .lineLimit(1...10).focused($editing)
            if let data = card.wrappedValue.photo, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 200)
                    .accessibilityLabel(cookbookText("Selected photo"))
                Button(cookbookText("Remove photo"), role: .destructive) { card.wrappedValue.photo = nil }
            } else {
                PhotosPicker(selection: Binding(
                    get: { photoTarget == id ? photo : nil },
                    set: { photoTarget = id; photo = $0 }
                ), matching: .images, preferredItemEncoding: .current) {
                    Label(cookbookText("Add a photo or a recipe card"), systemImage: "photo.badge.plus")
                }
            }
            Button(cookbookText("Remove from cookbook"), role: .destructive) { cards.removeAll { $0.id == id } }
                .accessibilityIdentifier("cookbook.remove")
        } header: {
            HistoryHeading(card.wrappedValue.title, symbol: "checkmark.circle.fill")
        }
    }

    private func addPhoto(_ item: PhotosPickerItem, to id: String) async {
        defer { photo = nil; photoTarget = nil }
        do {
            guard let picked = try await item.loadTransferable(type: SelectedPhotoTransfer.self) else {
                throw ArchiveError.unavailable
            }
            let data = try picked.data
            // Redraw the selected image only, with a size bound and without copying its file metadata.
            let reduced = try await Task.detached(priority: .userInitiated) {
                try ScanImageNormalizer.normalize(data)
            }.value
            guard !Task.isCancelled, let index = cards.firstIndex(where: { $0.id == id }) else { return }
            cards[index].photo = reduced
        } catch {
            if !Task.isCancelled { self.error = cookbookText("Couldn’t add that photo. Choose a smaller photo or try another one.") }
        }
    }

    private func prepare() async {
        defer { preparing = false }
        do {
            let selected = cards
            let copies = recipes.filter { item in selected.contains { $0.id == item.id } }
            guard copies.count == selected.count else { throw ArchiveError.staleReview }
            let authorize = try await model.cookbookAccess(for: copies)
            let bytes = try await Task.detached(priority: .userInitiated) { try FamilyCookbookPDF.render(selected) }.value
            guard !Task.isCancelled, authorize() else { throw ArchiveError.staleReview }
            review = try CookbookReview(bytes: bytes, authorize: authorize)
        } catch ArchiveError.tooLarge {
            error = cookbookText("This PDF is too large. Shorten the notes or choose fewer recipes.")
        } catch {
            if !Task.isCancelled { self.error = cookbookText("Reopen your saved recipes and try again.") }
        }
    }
}

private struct CookbookPreview: View {
    @Environment(\.dismiss) private var dismiss
    @State var review: CookbookReview
    @State private var current = 0
    @State private var zoomed = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    let count = review.document.pageCount
                    HStack {
                        Button { current -= 1 } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                            .accessibilityLabel(cookbookText("Previous page")).disabled(current == 0)
                        Spacer()
                        Text(String(format: cookbookText("Page %lld of %lld"), Int64(current + 1), Int64(count)))
                            .font(.headline.monospacedDigit()).accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button { current += 1 } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                            .accessibilityLabel(cookbookText("Next page")).disabled(current + 1 >= count)
                    }
                    if let page = review.document.page(at: current) {
                        let image = page.thumbnail(of: CGSize(width: 1224, height: 1584), for: .mediaBox)
                        ScrollView(.horizontal) {
                            Image(uiImage: image).resizable().scaledToFit()
                                .containerRelativeFrame(.horizontal) { width, _ in width * (zoomed ? 2 : 1) }
                                .accessibilityLabel(Text(verbatim: page.string ?? ""))
                        }
                        .background(Color.white).shadow(color: .black.opacity(0.10), radius: 5, y: 2)
                        Button { zoomed.toggle() } label: {
                            Label(zoomed ? cookbookText("Fit page") : cookbookText("Enlarge page"),
                                  systemImage: zoomed ? "minus.magnifyingglass" : "plus.magnifyingglass")
                        }
                        if review.approved.contains(current) {
                            Label(cookbookText("Page approved"), systemImage: "checkmark.circle.fill").font(.headline)
                        } else {
                            Button(cookbookText("Approve this page")) {
                                review.approve(current)
                                if let next = (0..<count).first(where: { !review.approved.contains($0) }) { current = next }
                            }
                            .buttonStyle(PrimaryAction(journal: true))
                            .accessibilityIdentifier("cookbook.approve")
                        }
                    }
                    if review.approved.count == count {
                        Toggle(cookbookText("I have permission to share these recipes, notes and photos."), isOn: $review.hasPermission)
                            .accessibilityIdentifier("cookbook.permission")
                        Text(cookbookText("Choose trusted recipients. Anyone with the PDF can read, print or forward it."))
                            .font(.footnote).foregroundStyle(Theme.secondary)
                        if let share = review.share {
                            ShareLink(item: share, preview: SharePreview(cookbookText("Family cookbook"))) {
                                Label(cookbookText("Share or print PDF"), systemImage: "square.and.arrow.up")
                            }
                            .buttonStyle(PrimaryAction(journal: true))
                            .accessibilityIdentifier("cookbook.share")
                        }
                    } else {
                        Text(cookbookText("Approve each page to share or print. Editing starts a new review."))
                            .font(.footnote).foregroundStyle(Theme.secondary)
                    }
                }
                .padding(.horizontal).padding(.bottom)
            }
            .id(current)
            .onChange(of: current) { _, _ in zoomed = false }
            .workingSurface()
            .navigationTitle(cookbookText("Review PDF")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(cookbookText("Edit cookbook")) { dismiss() }
                        .accessibilityIdentifier("cookbook.edit")
                }
            }
        }
        .privacySensitive()
    }
}
