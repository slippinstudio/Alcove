import Foundation
import Sparkle

@MainActor
protocol ApplicationUpdating: AnyObject {
    var canCheckForUpdates: Bool { get }

    func checkForUpdates()
}

@MainActor
final class ApplicationUpdateController: NSObject, ApplicationUpdating, SPUUpdaterDelegate {
    private let allowedUpdateChannels: Set<String>
    private var updaterController: SPUStandardUpdaterController?
    private var canCheckForUpdatesObservation: NSKeyValueObservation?
    var onCanCheckForUpdatesChanged: (@MainActor (Bool) -> Void)?

    init(
        updaterEnabled: Bool = (Bundle.main.object(
            forInfoDictionaryKey: "AlcoveUpdaterEnabled"
        ) as? String)?.localizedCaseInsensitiveCompare("YES") == .orderedSame,
        updateChannel: String = Bundle.main.object(
            forInfoDictionaryKey: "AlcoveUpdateChannel"
        ) as? String ?? "stable"
    ) {
        allowedUpdateChannels = Self.allowedChannels(for: updateChannel)
        super.init()
        if updaterEnabled {
            let controller = SPUStandardUpdaterController(
                startingUpdater: true,
                updaterDelegate: self,
                userDriverDelegate: nil
            )
            updaterController = controller
            canCheckForUpdatesObservation = controller.updater.observe(
                \.canCheckForUpdates,
                options: [.new]
            ) { [weak self] _, change in
                guard let canCheck = change.newValue else { return }
                Task { @MainActor [weak self] in
                    self?.onCanCheckForUpdatesChanged?(canCheck)
                }
            }
        }
    }

    var canCheckForUpdates: Bool {
        updaterController?.updater.canCheckForUpdates == true
    }

    func checkForUpdates() {
        updaterController?.checkForUpdates(nil)
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        allowedUpdateChannels
    }

    static func allowedChannels(for updateChannel: String) -> Set<String> {
        switch updateChannel {
        case "stable": []
        case "beta": ["beta"]
        case "alpha": ["alpha", "beta"]
        default:
            preconditionFailure("Unsupported Alcove update channel: \(updateChannel)")
        }
    }
}
