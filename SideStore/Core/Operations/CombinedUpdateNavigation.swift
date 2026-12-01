import UIKit
@MainActor
enum CombinedUpdateNavigation {
    static let requested = Notification.Name("LCCombinedUpdateRequested")
    private static var pending = false

    static func request() {
        pending = true
        NotificationCenter.default.post(name: requested, object: nil)
    }

    static func takeRequest() -> Bool {
        defer { pending = false }
        return pending
    }

    static func confirmDownload(from viewController: UIViewController?) async -> Bool {
        let presenter = UIApplication.shared.topViewController() ?? viewController
        guard let presenter, presenter.viewIfLoaded?.window != nil else { return false }
        return await withCheckedContinuation { continuation in
            let alert = UIAlertController(
                title: NSLocalizedString("Three-in-One Update", comment: ""),
                message: NSLocalizedString("You are signed out of SideStore. Download the update package only?", comment: ""),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: NSLocalizedString("Download Update Package", comment: ""), style: .default) { _ in
                continuation.resume(returning: true)
            })
            alert.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel) { _ in
                continuation.resume(returning: false)
            })
            presenter.present(alert, animated: true)
        }
    }

    static func showDownloadResult(_ result: CombinedRecoveryBackup.DownloadResult, from viewController: UIViewController?) {
        let manualSave = NSLocalizedString("In LiveContainer, open Settings → Three-in-One Maintenance → Local Recovery Backup, select the folder mounted in Open Minis and tap Save Now.", comment: "")
        let message: String
        switch result {
        case .saved:
            message = NSLocalizedString("The ZIP is in the selected recovery folder. In Open Minis, run install-local.sh from the mounted folder.", comment: "")
        case .cached:
            message = manualSave
        case .saveFailed(let error):
            let failure = String(format: NSLocalizedString("Automatic replacement failed: %@", comment: ""), error)
            message = "\(failure)\n\n\(manualSave)"
        }
        let alert = UIAlertController(title: NSLocalizedString("Update package downloaded", comment: ""), message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default))
        let presenter = UIApplication.shared.topViewController() ?? viewController
        presenter?.present(alert, animated: true)
    }
}
