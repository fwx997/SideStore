//
//  AuthenticationViewController.swift
//  AltStore
//
//  Created by Riley Testut on 9/5/19.
//  Copyright © 2019 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit

import SideSign

final class AuthenticationViewController: UIViewController
{
    var authenticationHandler: ((String, String, @escaping (Result<(ALTAccount, ALTAppleAPISession), Error>) -> Void) -> Void)?
    var completionHandler: (((ALTAccount, ALTAppleAPISession, String)?) -> Void)?
    
    private weak var toastView: ToastView?
    private let loginProgressView = AuthenticationProgressView()
    private var authenticationAttempt: UUID?
    private var didAuthenticate = false
    
    @IBOutlet private var appleIDTextField: UITextField!
    @IBOutlet private var passwordTextField: UITextField!
    @IBOutlet private var signInButton: UIButton!
    
    @IBOutlet private var appleIDBackgroundView: UIView!
    @IBOutlet private var passwordBackgroundView: UIView!
    
    @IBOutlet private var scrollView: UIScrollView!
    @IBOutlet private var contentStackView: UIStackView!
    
    override func viewDidLoad()
    {
        super.viewDidLoad()
        
        // fetch anisette servers asap when loading Auth Screen (if list is empty)
        Task {
            if await AnisetteServersManager.shared.getActiveServerURLs().isEmpty {
                let sourceURL = UserDefaults.standard.menuAnisetteList
                do {
                    _ = try await AnisetteServersManager.shared.syncWithRemote(sourceURLString: sourceURL, forceRemote: true)
                    debugLog("AuthenticationViewController: Server list refresh request completed for sourceURL: \(sourceURL)")
                } catch {
                    debugLog("AuthenticationViewController: Server list refresh request Failed for sourceURL: \(sourceURL) Error: \(error)")
                }
            }
        }
        
        self.signInButton.activityIndicatorView.style = .medium
        self.signInButton.activityIndicatorView.color = .white
        configureLoginProgress()
        
        for view in [self.appleIDBackgroundView!, self.passwordBackgroundView!, self.signInButton!]
        {
            #if !os(tvOS)
            view.clipsToBounds = true
            #endif
            view.layer.cornerRadius = 16
        }

        self.appleIDTextField.autocapitalizationType = .none
        self.appleIDTextField.autocorrectionType = .no
        self.appleIDTextField.spellCheckingType = .no
        self.appleIDTextField.smartQuotesType = .no
        self.appleIDTextField.smartDashesType = .no
        self.appleIDTextField.smartInsertDeleteType = .no
        self.appleIDTextField.keyboardType = .emailAddress
        self.appleIDTextField.textContentType = .username

        self.passwordTextField.autocapitalizationType = .none
        self.passwordTextField.autocorrectionType = .no
        self.passwordTextField.spellCheckingType = .no
        self.passwordTextField.smartQuotesType = .no
        self.passwordTextField.smartDashesType = .no
        self.passwordTextField.smartInsertDeleteType = .no
        self.passwordTextField.textContentType = .password

        #if os(tvOS)
        self.appleIDBackgroundView.backgroundColor = .clear
        self.passwordBackgroundView.backgroundColor = .clear
        self.appleIDBackgroundView.isUserInteractionEnabled = true
        self.passwordBackgroundView.isUserInteractionEnabled = true
        self.appleIDTextField.borderStyle = .roundedRect
        self.passwordTextField.borderStyle = .roundedRect
        #endif

        if UIScreen.main.isExtraCompactHeight
        {
            self.contentStackView.spacing = 20
        }
        
        self.appleIDTextField.delegate = self
        self.passwordTextField.delegate = self

        NotificationCenter.default.addObserver(self, selector: #selector(AuthenticationViewController.textFieldDidChangeText(_:)), name: UITextField.textDidChangeNotification, object: self.appleIDTextField)
        NotificationCenter.default.addObserver(self, selector: #selector(AuthenticationViewController.textFieldDidChangeText(_:)), name: UITextField.textDidChangeNotification, object: self.passwordTextField)
        
        self.update()
    }
    
    override func viewDidDisappear(_ animated: Bool)
    {
        super.viewDidDisappear(animated)
        
        if isBeingDismissed || navigationController?.isBeingDismissed == true {
            authenticationAttempt = nil
            loginProgressView.stop()
            self.signInButton.isIndicatingActivity = false
        }
        self.toastView?.dismiss()
    }

    override var keyCommands: [UIKeyCommand]? {
        return [
            UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(handleTabKey(_:))),
            UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(handleShiftTabKey(_:)))
        ]
    }

    @objc private func handleTabKey(_ command: UIKeyCommand) {
        if self.appleIDTextField.isFirstResponder {
            self.passwordTextField.becomeFirstResponder()
        } else if self.passwordTextField.isFirstResponder {
            self.appleIDTextField.becomeFirstResponder()
        }
    }

    @objc private func handleShiftTabKey(_ command: UIKeyCommand) {
        if self.passwordTextField.isFirstResponder {
            self.appleIDTextField.becomeFirstResponder()
        } else if self.appleIDTextField.isFirstResponder {
            self.passwordTextField.becomeFirstResponder()
        }
    }
}

private extension AuthenticationViewController
{
    func update()
    {
        let available = authenticationAttempt == nil && !didAuthenticate
        self.appleIDTextField.isEnabled = available
        self.passwordTextField.isEnabled = available
        if available, let _ = self.validate()
        {
            self.signInButton.isEnabled = true
            self.signInButton.alpha = 1.0
        }
        else
        {
            self.signInButton.isEnabled = false
            self.signInButton.alpha = 0.6
        }
    }
    
    func validate() -> (String, String)?
    {
        guard
            let emailAddress = self.appleIDTextField.text?.trimmingCharacters(in: .whitespacesAndNewlines), !emailAddress.isEmpty,
            let password = self.passwordTextField.text?.trimmingCharacters(in: .whitespacesAndNewlines), !password.isEmpty
        else { return nil }
        
        return (emailAddress, password)
    }
}

private extension AuthenticationViewController {
    func configureLoginProgress() {
        loginProgressView.isHidden = true
        if let last = contentStackView.arrangedSubviews.last {
            contentStackView.setCustomSpacing(16, after: last)
        }
        contentStackView.addArrangedSubview(loginProgressView)
        let height = loginProgressView.heightAnchor.constraint(equalToConstant: 120)
        height.priority = .defaultHigh
        height.isActive = true
    }

    func showLoginProgress() {
        loginProgressView.isHidden = false
        view.layoutIfNeeded()
        let frame = loginProgressView.convert(loginProgressView.bounds, to: scrollView)
        scrollView.scrollRectToVisible(frame.insetBy(dx: 0, dy: -12), animated: true)
    }
}

extension AuthenticationViewController {
    func updateLoginProgress(_ stage: AuthenticationProgress.Stage) {
        guard authenticationAttempt != nil else { return }
        loginProgressView.record(stage)
    }
}

private final class AuthenticationProgressView: UITextView, UITextViewDelegate {
    private var timer: Task<Void, Never>?
    private var started = 0.0
    private var records: [(time: TimeInterval, message: String)] = []
    private var stage: AuthenticationProgress.Stage?

    init() {
        super.init(frame: .zero, textContainer: nil)
        translatesAutoresizingMaskIntoConstraints = false
        isEditable = false
        isSelectable = true
        isScrollEnabled = true
        alwaysBounceVertical = true
        showsVerticalScrollIndicator = true
        indicatorStyle = .white
        delegate = self
        backgroundColor = UIColor.white.withAlphaComponent(0.08)
        textColor = UIColor.white.withAlphaComponent(0.9)
        font = UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        layer.cornerRadius = 12
        accessibilityIdentifier = "signInProgress"
        accessibilityLabel = "登录进度"
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }
    deinit { timer?.cancel() }

    func begin() {
        stop()
        records.removeAll()
        stage = nil
        started = ProcessInfo.processInfo.systemUptime
        append("准备登录", resetPosition: true)
        timer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch { return }
                self?.render()
            }
        }
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    func finish(_ message: String) {
        stop()
        append(message)
    }

    func record(_ next: AuthenticationProgress.Stage) {
        guard next != stage else { return }
        stage = next
        append(Self.message(for: next))
        UIAccessibility.post(notification: .announcement, argument: Self.message(for: next))
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { render() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { render() }

    private var maximumVerticalOffset: CGFloat {
        max(-adjustedContentInset.top, contentSize.height - bounds.height + adjustedContentInset.bottom)
    }

    private func append(_ message: String, resetPosition: Bool = false) {
        records.append((ProcessInfo.processInfo.systemUptime, message))
        render(resetPosition: resetPosition)
    }

    private func render(resetPosition: Bool = false) {
        guard resetPosition || (!isTracking && !isDragging && !isDecelerating) else { return }
        let previousOffset = contentOffset
        let previousSelection = selectedRange
        let followsLatest = resetPosition || maximumVerticalOffset - previousOffset.y <= 1
        let now = ProcessInfo.processInfo.systemUptime
        let lines = records.enumerated().map { index, record in
            let elapsed = max(0, Int(record.time - started))
            let timestamp = String(format: "%02d:%02d", elapsed / 60, elapsed % 60)
            let wait = timer != nil && index == records.count - 1
                ? " · 等待 \(max(0, Int(now - record.time))) 秒" : ""
            return "\(timestamp)  \(record.message)\(wait)"
        }
        text = lines.joined(separator: "\n")
        if !resetPosition && previousSelection.location != NSNotFound && NSMaxRange(previousSelection) <= (text as NSString).length {
            selectedRange = previousSelection
        }
        layoutIfNeeded()
        let target = followsLatest ? CGPoint(x: 0, y: maximumVerticalOffset) : previousOffset
        setContentOffset(target, animated: false)
    }

    private static func message(for stage: AuthenticationProgress.Stage) -> String {
        switch stage {
        case .preparingLocalData: return "准备本机设备认证"
        case .remoteFallback: return "本机认证不可用，改用远程认证"
        case .preparingRemoteData(let index): return "准备远程设备认证（线路 \(index)）"
        case .contactingApple: return "联系 Apple 登录服务"
        case .checkingPassword: return "验证 Apple 账户密码"
        case .choosingVerificationMethod: return "等待选择验证码接收方式"
        case .requestingVerificationCode: return "请求发送验证码"
        case .waitingForVerificationCode: return "等待输入验证码"
        case .checkingVerificationCode: return "验证验证码"
        case .accountRepair: return "等待完成 Apple 账户验证"
        case .fetchingAccount: return "获取 Apple 账户信息"
        case .fetchingTeams: return "获取开发者账户"
        }
    }
}

private extension AuthenticationViewController
{
    @IBAction func authenticate()
    {
        guard authenticationAttempt == nil, !didAuthenticate,
              let (emailAddress, password) = self.validate() else { return }
        self.appleIDTextField.resignFirstResponder()
        self.passwordTextField.resignFirstResponder()
        loginProgressView.begin()
        showLoginProgress()
        guard let authenticationHandler else {
            loginProgressView.finish("登录尚未准备完成，请重试")
            return
        }

        let attempt = UUID()
        authenticationAttempt = attempt
        self.toastView?.dismiss()
        self.signInButton.isIndicatingActivity = true
        update()

        authenticationHandler(emailAddress, password) { [weak self] result in
            Task { @MainActor in
                guard let self, self.authenticationAttempt == attempt else { return }
                self.finishAuthentication(result, password: password)
            }
        }
    }

    func finishAuthentication(_ result: Result<(ALTAccount, ALTAppleAPISession), Error>, password: String) {
        authenticationAttempt = nil
        signInButton.isIndicatingActivity = false
        switch result {
        case .failure(DeveloperPortalError.userCancelled), .failure(is CancellationError):
            loginProgressView.finish("已取消本次验证")
        case .failure(DeveloperPortalError.accountRepairRequired):
            loginProgressView.finish("已取消账户验证")
        case .failure(let error):
            loginProgressView.finish(Self.failureProgressMessage(error))
            let titledError = (error as NSError).withLocalizedTitle(NSLocalizedString("Failed to Sign In", comment: ""))
            let toast = ToastView(error: titledError)
            toast.show(in: self)
            toast.backgroundColor = .white
            toast.textLabel.textColor = .altPrimary
            toast.detailTextLabel.textColor = .altPrimary
            self.toastView = toast
        case .success((let account, let session)):
            didAuthenticate = true
            loginProgressView.finish("登录完成")
            UIView.performWithoutAnimation {
                signInButton.setTitle(NSLocalizedString("Authenticated", comment: ""), for: .normal)
                signInButton.setImage(UIImage(systemName: "checkmark.circle.fill"), for: .normal)
                signInButton.layoutIfNeeded()
            }
            completionHandler?((account, session, password))
        }
        update()
    }

    static func failureProgressMessage(_ error: Error) -> String {
        var current = error as NSError
        for _ in 0..<4 {
            if current.domain == NSURLErrorDomain && current.code == URLError.timedOut.rawValue {
                return "等待超时，请重试"
            }
            guard let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            current = underlying
        }
        return "登录失败（错误码 \((error as NSError).code)）"
    }

    @IBAction func cancel(_ sender: UIBarButtonItem)
    {
        authenticationAttempt = nil
        loginProgressView.finish("已取消登录")
        signInButton.isIndicatingActivity = false
        let complete = completionHandler
        completionHandler = nil
        complete?(nil)
        guard !isBeingDismissed, navigationController?.isBeingDismissed != true else { return }
        dismiss(animated: true)
    }
}

extension AuthenticationViewController: UITextFieldDelegate
{
    func textFieldShouldReturn(_ textField: UITextField) -> Bool
    {
        switch textField
        {
        case self.appleIDTextField: self.passwordTextField.becomeFirstResponder()
        case self.passwordTextField: self.authenticate()
        default: break
        }
        
        self.update()
        
        return false
    }

    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool
    {
        if string == "\t"
        {
            switch textField
            {
            case self.appleIDTextField: self.passwordTextField.becomeFirstResponder()
            case self.passwordTextField: self.appleIDTextField.becomeFirstResponder()
            default: break
            }
            return false
        }
        return true
    }
    
    func textFieldDidBeginEditing(_ textField: UITextField)
    {
        guard UIScreen.main.isExtraCompactHeight else { return }
        
        // Position all the controls within visible frame.
        var contentOffset = self.scrollView.contentOffset
        contentOffset.y = 44
        self.scrollView.setContentOffset(contentOffset, animated: true)
    }
}

extension AuthenticationViewController
{
    @objc func textFieldDidChangeText(_ notification: Notification)
    {
        self.update()
    }

    #if os(tvOS)
    @objc private func focusAppleID()
    {
        self.appleIDTextField.becomeFirstResponder()
    }
    
    @objc private func focusPassword()
    {
        self.passwordTextField.becomeFirstResponder()
    }
    #endif
}