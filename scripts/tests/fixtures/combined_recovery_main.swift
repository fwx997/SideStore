import Foundation

final class TestBundle {
    let fileURL = URL(fileURLWithPath: "/verified/Payload/LiveContainer.app")
    let buildVersion: String? = "20261128.84"
}

final class InstallAppOperationContext: @unchecked Sendable {
    var targetsRunningStore = true
    var shouldUseRunningStoreBundle = false
    var recoveryUpdateCaptured = false
    var recoveryPackageURL: URL? = URL(fileURLWithPath: "/verified/Complete.zip")
    var ipaURL: URL? = URL(fileURLWithPath: "/verified/App.ipa")
    var targetAppBundle: TestBundle? = TestBundle()
}

@objc(LCRecoveryBackup)
final class FakeHostRecovery: NSObject {
    nonisolated(unsafe) static var captures = 0
    nonisolated(unsafe) static var saves = 0
    nonisolated(unsafe) static var fail = false

    @objc(preparePackage:destination:error:)
    static func prepare(_ zip: NSURL, destination: NSURL, error: AutoreleasingUnsafeMutablePointer<NSError?>?) -> NSURL? {
        precondition(zip.path == "/verified/Complete.zip")
        if fail { error?.pointee = NSError(domain: "fixture", code: 3); return nil }
        return destination.appendingPathComponent("App.ipa")! as NSURL
    }

    @objc(capturePackage:bundleURL:error:)
    static func capture(_ zip: NSURL, bundle: NSURL, error: AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool {
        precondition(zip.path == "/verified/Complete.zip")
        precondition(bundle.path == "/verified/Payload/LiveContainer.app")
        captures += 1
        if fail { error?.pointee = NSError(domain: "fixture", code: 1) }
        return !fail
    }

    @objc(saveAutomaticallyForBuild:completion:)
    static func save(_ build: NSString, completion: @convention(block) (NSError?) -> Void) {
        precondition(build == "20261128.84")
        saves += 1
        completion(fail ? NSError(domain: "fixture", code: 2) : nil)
    }
}

@main struct Main {
    static func main() async {
        let context = InstallAppOperationContext()
        let output = try! CombinedRecoveryBackup.preparePackage(context.recoveryPackageURL!, destination: URL(fileURLWithPath: "/verified"))
        precondition(output.path == "/verified/App.ipa")
        context.targetsRunningStore = false
        CombinedRecoveryBackup.captureVerifiedUpdate(context)
        await CombinedRecoveryBackup.saveBeforeSelfReplacement(context)
        context.targetsRunningStore = true
        context.shouldUseRunningStoreBundle = true
        CombinedRecoveryBackup.captureVerifiedUpdate(context)
        await CombinedRecoveryBackup.saveBeforeSelfReplacement(context)
        context.shouldUseRunningStoreBundle = false
        context.ipaURL = nil
        CombinedRecoveryBackup.captureVerifiedUpdate(context)
        await CombinedRecoveryBackup.saveBeforeSelfReplacement(context)
        precondition(FakeHostRecovery.captures == 0 && FakeHostRecovery.saves == 0)
        context.ipaURL = URL(fileURLWithPath: "/verified/App.ipa")
        context.recoveryPackageURL = nil
        CombinedRecoveryBackup.captureVerifiedUpdate(context)
        await CombinedRecoveryBackup.saveBeforeSelfReplacement(context)
        precondition(FakeHostRecovery.captures == 0 && FakeHostRecovery.saves == 0)
        context.recoveryPackageURL = URL(fileURLWithPath: "/verified/Complete.zip")
        CombinedRecoveryBackup.captureVerifiedUpdate(context)
        await CombinedRecoveryBackup.saveBeforeSelfReplacement(context)
        precondition(FakeHostRecovery.captures == 1 && FakeHostRecovery.saves == 1)
        FakeHostRecovery.fail = true
        do {
            _ = try CombinedRecoveryBackup.preparePackage(context.recoveryPackageURL!, destination: URL(fileURLWithPath: "/verified"))
            preconditionFailure("Invalid ZIP must not reach the installer")
        } catch { precondition((error as NSError).code == 3) }
        CombinedRecoveryBackup.captureVerifiedUpdate(context)
        await CombinedRecoveryBackup.saveBeforeSelfReplacement(context)
        precondition(FakeHostRecovery.captures == 2 && FakeHostRecovery.saves == 1)
        precondition(!context.recoveryUpdateCaptured)
        print("Only self updates call the bridge; backup failures do not abort installation.")
    }
}
