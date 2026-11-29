import Foundation
import ObjectiveC

/// The host owns backup files and the user-selected document-provider bookmark.
/// Standalone SideStore has no host bridge and keeps its existing behavior.
enum CombinedRecoveryBackup {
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
        let selector = NSSelectorFromString("capturePackage:bundleURL:error:")
        guard let bridge = NSClassFromString("LCRecoveryBackup"),
              let method = class_getClassMethod(bridge, selector) else { return }
        typealias Capture = @convention(c) (AnyClass, Selector, NSURL, NSURL, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool
        let capture = unsafeBitCast(method_getImplementation(method), to: Capture.self)
        var error: NSError?
        context.recoveryUpdateCaptured = capture(bridge, selector, zip as NSURL, bundle as NSURL, &error)
        if !context.recoveryUpdateCaptured {
            NSLog("[RecoveryBackup] The verified update could not be retained: %@", error?.localizedDescription ?? "Unknown error")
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
        let selector = NSSelectorFromString("saveAutomaticallyForBuild:packageRevision:completion:")
        guard let bridge = NSClassFromString("LCRecoveryBackup"),
              let method = class_getClassMethod(bridge, selector) else { return }
        typealias Completion = @convention(block) (NSError?) -> Void
        typealias Save = @convention(c) (AnyClass, Selector, NSString, NSString, Completion) -> Void
        let save = unsafeBitCast(method_getImplementation(method), to: Save.self)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let completion: Completion = { error in
                if let error { NSLog("[RecoveryBackup] Automatic backup was not completed: %@", error.localizedDescription) }
                else { context.recoveryUpdateSaved = true }
                continuation.resume()
            }
            save(bridge, selector, build as NSString, revision as NSString, completion)
        }
    }
}
