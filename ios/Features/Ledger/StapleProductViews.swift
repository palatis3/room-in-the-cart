import SwiftUI

func stapleProductText(_ key: String, language: String? = nil) -> String {
    let bundle = language.flatMap { Bundle.main.path(forResource: $0, ofType: "lproj") }.flatMap(Bundle.init(path:))
    return String(localized: String.LocalizationValue(key), table: "StapleProducts", bundle: bundle ?? .main)
}

extension StapleProduct {
    var spoken: String {
        var parts = [stapleProductText("First choice") + ", " + preferred.label]
        if let backup { parts.append(stapleProductText("Backup") + ", " + backup.label) }
        if ask { parts.append(stapleProductText("Ask before replacing")) }
        return parts.joined(separator: ", ")
    }
}

struct StapleProductSession: Equatable {
    let scope: StapleProduct.Scope
    let accessGeneration, householdGeneration: UUID

    @MainActor static func current(_ model: LedgerModel, _ access: WorkspaceAccess, _ household: HouseholdModel,
                                   child: GuardianChildCoordinator?) -> Self? {
        guard UIApplication.shared.isProtectedDataAvailable, child?.presented != true, !household.guardianChildOnly,
              household.projection?.grantId == nil, model.ready, !model.hasPendingLedgerDeletion, !model.isRecoveredCopy,
              let workspace = model.sourceWorkspaceID,
              let adult = CapturePrivateIdentity.current(access: access, household: household) else { return nil }
        return Self(scope: .init(workspace: workspace, adult: adult), accessGeneration: access.generation,
                    householdGeneration: household.generation)
    }
}

/// Read once per private workspace. List scrolling only looks up an exact
/// staple name and renders its bounded thumbnails.
struct StapleProducts: Equatable {
    var session: StapleProductSession?
    var byName: [String: StapleProduct] = [:]
    var failed = false
    subscript(_ name: String) -> StapleProduct? {
        byName.isEmpty ? nil : byName[StapleProduct.key(name)]
    }
}

private struct StapleProductsKey: EnvironmentKey {
    static let defaultValue = StapleProducts()
}

extension EnvironmentValues {
    var stapleProducts: StapleProducts {
        get { self[StapleProductsKey.self] }
        set { self[StapleProductsKey.self] = newValue }
    }
}

struct StapleProductsRuntime: ViewModifier {
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene
    @State private var loaded = StapleProducts()
    @State private var refresh = UUID()

    private struct Request: Equatable {
        let session: StapleProductSession?
        let refresh: UUID
    }

    private var session: StapleProductSession? {
        guard scene != .background else { return nil }
        return .current(ledger, access, household, child: child)
    }

    func body(content: Content) -> some View {
        let current = session
        let request = Request(session: scene == .active ? current : nil, refresh: refresh)
        content
            .environment(\.stapleProducts, current != nil && loaded.session == current ? loaded : StapleProducts())
            .task(id: request) {
                if current != loaded.session { loaded = StapleProducts() }
                guard let opened = request.session else { return }
                do {
                    let rows = try await CaptureMediaStore.shared.stapleProducts(in: opened.scope) {
                        UIApplication.shared.applicationState == .active && session == opened && refresh == request.refresh
                    }
                    guard !Task.isCancelled, session == opened, refresh == request.refresh else { return }
                    loaded = StapleProducts(session: opened,
                        byName: Dictionary(uniqueKeysWithValues: rows.map { (StapleProduct.key($0.name), $0) }))
                } catch {
                    if !Task.isCancelled, session == opened, refresh == request.refresh {
                        loaded = StapleProducts(session: opened, failed: true)
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: CaptureMediaStore.stapleProductsChanged)) { change in
                if change.object as? UUID == current?.scope.workspace { refresh = UUID() }
            }
    }
}

struct StapleProductLabel: View {
    let pin: StapleProduct
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            product(pin.preferred, title: stapleProductText("First choice"))
            if let backup = pin.backup { product(backup, title: stapleProductText("Backup")) }
            if pin.ask {
                Label(stapleProductText("Ask before replacing"), systemImage: "bubble.left")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.warning)
            }
        }
        .padding(.vertical, 4)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: pin.spoken))
        .accessibilityIdentifier("stapleProduct.choices")
        .privacySensitive()
    }

    private func product(_ choice: StapleProduct.Choice, title: String) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
        return layout {
            if let data = choice.photo, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(Theme.action)
                Text(verbatim: choice.detail).font(.subheadline).foregroundStyle(Theme.ink)
                if !choice.barcode.isEmpty {
                    Text(verbatim: choice.barcode).font(.footnote.monospacedDigit()).foregroundStyle(Theme.secondary)
                }
            }
        }
    }
}

struct StapleProductLink: View {
    let name: String
    @Environment(\.stapleProducts) private var staples

    var body: some View {
        if let session = staples.session {
            if staples.failed {
                Button(stapleProductText("Couldn’t load pinned products. Try again.")) {
                    NotificationCenter.default.post(name: CaptureMediaStore.stapleProductsChanged, object: session.scope.workspace)
                }
            } else {
                let pin = staples[name]
                NavigationLink {
                    StapleProductEditor(name: name, session: session, original: pin)
                } label: {
                    if let pin {
                        VStack(alignment: .leading, spacing: 4) {
                            StapleProductLabel(pin: pin)
                            Label(stapleProductText("Edit pinned product"), systemImage: "pencil")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                        }
                    } else {
                        ShopActionLabel(stapleProductText("Pin a product and backup"),
                                        detail: stapleProductText("Remember a photo or barcode for next time."),
                                        systemImage: "pin")
                    }
                }
                .accessibilityIdentifier("stapleProduct.open")
                .privacySensitive()
            }
        }
    }
}

/// A list or its original grocery can be deleted independently of a pin.
struct PinnedProductsLink: View {
    @Environment(\.stapleProducts) private var staples

    var body: some View {
        if !staples.byName.isEmpty {
            NavigationLink { PinnedProductList() } label: {
                ShopActionLabel(stapleProductText("Pinned products"), systemImage: "pin")
            }
            .accessibilityIdentifier("stapleProduct.library")
        }
    }
}

private struct PinnedProductList: View {
    @Environment(\.stapleProducts) private var staples

    var body: some View {
        JournalList {
            ForEach(staples.byName.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                    id: \.name) { product in
                Section {
                    StapleProductLink(name: product.name)
                } header: {
                    Text(verbatim: product.name).marketJournalTitle(.title3)
                }
            }
        }
        .navigationTitle(stapleProductText("Pinned products"))
        .privacySensitive()
    }
}
