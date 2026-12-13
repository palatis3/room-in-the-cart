import CoreDomain
import PhotosUI
import SwiftUI

func shelfPhotoText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "PantryShelfPhotos")
}

struct PantryShelfPhotoLink: View {
    var expectedOrigin: UUID? = nil
    var detail: String? = nil
    @Environment(\.pantryDigestAccess) private var access
    @Environment(\.pantryDigestPermissionPrompt) private var prompt
    @Environment(\.pantryVoicePrompt) private var window
    @State private var previous: PantryDigestAccess?

    var body: some View {
        let current = access.flatMap { $0.authorized() ? $0 : nil }
        let retaining = window?.holdsPresentation() == true && previous?.scope == prompt?.scope
        Group {
            if let opened = current ?? (retaining ? previous : nil),
               expectedOrigin == nil || expectedOrigin == opened.scope.origin {
                NavigationLink {
                    ShelfPhotoAccessGate(opened: opened) {
                        PantryShelfLocations(access: opened, store: PantryDigestStore.shared.shelfPhotos)
                    }
                    .navigationTitle(shelfPhotoText("Shelf photos"))
                } label: {
                    PantryRouteLabel(shelfPhotoText("Shelf photos"), detail: detail, systemImage: "photo.on.rectangle")
                }
                .id(opened.scope.origin.uuidString + opened.scope.owner)
                .accessibilityIdentifier("shelfPhotos.open")
            }
        }
        .onChange(of: current?.scope, initial: true) { _, _ in
            if current != nil || !retaining { previous = current }
        }
    }
}

/// Retain the editor behind the app's existing privacy cover only while iOS asks this adult for camera access.
struct ShelfPhotoAccessGate<Content: View>: View {
    let opened: PantryDigestAccess
    @ViewBuilder let content: () -> Content
    @Environment(\.pantryDigestAccess) private var current
    @Environment(\.scenePhase) private var scene
    @Environment(\.pantryDigestPermissionPrompt) private var prompt
    @Environment(\.pantryVoicePrompt) private var window

    var body: some View {
        let active = scene == .active && current?.scope == opened.scope && opened.authorized()
        let retained = scene != .background && prompt?.scope == opened.scope && window?.holdsPresentation() == true
        Group {
            if UIApplication.shared.isProtectedDataAvailable && (active || retained) {
                content().opacity(active ? 1 : 0).allowsHitTesting(active).accessibilityHidden(!active)
            } else {
                Text(pantryText("Unlock the authorized private workspace to view pantry food."))
            }
        }.privacySensitive()
    }
}

private struct PantryShelfLocations: View {
    let access: PantryDigestAccess
    @ObservedObject var store: PantryShelfPhotoStore
    @State private var dates: [InventoryLocation: String] = [:]
    @State private var unreadable: Set<InventoryLocation> = []
    @State private var loaded = false

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        JournalList {
            Section {
                Label {
                    Text(shelfPhotoText("Keep one private photo per location on this iPhone. Check its date when you shop."))
                        .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "lock").foregroundStyle(Theme.action).accessibilityHidden(true)
                }
                .pantryPaper()
                .listRowSeparator(.hidden)
                ForEach(InventoryLocation.allCases, id: \.self) { location in
                    if unreadable.contains(location) {
                        VStack(alignment: .leading) {
                            Text(pantryLocationName(location))
                            Text(shelfPhotoText("Couldn’t open the saved photo.")).foregroundStyle(Theme.warning)
                        }
                    } else {
                        NavigationLink {
                            ShelfPhotoAccessGate(opened: access) {
                                PantryShelfLocationDetail(location: location, access: access, store: store)
                            }.navigationTitle(pantryLocationName(location))
                        } label: {
                            HStack(spacing: 12) {
                                if !typeSize.isAccessibilitySize { PantrySectionIcon(location.batchSymbol) }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(pantryLocationName(location)).font(Theme.editorialFont(.title3))
                                    if let date = dates[location] {
                                        Text(date).font(.subheadline.weight(.medium)).foregroundStyle(Theme.action)
                                    } else if loaded {
                                        Text(shelfPhotoText("No photo saved")).font(.subheadline).foregroundStyle(Theme.secondary)
                                    }
                                }
                            }
                            .frame(minHeight: 52)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityElement(children: .combine)
                        }
                        .accessibilityIdentifier("shelfPhotos.location." + location.rawValue)
                    }
                }
            }
        }
        .task(id: store.generation) {
            var next: [InventoryLocation: String] = [:]
            var failures: Set<InventoryLocation> = []
            for location in InventoryLocation.allCases {
                do { next[location] = try store.photo(at: location, access: access).map(shelfPhotoDateLabel) }
                catch { failures.insert(location) }
            }
            dates = next
            unreadable = failures
            loaded = true
        }
    }
}

private func shelfPhotoDateLabel(_ photo: PantryShelfPhoto) -> String {
    String(format: shelfPhotoText("Taken %@"), locale: .current, photo.dateLabel)
}

private struct PantryShelfLocationDetail: View {
    let location: InventoryLocation
    let access: PantryDigestAccess
    @ObservedObject var store: PantryShelfPhotoStore
    @State private var photo: PantryShelfPhoto?
    @State private var loaded = false
    @State private var failed = false
    private struct PhotoEdit: Identifiable {
        let id = UUID()
        let previousPhotoID: UUID?
    }
    @State private var editing: PhotoEdit?
    @State private var deleting: UUID?
    @State private var inspecting: UUID?
    @State private var status: String?

    var body: some View {
        JournalList {
            if let photo, let image = UIImage(data: photo.jpeg) {
                Section {
                    Text(shelfPhotoDateLabel(photo)).marketJournalTitle(.title3)
                        .listRowSeparator(.hidden)
                    Button { inspecting = photo.id } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            Image(uiImage: image).resizable().scaledToFit()
                                .frame(maxWidth: .infinity, maxHeight: 320)
                            Label(shelfPhotoText("Inspect shelf photo"), systemImage: "plus.magnifyingglass")
                                .font(.body.weight(.semibold))
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel(shelfPhotoText("Inspect shelf photo"))
                    .accessibilityIdentifier("shelfPhotos.inspect")
                }
            } else if failed {
                Text(shelfPhotoText("Couldn’t open the saved photo.")).foregroundStyle(Theme.warning)
            } else if loaded {
                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle").font(.largeTitle)
                        .foregroundStyle(Theme.action).accessibilityHidden(true)
                    Text(shelfPhotoText("No photo saved")).marketJournalTitle(.title3)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 18)
                .pantryPaper()
                .listRowSeparator(.hidden)
            }
            if loaded && !failed {
                Button {
                    editing = PhotoEdit(previousPhotoID: photo?.id)
                } label: {
                    Label(shelfPhotoText(photo == nil ? "Add shelf photo" : "Replace photo"), systemImage: "photo.badge.plus")
                }
                .buttonStyle(PrimaryAction())
                .accessibilityIdentifier("shelfPhotos.edit")
                if let photo {
                    Button(role: .destructive) { deleting = photo.id } label: {
                        Label(shelfPhotoText("Delete photo"), systemImage: "trash").frame(minHeight: 44)
                    }.accessibilityIdentifier("shelfPhotos.delete")
                }
            }
            if let status { Text(status) }
        }
        .task(id: store.generation) { refresh() }
        .sheet(item: $editing) { edit in
            NavigationStack {
                PantryShelfPhotoEditor(access: access, location: location, expected: edit.previousPhotoID) {
                    editing = nil
                    report("Shelf photo saved.")
                }
            }
        }
        .sheet(isPresented: Binding(get: { inspecting != nil && inspecting == photo?.id }, set: { if !$0 { inspecting = nil } })) {
            if let photo, let image = UIImage(data: photo.jpeg), access.authorized() {
                NavigationStack {
                    ShelfPhotoViewer(image: image)
                        .navigationTitle(shelfPhotoDateLabel(photo)).navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button(pantryText("Done")) { inspecting = nil } }
                }.privacySensitive()
            }
        }
        .confirmationDialog(shelfPhotoText("Delete this shelf photo?"), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { id in
                Button(shelfPhotoText("Delete photo"), role: .destructive) {
                    do {
                        try store.remove(id, at: location, access: access)
                        report("Shelf photo deleted.")
                    } catch { report("The photo changed or access ended. Reopen this location.") }
                }
            }
    }

    private func report(_ key: String) {
        status = shelfPhotoText(key)
        UIAccessibility.post(notification: .announcement, argument: status)
    }

    private func refresh() {
        do {
            photo = try store.photo(at: location, access: access)
            failed = false
        } catch {
            photo = nil
            failed = true
        }
        if inspecting != photo?.id { inspecting = nil }
        loaded = true
    }
}

/// Keep zoom accessible without requiring a two-finger gesture.
private struct ShelfPhotoViewer: View {
    let image: UIImage
    @State private var zoom: CGFloat = 1

    var body: some View {
        ShelfPhotoInspector(image: image, zoom: $zoom)
            .background(Theme.canvas)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { controls }.fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: 0) { controls }
                }
                .padding(.horizontal).frame(maxWidth: .infinity).background(.bar)
            }
    }

    @ViewBuilder private var controls: some View {
        Button { zoom = min(5, zoom + 1) } label: {
            Label(pantryText("Zoom in"), systemImage: "plus.magnifyingglass").frame(minHeight: 44)
        }.disabled(zoom >= 5)
        Button { zoom = 1 } label: {
            Label(pantryText("Fit photo"), systemImage: "arrow.down.right.and.arrow.up.left").frame(minHeight: 44)
        }.disabled(zoom == 1)
    }
}

private struct ShelfPhotoInspector: UIViewRepresentable {
    let image: UIImage
    @Binding var zoom: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(zoom: $zoom) }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        let view = UIImageView(image: image)
        view.isAccessibilityElement = true
        view.accessibilityLabel = shelfPhotoText("Shelf photo")
        view.contentMode = .scaleAspectFit
        view.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            view.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            view.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            view.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            view.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor)
        ])
        scroll.maximumZoomScale = 5
        scroll.delegate = context.coordinator
        context.coordinator.imageView = view
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        context.coordinator.imageView?.image = image
        guard !scroll.isZooming, !scroll.bounds.isEmpty, abs(scroll.zoomScale - zoom) > 0.001 else { return }
        let center = CGPoint(x: scroll.bounds.midX / scroll.zoomScale, y: scroll.bounds.midY / scroll.zoomScale)
        let size = CGSize(width: scroll.bounds.width / zoom, height: scroll.bounds.height / zoom)
        scroll.zoom(to: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                               width: size.width, height: size.height), animated: false)
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?
        let zoom: Binding<CGFloat>
        init(zoom: Binding<CGFloat>) { self.zoom = zoom }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            if abs(scale - zoom.wrappedValue) > 0.001 { zoom.wrappedValue = scale }
        }
    }
}
