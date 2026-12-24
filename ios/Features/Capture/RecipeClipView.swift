import PhotosUI
import SwiftUI

/// A separate review keeps accidental taps and partial OCR out of the caption.
struct RecipeClipButton: View {
    @Binding var caption: String
    let authorize: @MainActor () -> Bool
    @Environment(\.scenePhase) private var phase
    @State private var showing = false

    var body: some View {
        Button {
            if authorize() { showing = true }
        } label: {
            WorkingRouteLabel(captureText("Read text from a short video"),
                              detail: captureText("Choose the lines to add to your caption."),
                              systemImage: "text.viewfinder")
        }
        .accessibilityIdentifier("mealPrepPost.clip")
        .sheet(isPresented: $showing) {
            ClipReview(original: caption, authorize: authorize) { original, combined in
                guard authorize(), showing, original == caption else { return }
                caption = combined
                showing = false
            }
        }
        .onChange(of: phase) { _, state in if state == .background { showing = false } }
    }
}

private struct ClipReview: View {
    let original: String
    let authorize: @MainActor () -> Bool
    let accept: (String, String) -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var selected: PhotosPickerItem?
    @State private var excerpts = [RecipeClipExcerpt]()
    @State private var failure = false
    @State private var token = UUID()

    private var active: Bool { phase == .active && authorize() }
    private var combined: String? { try? RecipeClip.combined(excerpts, with: original) }
    var body: some View {
        NavigationStack {
            WorkingForm {
                if active {
                    if excerpts.isEmpty {
                        introduction
                    } else {
                        review
                    }
                } else {
                    Label(captureText("Unlock your private workspace to review this source."), systemImage: "lock")
                }
            }
            .privacySensitive()
            .navigationTitle(captureText("Video text"))
            .navigationBarTitleDisplayMode(.inline)
            .textFieldStyle(WorkingInputStyle())
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ledgerText("Cancel")) { clear(); dismiss() }
                }
                if active && !excerpts.isEmpty {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(captureText("Add text")) {
                            guard active, let combined else { return }
                            accept(original, combined)
                            clear()
                        }
                        .disabled(combined == nil)
                        .accessibilityIdentifier("recipeClip.accept")
                    }
                }
            }
        }
        .task(id: selected) { if let selected { await read(selected, token: token) } }
        .onChange(of: phase) { _, state in if state == .background { clear(); dismiss() } }
        .onDisappear { clear() }
    }

    private var introduction: some View {
        Section {
            DinnerBanner(captureText("Catch the recipe on screen"),
                         detail: captureText("Pick a video with the ingredients written on screen. Up to 90 seconds and 64 MB."))
                .listRowInsets(EdgeInsets())
            if selected == nil {
                PhotosPicker(selection: $selected, matching: .videos, preferredItemEncoding: .current) {
                    Label(captureText("Choose a video"), systemImage: "film")
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("recipeClip.choose")
            } else {
                ProgressView(captureText("Reading on this iPhone…"))
            }
            if failure {
                Label(captureText("No readable text. Try a shorter clip, choose screenshots or paste the caption."),
                      systemImage: "exclamationmark.circle").foregroundStyle(Theme.warning)
            }
            Label(captureText("This iPhone checks up to 12 frames. It can miss fast text. The app skips audio and keeps no video."),
                  systemImage: "lock").font(.footnote).foregroundStyle(Theme.secondary)
        }
    }

    @ViewBuilder private var review: some View {
        Section {
            Text(captureText("Choose only the text you need. Fix amounts and remove repeated ingredients before adding."))
            if excerpts.contains(where: \.selected) && combined == nil {
                Text(captureText("Remove blank lines or shorten the selected text. Your caption is unchanged."))
                    .foregroundStyle(Theme.warning)
            }
        }
        ForEach($excerpts) { $excerpt in
            Section {
                Toggle(String(format: captureText("Use text at %lld s"), Int64(excerpt.second)), isOn: $excerpt.selected)
                TextField(captureText("Text on screen"), text: $excerpt.text, axis: .vertical)
                    .lineLimit(2...10).autocorrectionDisabled()
                    .accessibilityLabel(String(format: captureText("Text at %lld s"), Int64(excerpt.second)))
                if excerpt.selected {
                    Toggle(captureText("Start a new dish here"), isOn: $excerpt.startsNewDish)
                        .accessibilityLabel(String(format: captureText("Start a new dish at %lld s"), Int64(excerpt.second)))
                }
            }
        }
        if let combined {
            Section {
                Text(verbatim: combined).font(.callout)
            } header: { Text(captureText("Caption preview")) }
        }
    }

    private func clear() {
        token = UUID()
        selected = nil
        excerpts.removeAll()
    }

    private func read(_ item: PhotosPickerItem, token: UUID) async {
        guard active else { clear(); return }
        failure = false
        defer { if token == self.token { selected = nil } }
        do {
            let result = try await item.loadTransferable(type: RecipeClip.self)
            try Task.checkCancellation()
            guard active, token == self.token, let result else { throw ScanFailure.stale }
            excerpts = result.excerpts
        } catch {
            if token == self.token && active && !Task.isCancelled { failure = true }
        }
    }
}
