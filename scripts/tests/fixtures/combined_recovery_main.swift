import Foundation

final class TestBundle {
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent("recovery-bridge-" + UUID().uuidString)
    let fileURL = TestBundle.directory.appendingPathComponent("Payload/LiveContainer.app")
    let buildVersion: String = "20261128.84"
}

final class InstallAppOperationContext: @unchecked Sendable {
    var targetsRunningStore = true
    var shouldUseRunningStoreBundle = false
    var recoveryUpdateCaptured = false
    var recoveryUpdateSaved = false
    var recoveryPackageURL: URL? = URL(fileURLWithPath: "/verified/Complete.zip")
    var ipaURL: URL? = URL(fileURLWithPath: "/verified/App.ipa")
    var targetAppBundle: TestBundle? = TestBundle()
}

@objc(LCRecoveryBackup)
final class FakeHostRecovery: NSObject {
    nonisolated(unsafe) static var captures = 0
    nonisolated(unsafe) static var saves = 0
    nonisolated(unsafe) static var fail = false
    nonisolated(unsafe) static var reusable: NSURL?
    nonisolated(unsafe) static var lookupError: NSError?
    nonisolated(unsafe) static var retained = 0

    @objc(reusePackageWithSHA256:destination:completion:)
    static func reuse(_ sha256: NSString, destination: NSURL, completion: @convention(block) (NSURL?, NSError?) -> Void) {
        precondition(sha256 == String(repeating: "a", count: 64) as NSString)
        completion(reusable, lookupError)
    }

    @objc(retainDownloadedPackage:SHA256:error:)
    static func retain(_ zip: NSURL, sha256: NSString, error: AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool {
        precondition(zip.path == "/verified/Complete.zip")
        precondition(sha256 == String(repeating: "a", count: 64) as NSString)
        retained += 1
        if fail { error?.pointee = NSError(domain: "fixture", code: 4) }
        return !fail
    }

    @objc(preparePackage:destination:error:)
    static func prepare(_ zip: NSURL, destination: NSURL, error: AutoreleasingUnsafeMutablePointer<NSError?>?) -> NSURL? {
        precondition(zip.path == "/verified/Complete.zip")
        if fail { error?.pointee = NSError(domain: "fixture", code: 3); return nil }
        return destination.appendingPathComponent("App.ipa")! as NSURL
    }

    @objc(capturePackage:bundleURL:error:)
    static func capture(_ zip: NSURL, bundle: NSURL, error: AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool {
        precondition(zip.path == "/verified/Complete.zip")
        precondition(bundle.path == TestBundle().fileURL.path)
        captures += 1
        if fail { error?.pointee = NSError(domain: "fixture", code: 1) }
        return !fail
    }

    @objc(publishAutomaticallyForBuild:packageRevision:completion:)
    static func save(_ build: NSString, packageRevision: NSString, completion: @convention(block) (Bool, NSError?) -> Void) {
        precondition(build == "20261128.84")
        precondition(packageRevision == "fixture-current-package")
        saves += 1
        completion(!fail, fail ? NSError(domain: "fixture", code: 2) : nil)
    }
}

@main struct Main {
    static func main() async {
        try! FileManager.default.createDirectory(at: TestBundle().fileURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: TestBundle.directory) }
        let info = TestBundle().fileURL.appendingPathComponent("Info.plist")
        try! PropertyListSerialization.data(fromPropertyList: ["LCRecoveryPackageRevision": "fixture-current-package"],
            format: .xml, options: 0).write(to: info)
        let context = InstallAppOperationContext()
        let expectedHash = String(repeating: "a", count: 64)
        let missing = try! await CombinedRecoveryBackup.reusablePackage(sha256: expectedHash, destination: URL(fileURLWithPath: "/verified/copy.zip"))
        precondition(missing == nil)
        FakeHostRecovery.reusable = context.recoveryPackageURL! as NSURL
        let saved = try! await CombinedRecoveryBackup.reusablePackage(sha256: expectedHash, destination: URL(fileURLWithPath: "/verified/copy.zip"))
        precondition(saved == context.recoveryPackageURL)
        FakeHostRecovery.lookupError = NSError(domain: "LCRecoveryBackup", code: 2)
        do {
            _ = try await CombinedRecoveryBackup.reusablePackage(sha256: expectedHash, destination: URL(fileURLWithPath: "/verified/copy.zip"))
            preconditionFailure("An iCloud wait cannot become a cache miss")
        } catch { precondition(CombinedRecoveryBackup.isWaitingForSharedPackage(error)) }
        FakeHostRecovery.lookupError = nil
        try! CombinedRecoveryBackup.retainDownload(context.recoveryPackageURL!, sha256: expectedHash)
        precondition(FakeHostRecovery.retained == 1)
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
        await CombinedRecoveryBackup.saveBeforeSelfReplacement(context)
        precondition(FakeHostRecovery.saves == 1, "The same operation cannot rewrite the shared ZIP twice")
        context.recoveryUpdateSaved = false
        try! PropertyListSerialization.data(fromPropertyList: [:], format: .xml, options: 0).write(to: info)
        await CombinedRecoveryBackup.saveBeforeSelfReplacement(context)
        precondition(FakeHostRecovery.saves == 1, "Missing package identity cannot save an unrelated same-build cache")
        try! PropertyListSerialization.data(fromPropertyList: ["LCRecoveryPackageRevision": "fixture-current-package"],
            format: .xml, options: 0).write(to: info)
        FakeHostRecovery.fail = true
        do {
            try CombinedRecoveryBackup.retainDownload(context.recoveryPackageURL!, sha256: expectedHash)
            preconditionFailure("Failed persistence must be reported before unpacking")
        } catch { precondition((error as NSError).code == 4) }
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
