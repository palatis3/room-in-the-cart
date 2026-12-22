import DeclaredAgeRange
import SwiftUI

/// No date of birth, raw range or eligibility decision is saved.
enum HouseholdAccountAccess: Hashable {
    case declarationRequired, confirmedAdult, privatePlanning, existingAccountDeletion

    var allowsHousehold: Bool { self == .confirmedAdult || self == .declarationRequired }

    enum InvalidRange: Error { case missingOrContradictoryBounds }

    static func sharedRange(lower: Int?, upper: Int?) throws -> Self {
        guard lower != nil || upper != nil else { throw InvalidRange.missingOrContradictoryBounds }
        if let lower, let upper, lower > upper { throw InvalidRange.missingOrContradictoryBounds }
        return (lower ?? 0) >= 18 ? .confirmedAdult : .privatePlanning
    }
}

/// The response describes the iCloud account on this device, independently of any
/// household or guardian profile. Keep only the outcome of this foreground check.
@MainActor final class RegionalAgeCheck: ObservableObject {
    enum State: Equatable { case waiting, checking, ready, declined, unavailable }

    @Published private(set) var state: State = .waiting
    private(set) var hasOpenedWorkspace = false
    private(set) var accountAccess: HouseholdAccountAccess = .privatePlanning
    @Published private(set) var accountGeneration = UUID()
    @Published var deferredURL: URL?
    private var task: Task<Void, Never>?
    private var eligibilityDeadline: Task<Void, Never>?
    private let eligibilityTimeout: Duration

    init(eligibilityTimeout: Duration = .seconds(15)) {
        self.eligibilityTimeout = eligibilityTimeout
    }

    func approvedURL(active: Bool) -> URL? {
        active && state == .ready ? deferredURL : nil
    }

    func reset(accountChanged: Bool = false) {
        if accountChanged {
            hasOpenedWorkspace = false
            accountGeneration = UUID()
        }
        eligibilityDeadline?.cancel()
        eligibilityDeadline = nil
        task?.cancel()
        task = nil
        deferredURL = nil
        state = .waiting
    }

    @discardableResult
    func start(required: @escaping @MainActor () async throws -> Bool,
               request: @escaping @MainActor () async throws -> HouseholdAccountAccess?) -> Task<Void, Never>? {
        guard state != .checking, state != .ready else { return nil }
        state = .checking
        // Only bound the automatic lookup. Never time out Apple's interactive
        // sharing sheet or open the workspace when eligibility is unknown.
        let deadline = Task { @MainActor [weak self, eligibilityTimeout] in
            do { try await Task.sleep(for: eligibilityTimeout) } catch { return }
            guard !Task.isCancelled, let self, state == .checking else { return }
            task?.cancel()
            task = nil
            state = .unavailable
        }
        eligibilityDeadline = deadline
        let work = Task { @MainActor [weak self] in
            defer { deadline.cancel() }
            do {
                let isRequired = try await required()
                deadline.cancel()
                try Task.checkCancellation()
                let access: HouseholdAccountAccess? = isRequired ? try await request() : .declarationRequired
                try Task.checkCancellation()
                guard let self else { return }
                if let access {
                    accountAccess = access
                    hasOpenedWorkspace = true
                    state = .ready
                } else {
                    state = .declined
                }
            } catch {
                if !Task.isCancelled { self?.state = .unavailable }
            }
        }
        task = work
        return work
    }
}

struct GroceryURLDelivery: ViewModifier {
    let approvedURL: Binding<URL?>?
    let receive: (URL) -> Void

    @ViewBuilder func body(content: Content) -> some View {
        if let approvedURL {
            content.onChange(of: approvedURL.wrappedValue, initial: true) { _, url in
                guard let url else { return }
                approvedURL.wrappedValue = nil
                receive(url)
            }
        } else {
            content.onOpenURL(perform: receive)
        }
    }
}

@available(iOS 26.2, *)
struct RegionalAgeCheckWindow<Content: View>: View {
    @Environment(\.scenePhase) private var phase
    @StateObject private var check = RegionalAgeCheck()
    @StateObject private var shield = RegionalAgeWindowShield()
    @ViewBuilder let content: (Binding<URL?>, HouseholdAccountAccess) -> Content

    private var allowed: Bool { check.state == .ready && phase == .active }

    var body: some View {
        CheckedShoppingWorkspace(check: check, phase: phase, content: content)
            .background(RegionalAgeWindowAnchor(shield: shield))
            .onOpenURL { check.deferredURL = $0 }
            .onChange(of: shield.attached, initial: true) { _, _ in synchronize() }
            .onChange(of: check.state) { _, _ in synchronize() }
            .onChange(of: phase, initial: true) { _, phase in
                if phase == .background {
                    check.reset()
                }
                synchronize()
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSUbiquityIdentityDidChange)) { _ in
                check.reset(accountChanged: true)
                synchronize()
            }
            .onDisappear {
                check.reset()
                shield.uncover()
            }
    }

    private func synchronize() {
        if allowed {
            shield.uncover()
            return
        }
        // The separate opaque window also covers a sheet presented by the workspace.
        guard let presenter = shield.cover(with: RegionalAgeStatus(check: check, retry: start),
                                           active: phase == .active) else { return }
        if phase == .active && check.state == .waiting { start(in: presenter) }
    }

    private func start() {
        guard phase == .active, let presenter = shield.presenter else { return }
        start(in: presenter)
    }

    private func start(in presenter: UIViewController) {
        check.start {
            if #available(iOS 26.4, *) {
                #if compiler(>=6.3)
                return try await AgeRangeService.shared.requiredRegulatoryFeatures.contains(.declaredAgeRangeRequired)
                #else
                // Xcode 26.3's SDK cannot determine the required features on this OS.
                throw AgeRangeService.Error.invalidRequest
                #endif
            }
            return try await AgeRangeService.shared.isEligibleForAgeFeatures
        } request: {
            // Apple defines the categories for a regulated account. These request
            // boundaries distinguish an adult range from private Free access.
            switch try await AgeRangeService.shared.requestAgeRange(ageGates: 13, 16, 18, in: presenter) {
            case .sharing(let range):
                return try HouseholdAccountAccess.sharedRange(lower: range.lowerBound, upper: range.upperBound)
            case .declinedSharing: return nil
            @unknown default: throw AgeRangeService.Error.invalidRequest
            }
        }
    }
}

/// Keep the same view identity after the first successful check, including while
/// the scene's shield covers a shop that has an unsaved local editor.
struct CheckedShoppingWorkspace<Content: View>: View {
    @ObservedObject var check: RegionalAgeCheck
    let phase: ScenePhase
    @ViewBuilder let content: (Binding<URL?>, HouseholdAccountAccess) -> Content

    var body: some View {
        let allowed = check.state == .ready && phase == .active
        ZStack {
            if check.hasOpenedWorkspace {
                content(Binding(get: { check.approvedURL(active: phase == .active) }, set: { check.deferredURL = $0 }), check.accountAccess)
                    .id(check.accountAccess.allowsHousehold)
                    .id(check.accountGeneration)
                    .environment(\.scenePhase, check.state == .ready ? phase : .background)
                    .allowsHitTesting(allowed)
                    .accessibilityHidden(!allowed)
            }
            if !allowed { Color(uiColor: .systemBackground).ignoresSafeArea() }
        }
    }
}

struct RegionalAgeStatus: View {
    @ObservedObject var check: RegionalAgeCheck
    let retry: () -> Void

    @AppStorage("appearance") private var appearance = "system"
    @AccessibilityFocusState private var statusFocused: Bool

    var body: some View {
        Group {
            switch check.state {
            case .declined, .unavailable:
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Apple Account age check")
                            .marketJournalTitle(.title)
                            .accessibilityFocused($statusFocused)
                        if check.state == .declined {
                            Text("An age range is required for this Apple Account. You can try sharing it again.")
                        } else {
                            Text("The age check couldn’t finish. Check your connection and Apple Account, then try again.")
                        }
                        Button("Try again", action: retry)
                            .buttonStyle(PrimaryAction())
                            .accessibilityIdentifier("regionalAge.retry")
                    }
                    .frame(maxWidth: 520, alignment: .leading)
                    .padding(20)
                    .frame(maxWidth: .infinity)
                }
                .onAppear { statusFocused = true }
            case .ready, .waiting, .checking:
                ProgressView("Checking age requirements…")
                    .tint(Theme.action)
                    .padding(20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Theme.ink)
        .background(Theme.canvas.ignoresSafeArea())
        .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
    }
}

/// Block the scene above its presented controllers while leaving their view hierarchy intact.
@MainActor final class RegionalAgeWindowShield: ObservableObject {
    @Published private(set) var attached = false
    private weak var source: UIWindow?
    private weak var previousKey: UIWindow?
    private var coverWindow: UIWindow?
    private var priorInteraction = true
    private var priorAccessibilityHidden = false

    var presenter: UIViewController? { coverWindow?.rootViewController }

    func attach(to window: UIWindow?) {
        guard window !== source else { return }
        uncover()
        source = window
        attached = window != nil
    }

    func cover(with status: RegionalAgeStatus, active: Bool) -> UIViewController? {
        guard let source, let scene = source.windowScene else { return nil }
        if let coverWindow {
            if active && !coverWindow.isKeyWindow {
                source.endEditing(true)
                coverWindow.makeKey()
            }
            return presenter
        }
        let cover = UIWindow(windowScene: scene)
        let controller = UIHostingController(rootView: status)
        controller.view.backgroundColor = .systemBackground
        controller.view.accessibilityViewIsModal = true
        cover.rootViewController = controller
        cover.backgroundColor = .systemBackground
        cover.isOpaque = true
        cover.windowLevel = .init(rawValue: UIWindow.Level.alert.rawValue + 1)
        previousKey = scene.keyWindow
        priorInteraction = source.isUserInteractionEnabled
        priorAccessibilityHidden = source.accessibilityElementsHidden
        source.isUserInteractionEnabled = false
        source.accessibilityElementsHidden = true
        coverWindow = cover
        if active {
            source.endEditing(true)
            cover.makeKeyAndVisible()
        } else {
            cover.isHidden = false
        }
        return controller
    }

    func uncover() {
        guard let coverWindow else { return }
        let restoreKey = coverWindow.isKeyWindow
        coverWindow.isHidden = true
        source?.isUserInteractionEnabled = priorInteraction
        source?.accessibilityElementsHidden = priorAccessibilityHidden
        if restoreKey {
            let target = previousKey?.isHidden == false ? previousKey : source
            target?.makeKey()
        }
        self.coverWindow = nil
        previousKey = nil
    }
}

private struct RegionalAgeWindowAnchor: UIViewRepresentable {
    let shield: RegionalAgeWindowShield
    func makeUIView(context: Context) -> WindowProbe {
        let view = WindowProbe()
        view.isUserInteractionEnabled = false
        view.shield = shield
        return view
    }
    func updateUIView(_ view: WindowProbe, context: Context) {}

    final class WindowProbe: UIView {
        weak var shield: RegionalAgeWindowShield?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            Task { @MainActor [weak self] in
                guard let self else { return }
                shield?.attach(to: window)
            }
        }
    }
}
