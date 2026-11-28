import Foundation
import ObjectiveC

/// The host owns backup files and the user-selected document-provider bookmark.
/// Standalone SideStore has no host bridge and keeps its existing behavior.
enum CombinedRecoveryBackup {
    static func captureVerifiedUpdate(_ context: InstallAppOperationContext) {
        guard context.targetsRunningStore, !context.shouldUseRunningStoreBundle,
              let ipa = context.ipaURL, let bundle = context.targetAppBundle?.fileURL else { return }
        let selector = NSSelectorFromString("captureIPA:bundleURL:error:")
        guard let bridge = NSClassFromString("LCRecoveryBackup"),
              let method = class_getClassMethod(bridge, selector) else { return }
        typealias Capture = @convention(c) (AnyClass, Selector, NSURL, NSURL, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool
        let capture = unsafeBitCast(method_getImplementation(method), to: Capture.self)
        var error: NSError?
        if !capture(bridge, selector, ipa as NSURL, bundle as NSURL, &error) {
            NSLog("[RecoveryBackup] The verified update could not be retained: %@", error?.localizedDescription ?? "Unknown error")
        }
    }

    static func saveBeforeSelfReplacement(_ context: InstallAppOperationContext) async {
        guard context.targetsRunningStore, !context.shouldUseRunningStoreBundle, context.ipaURL != nil else { return }
        let selector = NSSelectorFromString("saveAutomaticallyWithCompletion:")
        guard let bridge = NSClassFromString("LCRecoveryBackup"),
              let method = class_getClassMethod(bridge, selector) else { return }
        typealias Completion = @convention(block) (NSError?) -> Void
        typealias Save = @convention(c) (AnyClass, Selector, Completion) -> Void
        let save = unsafeBitCast(method_getImplementation(method), to: Save.self)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let completion: Completion = { error in
                if let error { NSLog("[RecoveryBackup] Automatic backup was not completed: %@", error.localizedDescription) }
                continuation.resume()
            }
            save(bridge, selector, completion)
        }
    }
}
