import Foundation
import CryptoKit
import ObjectiveC

/// The host owns backup files and the user-selected document-provider bookmark.
/// Standalone SideStore has no host bridge and keeps its existing behavior.
enum CombinedRecoveryBackup {
    private static var automaticPublishSelector: Selector {
        NSSelectorFromString("publishAutomaticallyForBuild:packageRevision:completion:")
    }

    static var supportsAutomaticPublication: Bool {
        guard let bridge = NSClassFromString("LCRecoveryBackup") else { return false }
        return class_getClassMethod(bridge, automaticPublishSelector) != nil
    }

    static func reusablePackage(sha256: String, destination: URL) async throws -> URL? {
        let selector = NSSelectorFromString("reusePackageWithSHA256:destination:completion:")
        guard let bridge = NSClassFromString("LCRecoveryBackup"),
              let method = class_getClassMethod(bridge, selector) else { return nil }
        typealias Completion = @convention(block) (NSURL?, NSError?) -> Void
        typealias Reuse = @convention(c) (AnyClass, Selector, NSString, NSURL, Completion) -> Void
        let reuse = unsafeBitCast(method_getImplementation(method), to: Reuse.self)
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL?, Error>) in
            let completion: Completion = { url, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: url as URL?) }
            }
            reuse(bridge, selector, sha256 as NSString, destination as NSURL, completion)
        }
    }

    static func isWaitingForSharedPackage(_ error: Error) -> Bool {
        let value = error as NSError
        return value.domain == "LCRecoveryBackup" && value.code == 2
    }

    static func retainVerifiedDownload(_ zip: URL, sha256: String) throws {
        let data = try Data(contentsOf: zip, options: .mappedIfSafe)
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard actual == sha256.lowercased() else {
            throw NSError(domain: "CombinedRecoveryPackage", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("The update package checksum does not match the update source. Check for updates again.", comment: "")])
        }
        // Preserve the verified ZIP if extraction, signing or exporting fails.
        try retainDownload(zip, sha256: sha256)
    }

    static func retainDownload(_ zip: URL, sha256: String) throws {
        let selector = NSSelectorFromString("retainDownloadedPackage:SHA256:error:")
        guard let bridge = NSClassFromString("LCRecoveryBackup"),
              let method = class_getClassMethod(bridge, selector) else { return }
        typealias Retain = @convention(c) (AnyClass, Selector, NSURL, NSString, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool
        let retain = unsafeBitCast(method_getImplementation(method), to: Retain.self)
        var error: NSError?
        guard retain(bridge, selector, zip as NSURL, sha256 as NSString, &error) else {
            throw error ?? NSError(domain: "CombinedRecoveryPackage", code: 4,
                                  userInfo: [NSLocalizedDescriptionKey: "无法保存已下载的更新包，请释放存储空间后重试。"])
        }
    }

    static func preparePackage(_ zip: URL, destination: URL) throws -> URL {
        let selector = NSSelectorFromString("preparePackage:destination:error:")
        guard let bridge = NSClassFromString("LCRecoveryBackup"),
              let method = class_getClassMethod(bridge, selector) else {
            throw NSError(domain: "CombinedRecoveryPackage", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "当前宿主无法读取完整更新 ZIP。"])
        }
        typealias Prepare = @convention(c) (AnyClass, Selector, NSURL, NSURL, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Unmanaged<NSURL>?
        let prepare = unsafeBitCast(method_getImplementation(method), to: Prepare.self)
        var error: NSError?
        guard let ipa = prepare(bridge, selector, zip as NSURL, destination as NSURL, &error)?.takeUnretainedValue() else {
            throw error ?? NSError(domain: "CombinedRecoveryPackage", code: 2,
                                   userInfo: [NSLocalizedDescriptionKey: "完整更新 ZIP 校验失败。"])
        }
        return ipa as URL
    }

    static func captureVerifiedUpdate(_ context: InstallAppOperationContext) {
        context.recoveryUpdateCaptured = false
        guard context.targetsRunningStore, !context.shouldUseRunningStoreBundle,
              let zip = context.recoveryPackageURL, context.ipaURL != nil,
              let bundle = context.targetAppBundle?.fileURL else { return }
        do {
            try capturePackage(zip, bundle: bundle)
            context.recoveryUpdateCaptured = true
        } catch {
            NSLog("[RecoveryBackup] The verified update could not be retained: %@", error.localizedDescription)
        }
    }

    static func capturePackage(_ zip: URL, bundle: URL) throws {
        let selector = NSSelectorFromString("capturePackage:bundleURL:error:")
        guard let bridge = NSClassFromString("LCRecoveryBackup"),
              let method = class_getClassMethod(bridge, selector) else {
            throw NSError(domain: "CombinedRecoveryPackage", code: 7,
                          userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("The host app could not cache the recovery package.", comment: "")])
        }
        typealias Capture = @convention(c) (AnyClass, Selector, NSURL, NSURL, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool
        let capture = unsafeBitCast(method_getImplementation(method), to: Capture.self)
        var error: NSError?
        guard capture(bridge, selector, zip as NSURL, bundle as NSURL, &error) else {
            throw error ?? NSError(domain: "CombinedRecoveryPackage", code: 7,
                                  userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("The host app could not cache the recovery package.", comment: "")])
        }
    }

    static func saveBeforeSelfReplacement(_ context: InstallAppOperationContext) async {
        guard context.targetsRunningStore, !context.shouldUseRunningStoreBundle,
              context.recoveryUpdateCaptured, !context.recoveryUpdateSaved, context.ipaURL != nil,
              let bundle = context.targetAppBundle,
              let info = NSDictionary(contentsOf: bundle.fileURL.appendingPathComponent("Info.plist")),
              let revision = info["LCRecoveryPackageRevision"] as? String, !revision.isEmpty else { return }
        let build = bundle.buildVersion
        guard !build.isEmpty else { return }
        do {
            _ = try await publishAutomatically(build: build, revision: revision)
            context.recoveryUpdateSaved = true
        } catch {
            NSLog("[RecoveryBackup] Automatic backup was not completed: %@", error.localizedDescription)
        }
    }

    static func publishAutomatically(build: String, revision: String) async throws -> Bool {
        let selector = automaticPublishSelector
        guard let bridge = NSClassFromString("LCRecoveryBackup"),
              let method = class_getClassMethod(bridge, selector) else { return false }
        typealias Completion = @convention(block) (Bool, NSError?) -> Void
        typealias Save = @convention(c) (AnyClass, Selector, NSString, NSString, Completion) -> Void
        let save = unsafeBitCast(method_getImplementation(method), to: Save.self)
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, Error>) in
            let completion: Completion = { saved, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: saved) }
            }
            save(bridge, selector, build as NSString, revision as NSString, completion)
        }
    }
}
