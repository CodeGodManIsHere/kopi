import Foundation

/// Auto-update against upstream `amnotpopichu/kopi` is disabled in this menu-bar fork
/// so custom changes are never overwritten.
@MainActor
final class Updater: ObservableObject {
    enum State: Equatable {
        case idle, checking, current
        case available(String)
        case installing(String)
        case failed(String)
    }

    @Published private(set) var state = State.current
    private let model: AppModel
    var isLocked: () -> Bool = { false }

    init(model: AppModel) {
        self.model = model
    }

    var installed: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    func start() {}
    func check() async { state = .current }
    func installNow() {}
}
