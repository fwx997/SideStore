import UIKit
import ObjectiveC

/// Keep the storyboard item as the sender and popover anchor, including its segue.
@MainActor
@objc(SSCompanionToolbar)
final class SSCompanionToolbar: NSObject {
    @objc static func configure(_ item: UIBarButtonItem?) {
        guard let item, item.customView == nil,
              let bridge = NSClassFromString("LCCompanionBridge"),
              let method = class_getClassMethod(bridge, NSSelectorFromString("navigationButton")) else { return }
        typealias MakeButton = @convention(c) (AnyClass, Selector) -> Unmanaged<UIButton>
        let makeButton = unsafeBitCast(method_getImplementation(method), to: MakeButton.self)
        let button = makeButton(bridge, NSSelectorFromString("navigationButton")).takeUnretainedValue()
        item.customView = SSCompanionToolbarView(item: item, switchButton: button)
    }
}

final class SSCompanionToolbarView: UIStackView {
    private let actionButton = UIButton(type: .system)
    private let actionSlot = UIView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
    private weak var activeIndicator: UIActivityIndicatorView?

    override var intrinsicContentSize: CGSize { CGSize(width: 88, height: 44) }

    init(item: UIBarButtonItem, switchButton: UIButton) {
        super.init(frame: CGRect(x: 0, y: 0, width: 88, height: 44))
        axis = .horizontal
        spacing = 0
        accessibilityIdentifier = "lc.companion.group"
        actionButton.frame = actionSlot.bounds
        actionButton.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let symbol = UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        actionButton.setImage(UIImage(systemName: "plus", withConfiguration: symbol), for: .normal)
        actionButton.accessibilityIdentifier = "ss.companion.add"
        actionButton.accessibilityLabel = item.accessibilityLabel ?? NSLocalizedString("Add", comment: "")
        actionButton.addAction(UIAction { [weak item] _ in
            guard let item, let action = item.action else { return }
            UIApplication.shared.sendAction(action, to: item.target, from: item, for: nil)
        }, for: .primaryActionTriggered)
        actionSlot.addSubview(actionButton)
        addArrangedSubview(actionSlot)
        addArrangedSubview(switchButton)
        NSLayoutConstraint.activate([
            actionSlot.widthAnchor.constraint(equalToConstant: 44),
            actionSlot.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func showActivityIndicator(_ indicator: UIActivityIndicatorView?) {
        activeIndicator?.removeFromSuperview()
        activeIndicator = indicator
        actionButton.isHidden = indicator != nil
        guard let indicator else { return }
        actionSlot.addSubview(indicator)
        NSLayoutConstraint.activate([
            indicator.centerXAnchor.constraint(equalTo: actionSlot.centerXAnchor),
            indicator.centerYAnchor.constraint(equalTo: actionSlot.centerYAnchor)
        ])
    }
}
