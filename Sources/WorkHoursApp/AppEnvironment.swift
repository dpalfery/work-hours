import Foundation
import HoursApp
import HoursCore
import HoursStore
import Observation

@MainActor
@Observable
final class AppEnvironment {
    enum State {
        case failed(String)
        case ready(AppModel)
    }

    private(set) var state: State
    private(set) var started = false
    var pendingRule: PendingRule?
    var requestedSettingsTab: SettingsTab?

    init(model: AppModel) {
        state = .ready(model)
        started = true
    }

    init(previewError: String) {
        state = .failed(previewError)
        started = true
    }

    init() {
        do {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let url = AppPaths.storeURL(home: home)
            let machine = Host.current().localizedName ?? "this Mac"
            let store = try HoursStore(url: url, machine: machine)
            let model = AppModel(store: store, clock: SystemClock(),
                                 defaults: .standard, home: home, machine: machine)
            state = .ready(model)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            state = .failed("Could not open the hours store at \(AppPaths.storeURL(home: FileManager.default.homeDirectoryForCurrentUser).path). Nothing was deleted or recreated.\n\n\(message)")
        }
    }

    var model: AppModel? {
        if case .ready(let model) = state { return model }
        return nil
    }

    var storeErrorMessage: String? {
        if case .failed(let message) = state { return message }
        return nil
    }

    func startIfNeeded() async -> AppModel? {
        guard let model else { return nil }
        if !started {
            started = true
            await model.start()
            let defaults = UserDefaults.standard
            if !defaults.bool(forKey: AppSettings.loginItemInitializedKey) {
                try? LoginItem.enable()
                defaults.set(true, forKey: AppSettings.loginItemInitializedKey)
            }
        }
        return model
    }
}
