import Foundation
import ObjectiveC

/// The host owns backup files and the user-selected document-provider bookmark.
/// Standalone SideStore has no host bridge and keeps its existing behavior.
enum CombinedRecoveryBackup {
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
              context.recoveryUpdateCaptured, context.ipaURL != nil,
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
                continuation.resume()
            }
            save(bridge, selector, build as NSString, revision as NSString, completion)
        }
    }
}
