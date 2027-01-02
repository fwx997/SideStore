import UIKit
import SideSign

// The login screen has no companion toolbar; keep unused extension branches
// type-checked without bringing the unrelated app-switching host into this fixture.
final class SSCompanionToolbarView: UIView {
    func showActivityIndicator(_ indicator: UIActivityIndicatorView?) {
        preconditionFailure("The authentication preview must not mount a companion toolbar")
    }
}

func debugLog(_ value: String) {}
extension UIColor {
    static var altPrimary: UIColor { UIColor(named: "Primary")! }
    static var altInvertedPrimary: UIColor { .white }
}
extension NSError {
    var localizedTitle: String? { userInfo["previewTitle"] as? String }
    func withLocalizedTitle(_ title: String) -> NSError {
        var info = userInfo
        info["previewTitle"] = title
        return NSError(domain: domain, code: code, userInfo: info)
    }
}
struct ErrorProcessing {
    enum InfoMode { case fullError, localizedDescription }
    init(_ mode: InfoMode) {}
    func getDescription(error: NSError) -> String { error.localizedDescription }
}
actor AnisetteServersManager {
    static let shared = AnisetteServersManager()
    static let defaultSource = "https://offline.invalid"
    func getActiveServerURLs() -> [String] { ["https://offline.invalid"] }
    func syncWithRemote(sourceURLString: String, forceRemote: Bool) async throws -> Bool {
        fatalError("The native UI fixture must never contact a server")
    }
}
extension UserDefaults { var menuAnisetteList: String { "https://offline.invalid" } }

@main final class AuthPreviewDelegate: UIResponder, UIApplicationDelegate {}

@objc(AuthPreviewScene) final class AuthPreviewScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var completions: [(Result<(ALTAccount, ALTAppleAPISession), Error>) -> Void] = []
    private var cancelled = 0
    private var hasStarted = false
    private let output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = CommandLine.arguments.contains("dark") ? .dark : .light
        let presenter = UIViewController()
        presenter.view.backgroundColor = .systemBackground
        window.rootViewController = presenter
        window.makeKeyAndVisible()
        self.window = window
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        guard !hasStarted, let presenter = window?.rootViewController else { return }
        hasStarted = true
        Task { @MainActor in
            do {
                try await exercise(presenter)
                try write(["passed": true, "captures": 6, "duplicateSubmissions": false,
                           "lateCallbackIgnored": true, "cancelled": cancelled,
                           "historyScrollable": true, "historyPreserved": true,
                           "updatesKeepScrolledPosition": true, "autoFollowResumesAtBottom": true], name: "result.json")
            } catch {
                try? write(["passed": false, "error": String(describing: error)], name: "result.json")
            }
        }
    }

    private func exercise(_ presenter: UIViewController) async throws {
        let storyboard = UIStoryboard(name: "Authentication", bundle: nil)
        let navigation = storyboard.instantiateViewController(withIdentifier: "navigationController") as! UINavigationController
        let auth = storyboard.instantiateViewController(withIdentifier: "authenticationViewController") as! AuthenticationViewController
        navigation.isModalInPresentation = true
        navigation.view.tintColor = .altInvertedPrimary
        navigation.setViewControllers([auth], animated: false)
        auth.loadViewIfNeeded()
        auth.authenticationHandler = { [weak self] _, _, completion in self?.completions.append(completion) }
        auth.completionHandler = { [weak self] result in
            precondition(result == nil, "A late success must not complete the new attempt")
            self?.cancelled += 1
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            presenter.present(navigation, animated: true) { continuation.resume() }
        }
        navigation.view.layoutIfNeeded()
        precondition(navigation.topViewController === auth && auth.view.window === window,
                     "The production login must be mounted before inspecting its outlets")
        let email = auth.value(forKey: "appleIDTextField") as! UITextField
        let password = auth.value(forKey: "passwordTextField") as! UITextField
        let button = auth.value(forKey: "signInButton") as! UIButton
        let scroll = auth.value(forKey: "scrollView") as! UIScrollView
        let progress = descendants(auth.view).compactMap { $0 as? UITextView }.first { $0.accessibilityIdentifier == "signInProgress" }!
        precondition(progress.isHidden)
        try capture(auth, name: "idle")
        email.text = "preview@example.invalid"
        password.text = "offline-fixture"
        email.becomeFirstResponder()
        try await pause(0.2)
        auth.perform(NSSelectorFromString("authenticate"))
        auth.perform(NSSelectorFromString("authenticate"))
        precondition(completions.count == 1, "Return and button presses must share the submission guard")
        precondition(!email.isEnabled && !password.isEnabled && button.isIndicatingActivity)
        auth.updateLoginProgress(.preparingLocalData)
        auth.updateLoginProgress(.remoteFallback)
        auth.updateLoginProgress(.preparingRemoteData(1))
        try await pause(1.2)
        precondition(progress.text.contains("等待 ") && progress.text.contains("改用远程认证"))
        precondition(!progress.text.contains("preview@") && !progress.text.contains("offline-fixture"))
        try capture(auth, name: "remote-progress")
        try await exerciseHistory(auth, progress: progress)
        auth.updateLoginProgress(.waitingForVerificationCode)
        try await pause(0.2)
        precondition(progress.text.contains("等待输入验证码"))
        try capture(auth, name: "verification")
        let oldCompletion = completions[0]
        oldCompletion(.failure(URLError(.timedOut)))
        try await pause(0.5)
        precondition(!button.isIndicatingActivity && button.isEnabled && email.isEnabled)
        precondition(progress.text.contains("等待超时"))
        let stoppedText = progress.text
        try await pause(1.1)
        precondition(progress.text == stoppedText, "The elapsed timer must stop after failure")
        try capture(auth, name: "timeout")
        descendants(navigation.view).compactMap { $0 as? ToastView }.forEach { $0.dismiss() }
        try await pause(0.3)
        let bottom = max(-scroll.adjustedContentInset.top,
                         scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
        try capture(auth, name: "footer")
        auth.perform(NSSelectorFromString("authenticate"))
        precondition(completions.count == 2)
        precondition(!progress.text.contains("线路 16"), "A new attempt starts its own history")
        oldCompletion(.success((ALTAccount(), ALTAppleAPISession())))
        try await pause(0.2)
        precondition(button.isIndicatingActivity && cancelled == 0)
        auth.updateLoginProgress(.preparingRemoteData(2))
        let barButton = auth.navigationItem.leftBarButtonItem!
        auth.perform(barButton.action!, with: barButton)
        completions[1](.success((ALTAccount(), ALTAppleAPISession())))
        try await waitForDismissal(navigation)
        precondition(cancelled == 1 && !button.isIndicatingActivity)
        precondition(navigation.presentingViewController == nil)
        let cancelledText = progress.text
        try await pause(1.1)
        precondition(progress.text == cancelledText, "A dismissed login must not keep its timer alive")
    }

    private func exerciseHistory(_ auth: AuthenticationViewController, progress: UITextView) async throws {
        for route in 2...16 { auth.updateLoginProgress(.preparingRemoteData(route)) }
        try await pause(0.2)
        precondition(progress.isScrollEnabled && progress.panGestureRecognizer.isEnabled)
        precondition(progress.contentSize.height > progress.bounds.height + 100)
        precondition(progress.text.contains("准备登录") && progress.text.contains("线路 16"),
                     "Keep the complete current attempt beyond twelve stages")
        progress.setContentOffset(CGPoint(x: 0, y: -progress.adjustedContentInset.top), animated: false)
        progress.selectedRange = NSRange(location: 0, length: 5)
        let position = progress.contentOffset.y
        let selected = progress.selectedRange
        let beforeTick = progress.text
        try await pause(1.2)
        precondition(progress.text != beforeTick, "The elapsed timer must still update while reading history")
        precondition(abs(progress.contentOffset.y - position) <= 1 && progress.selectedRange == selected,
                     "Timer updates must preserve the history position and selection")
        auth.updateLoginProgress(.contactingApple)
        try await pause(0.2)
        precondition(abs(progress.contentOffset.y - position) <= 1,
                     "New stages must not pull a history reader to the bottom")
        progress.selectedRange = NSRange(location: 0, length: 0)
        progress.flashScrollIndicators()
        try capture(auth, name: "history")
        let bottom = max(-progress.adjustedContentInset.top,
                         progress.contentSize.height - progress.bounds.height + progress.adjustedContentInset.bottom)
        progress.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
        auth.updateLoginProgress(.checkingPassword)
        try await pause(0.2)
        let updatedBottom = max(-progress.adjustedContentInset.top,
                                progress.contentSize.height - progress.bounds.height + progress.adjustedContentInset.bottom)
        precondition(abs(progress.contentOffset.y - updatedBottom) <= 1,
                     "Returning to the bottom must resume following new stages")
    }

    private func capture(_ auth: AuthenticationViewController, name: String) throws {
        guard let window else { return }
        window.layoutIfNeeded()
        let views = descendants(auth.view)
        let progress = views.compactMap { $0 as? UITextView }.first { $0.accessibilityIdentifier == "signInProgress" }!
        let why = views.compactMap { $0 as? UILabel }.first { $0.text == "为什么需要这个？" }!
        let footer = why.superview!
        let body = footer.subviews.compactMap { $0 as? UILabel }.first { $0.numberOfLines == 0 }!
        let scroll = auth.value(forKey: "scrollView") as! UIScrollView
        let safe = auth.view.convert(auth.view.safeAreaLayoutGuide.layoutFrame, to: window)
        let footerFrame = footer.convert(footer.bounds, to: window)
        let progressFrame = progress.convert(progress.bounds, to: window)
        let needed = body.sizeThatFits(CGSize(width: body.bounds.width, height: .greatestFiniteMagnitude)).height
        precondition(body.bounds.height + 2 >= needed, "The existing footer must not be truncated")
        precondition(footerFrame.minX >= safe.minX - 1 && footerFrame.maxX <= safe.maxX + 1)
        if name == "footer" || name == "idle" {
            precondition(safe.maxY - footerFrame.maxY >= 24, "Leave space above the home indicator or sheet edge")
        }
        if name == "remote-progress" || name == "verification" {
            precondition(!progress.isHidden && progressFrame.height >= 119)
            precondition(progressFrame.minY >= safe.minY - 1 && progressFrame.maxY <= safe.maxY + 1)
        }
        let details: [String: Any] = [
            "window": NSCoder.string(for: window.bounds), "safe": NSCoder.string(for: safe),
            "footer": NSCoder.string(for: footerFrame), "footerInset": safe.maxY - footerFrame.maxY,
            "footerFits": body.bounds.height + 2 >= needed, "progress": NSCoder.string(for: progressFrame),
            "progressText": progress.text ?? "", "scrollSize": NSCoder.string(for: scroll.contentSize),
            "progressScrollable": progress.isScrollEnabled, "progressOffsetY": progress.contentOffset.y,
            "progressContentHeight": progress.contentSize.height,
            "contentAmbiguous": scroll.subviews.contains { $0.hasAmbiguousLayout },
            "style": window.traitCollection.userInterfaceStyle == .dark ? "dark" : "light",
        ]
        try write(details, name: "\(name).json")
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        let data = renderer.pngData { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        try data.write(to: output.appendingPathComponent("\(name).png"))
    }

    private func waitForDismissal(_ navigation: UINavigationController) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while navigation.presentingViewController != nil && ProcessInfo.processInfo.systemUptime < deadline {
            try await pause(0.05)
        }
        precondition(navigation.presentingViewController == nil,
                     "A cancelled login must finish its native dismissal")
    }

    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
    private func pause(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    private func write(_ value: [String: Any], name: String) throws {
        try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent(name))
    }
}