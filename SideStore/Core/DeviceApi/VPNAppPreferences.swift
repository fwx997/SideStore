// zh-patch: User-selected launch target for the local VPN prerequisite.
import Foundation
#if canImport(ObjectiveC)
import ObjectiveC
#endif

enum CombinedMaintenanceSettings {
    static var configuration: [String: Any]? {
        #if canImport(ObjectiveC)
        let selector = NSSelectorFromString("configuration")
        guard let bridge = NSClassFromString("LCCombinedSettings"),
              let method = class_getClassMethod(bridge, selector) else { return nil }
        typealias Read = @convention(c) (AnyClass, Selector) -> Unmanaged<NSDictionary>
        let read = unsafeBitCast(method_getImplementation(method), to: Read.self)
        return read(bridge, selector).takeUnretainedValue() as? [String: Any]
        #else
        return nil
        #endif
    }

    static var isAvailable: Bool { configuration != nil }

    static var networkAssistantEnabled: Bool { configuration?["networkAssistantEnabled"] as? Bool ?? false }

    static func setNetworkAssistantEnabled(_ enabled: Bool) {
        #if canImport(ObjectiveC)
        let selector = NSSelectorFromString("updateConfiguration:error:")
        guard let bridge = NSClassFromString("LCCombinedSettings"),
              let method = class_getClassMethod(bridge, selector) else { return }
        typealias Update = @convention(c) (AnyClass, Selector, NSDictionary, UnsafeMutableRawPointer?) -> Bool
        let update = unsafeBitCast(method_getImplementation(method), to: Update.self)
        _ = update(bridge, selector, ["networkAssistantEnabled": enabled] as NSDictionary, nil)
        #endif
    }

    static func checkNetworkAssistant() async throws {
        #if canImport(ObjectiveC)
        let selector = NSSelectorFromString("run:completion:")
        guard let bridge = NSClassFromString("LCNetworkAssistant"),
              let method = class_getClassMethod(bridge, selector) else {
            throw NSError(domain: "LCNetworkAssistant", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "当前宿主未提供网络助手，请更新三合一后重试。"])
        }
        typealias Completion = @convention(block) (NSString, NSString?) -> Void
        // The host retains this block until Shortcuts returns. A nonescaping
        // IMP argument traps when Objective-C copies it for asynchronous use.
        typealias Run = @convention(c) (AnyClass, Selector, NSString, @escaping Completion) -> Void
        let run = unsafeBitCast(method_getImplementation(method), to: Run.self)
        let result: (String, String?) = await withCheckedContinuation { continuation in
            run(bridge, selector, "check") { status, message in
                continuation.resume(returning: (status as String, message as String?))
            }
        }
        if result.0 == "verified" { return }
        if result.0 == "missing" {
            let install = NSSelectorFromString("offerInstallation")
            _ = (bridge as AnyObject).perform(install)
        }
        throw NSError(domain: "LCNetworkAssistant", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: result.1 ?? "未确认网络助手的版本或执行结果，请在 Live 的“三合一维护”中检测后重试。"])
        #endif
    }

    static func launchURL(callbackScheme: String) -> URL? {
        #if canImport(ObjectiveC)
        let selector = NSSelectorFromString("vpnLaunchURLWithCallbackScheme:")
        guard let bridge = NSClassFromString("LCCombinedSettings"),
              let method = class_getClassMethod(bridge, selector) else { return nil }
        typealias Read = @convention(c) (AnyClass, Selector, NSString) -> Unmanaged<NSURL>?
        let read = unsafeBitCast(method_getImplementation(method), to: Read.self)
        return read(bridge, selector, callbackScheme as NSString)?.takeUnretainedValue() as URL?
        #else
        return nil
        #endif
    }
}

enum VPNOperationContext {
    // Background refresh/Shortcuts are noninteractive even if the host is visible.
    @TaskLocal private static var handoffAttempt: VPNHandoffAttempt?

    static var isInteractive: Bool { handoffAttempt != nil }

    static func withOperation<T>(isInteractive: Bool, operation: () async throws -> T) async rethrows -> T {
        // Each manual invocation gets a fresh attempt, shared by its child tasks.
        // Returning from the VPN app must not delay the user's next invocation.
        try await $handoffAttempt.withValue(isInteractive ? VPNHandoffAttempt() : nil, operation: operation)
    }

    static func claimHandoff() -> Bool { handoffAttempt?.claim() ?? false }
}

private final class VPNHandoffAttempt: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        return true
    }
}

enum VPNAppDestination: String, CaseIterable {
    case localDevVPN
    case shortcut
    case customURL
}

enum VPNAppPreferences {
    static let autoOpenKey = "zh.vpn.autoOpen"
    static let destinationKey = "zh.vpn.destination"
    static let shortcutNameKey = "zh.vpn.shortcutName"
    static let customURLKey = "zh.vpn.customURL"
    static let localDevVPNURL = URL(string: "localdevvpn://")!
    static let defaultShortcutName = "打开 VPN"

    static func automaticallyOpens(in defaults: UserDefaults = .standard) -> Bool {
        if defaults === UserDefaults.standard, let values = CombinedMaintenanceSettings.configuration {
            return values["autoOpen"] as? Bool ?? true
        }
        return defaults.object(forKey: autoOpenKey) as? Bool ?? true
    }

    static func destination(in defaults: UserDefaults = .standard) -> VPNAppDestination {
        if defaults === UserDefaults.standard, let values = CombinedMaintenanceSettings.configuration {
            return VPNAppDestination(rawValue: values["destination"] as? String ?? "") ?? .localDevVPN
        }
        return VPNAppDestination(rawValue: defaults.string(forKey: destinationKey) ?? "") ?? .localDevVPN
    }

    static func launchURL(in defaults: UserDefaults = .standard, callbackScheme: String = "sidestore") -> URL? {
        if defaults === UserDefaults.standard, CombinedMaintenanceSettings.isAvailable {
            return CombinedMaintenanceSettings.launchURL(callbackScheme: callbackScheme)
        }
        switch destination(in: defaults) {
        case .localDevVPN:
            var components = URLComponents()
            components.scheme = "localdevvpn"
            components.host = "enable"
            components.queryItems = [URLQueryItem(name: "scheme", value: callbackScheme)]
            return components.url
        case .shortcut:
            let name = (defaults.string(forKey: shortcutNameKey) ?? defaultShortcutName)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            var components = URLComponents()
            components.scheme = "shortcuts"
            components.host = "run-shortcut"
            components.queryItems = [URLQueryItem(name: "name", value: name)]
            return components.url
        case .customURL:
            return customLaunchURL(defaults.string(forKey: customURLKey) ?? "")
        }
    }

    static func customLaunchURL(_ value: String) -> URL? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              value.contains("://"), let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              !["http", "https", "file", "data", "javascript", "tel", "sms", "mailto"].contains(scheme)
        else { return nil }
        return url
    }
}

enum LocalVPNDetection {
    // iOS may keep IPv6-only utun interfaces for system services with no user VPN.
    // Only count IPv6 tunnels when the user explicitly configured an IPv6 peer.
    static func isTunnel(name: String, address: String, allowIPv6: Bool) -> Bool {
        let name = name.lowercased()
        guard name.hasPrefix("utun") || name.hasPrefix("ipsec") else { return false }
        let octets = address.split(separator: ".").compactMap { UInt8($0) }
        if octets.count == 4 {
            return octets[0] > 0 && octets[0] != 127 && octets[0] < 224
        }
        let lower = address.lowercased()
        return allowIPv6 && lower.contains(":") && !lower.hasPrefix("fe80:") && lower != "::" && lower != "::1"
    }
}
