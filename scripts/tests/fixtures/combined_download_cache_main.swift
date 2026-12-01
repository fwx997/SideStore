import Foundation
import CryptoKit

enum Fixture {
    static let root = FileManager.default.temporaryDirectory.appendingPathComponent("combined-download-" + UUID().uuidString)
    static let payload = Data("complete verified update ZIP".utf8)
    static let hash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
    static let durable = root.appendingPathComponent("private-cache.zip")
    static let shared = root.appendingPathComponent("icloud/livecontainer/LiveContainer-triple-local.zip")
    static let host = root.appendingPathComponent("LiveContainer.app")
    static let remote = URL(string: "https://example.invalid/LiveContainer-triple-local.zip")!
}

extension Bundle {
    enum Info {
        static let activeBundleURL = Fixture.host
        static let activeBundleIdentifier = "com.kdt.livecontainer.TEST"
    }
}

enum StoreApp { static let altstoreAppID = "com.kdt.livecontainer" }
struct InstalledApp { let bundleIdentifier: String }
func debugLog(_ message: String) {}

final class ALTApplication {
    let fileURL: URL
    let buildVersion = "20261129.97.1"
    init?(fileURL: URL) {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        self.fileURL = fileURL
    }
}

final class AppVersion { var sha256: String? = Fixture.hash }

final class InstallAppOperationContext: @unchecked Sendable {
    var targetsRunningStore = true
    var shouldUseRunningStoreBundle = false
    var appVersion: AppVersion? = AppVersion()
    let temporaryDirectory: URL
    var recoveryPackageURL: URL?
    var ipaURL: URL?
    var targetAppBundle: ALTApplication?
    var recoveryUpdateCaptured = false
    var recoveryUpdateSaved = false
    init() {
        temporaryDirectory = Fixture.root.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
    }
}

enum OperationError: Error {
    case cancelled
    case missingAppBundle(reason: String)
}

final class DownloadHarness: @unchecked Sendable {
    let context = InstallAppOperationContext()
    let temporaryDirectory = Fixture.root.appendingPathComponent("unpack-" + UUID().uuidString)
    let bundleIdentifier = "com.livecontainer.download-fixture"
    var localTransferID: UUID?
    var isCancelled = false
    var requests = 0
    func setProgress(_ value: Int64) {}
    func downloadFile(from url: URL) async throws -> URL {
        requests += 1
        let destination = context.temporaryDirectory.appendingPathComponent("network.tmp")
        try Fixture.payload.write(to: destination)
        return destination
    }
}

extension FileManager {
    func uniqueTemporaryURL() -> URL { Fixture.root.appendingPathComponent(UUID().uuidString, isDirectory: true) }

    func unzipAppBundle(at file: URL, toDirectory directory: URL) throws -> URL {
        precondition(fileExists(atPath: file.path))
        let result = directory.appendingPathComponent("Payload/LiveContainer.app")
        try createDirectory(at: result, withIntermediateDirectories: true)
        let build = "20261129.97.1"
        let hostID = StoreApp.altstoreAppID
        try writeBundle(result, identifier: hostID, extra: ["LCEmbeddedApps": ["SideStore", "SideInstaller"],
                                                           "LCRecoveryPackageRevision": "fixture-1"], build: build)
        try writeBundle(result.appendingPathComponent("Frameworks/SideStoreApp.framework"),
                        identifier: "com.SideStore.SideStore")
        try writeBundle(result.appendingPathComponent("Frameworks/SideInstallerApp.framework"),
                        identifier: "com.frizzlem.sideinstaller")
        for name in ["LiveProcess", "SideInstallerLiveActivity"] {
            try writeBundle(result.appendingPathComponent("PlugIns/\(name).appex"), identifier: "\(hostID).\(name)", build: build)
        }
        return result
    }

    private func writeBundle(_ url: URL, identifier: String, extra: [String: Any] = [:], build: String = "1") throws {
        try createDirectory(at: url, withIntermediateDirectories: true)
        var plist: [String: Any] = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "fixture",
                                    "CFBundleShortVersionString": "1.0", "CFBundleVersion": build]
        plist.merge(extra) { _, value in value }
        let info = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try info.write(to: url.appendingPathComponent("Info.plist"))
        try Fixture.payload.write(to: url.appendingPathComponent("fixture"))
    }
}

@objc(LCRecoveryBackup)
final class HostCache: NSObject {
    nonisolated(unsafe) static var lookups = 0
    nonisolated(unsafe) static var pending = 0
    nonisolated(unsafe) static var lookupError: NSError?
    nonisolated(unsafe) static var cancel: (() -> Void)?
    nonisolated(unsafe) static var extractionFails = false
    nonisolated(unsafe) static var automatic = true
    nonisolated(unsafe) static var publicationFails = false
    nonisolated(unsafe) static var events: [String] = []

    @objc(reusePackageWithSHA256:destination:completion:)
    static func reuse(_ hash: NSString, destination: NSURL, completion: @convention(block) (NSURL?, NSError?) -> Void) {
        lookups += 1
        cancel?()
        if let lookupError { completion(nil, lookupError); return }
        if pending > 0 {
            pending -= 1
            completion(nil, NSError(domain: "LCRecoveryBackup", code: 2))
            return
        }
        let candidate = [Fixture.durable, Fixture.shared].first { FileManager.default.fileExists(atPath: $0.path) }
        guard let candidate else { completion(nil, nil); return }
        do {
            let bytes = try Data(contentsOf: candidate)
            let actual = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            guard actual == hash as String else { completion(nil, nil); return }
            try FileManager.default.copyItem(at: candidate, to: destination as URL)
            completion(destination, nil)
        } catch { completion(nil, error as NSError) }
    }

    @objc(retainDownloadedPackage:SHA256:error:)
    static func retain(_ zip: NSURL, sha256: NSString, error: AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool {
        events.append("retain")
        do {
            precondition(sha256 as String == Fixture.hash)
            let bytes = try Data(contentsOf: zip as URL)
            precondition(bytes == Fixture.payload)
            try bytes.write(to: Fixture.durable, options: .atomic)
            return true
        } catch let problem { error?.pointee = problem as NSError; return false }
    }

    @objc(preparePackage:destination:error:)
    static func prepare(_ zip: NSURL, destination: NSURL, error: AutoreleasingUnsafeMutablePointer<NSError?>?) -> NSURL? {
        events.append("unpack")
        if extractionFails { error?.pointee = NSError(domain: "fixture", code: 7); return nil }
        let output = (destination as URL).appendingPathComponent("App.ipa")
        try! FileManager.default.createDirectory(at: destination as URL, withIntermediateDirectories: true)
        try! Data("inner IPA".utf8).write(to: output)
        return output as NSURL
    }

    @objc(capturePackage:bundleURL:error:)
    static func capture(_ zip: NSURL, bundle: NSURL, error: AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool {
        events.append("capture")
        precondition((try? Data(contentsOf: zip as URL)) == Fixture.payload)
        precondition(FileManager.default.fileExists(atPath: (bundle as URL).path))
        return true
    }

    @objc(publishAutomaticallyForBuild:packageRevision:completion:)
    static func publish(_ build: NSString, revision: NSString, completion: @convention(block) (Bool, NSError?) -> Void) {
        events.append("publish")
        precondition(build == "20261129.97.1" && revision == "fixture-1")
        if publicationFails {
            completion(false, NSError(domain: "MountFailure", code: 7))
        } else if automatic {
            try! Fixture.payload.write(to: Fixture.shared, options: .atomic)
            completion(true, nil)
        } else {
            completion(false, nil)
        }
    }
}

func makeShared() throws {
    try FileManager.default.createDirectory(at: Fixture.shared.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Fixture.payload.write(to: Fixture.shared)
}

@main struct Main {
    static func main() async throws {
        try FileManager.default.createDirectory(at: Fixture.host, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: Fixture.root) }
        let info = try PropertyListSerialization.data(fromPropertyList: ["LCEmbeddedApps": ["SideStore", "SideInstaller"]], format: .xml, options: 0)
        try info.write(to: Fixture.host.appendingPathComponent("Info.plist"))
        let operation = DownloadHarness()
        switch CommandLine.arguments[1] {
        case "shared-hit":
            try makeShared()
            _ = try await operation.downloadIPA(from: Fixture.remote)
            precondition(operation.requests == 0 && HostCache.lookups == 1)
            precondition((try? Data(contentsOf: Fixture.shared)) == Fixture.payload)
            precondition(FileManager.default.fileExists(atPath: operation.context.recoveryPackageURL!.path))
        case "failed-extraction":
            HostCache.extractionFails = true
            do { _ = try await operation.downloadIPA(from: Fixture.remote); preconditionFailure() }
            catch { precondition((error as NSError).code == 7) }
            precondition(HostCache.events == ["retain", "unpack"] && operation.requests == 1)
            precondition((try? Data(contentsOf: Fixture.durable)) == Fixture.payload)
            try FileManager.default.removeItem(at: operation.context.temporaryDirectory)
            HostCache.extractionFails = false
            let retry = DownloadHarness()
            _ = try await retry.downloadIPA(from: Fixture.remote)
            precondition(retry.requests == 0, "A later attempt must reuse the retained download")
        case "cloud-pending":
            try makeShared()
            HostCache.pending = 1
            _ = try await operation.downloadIPA(from: Fixture.remote)
            precondition(operation.requests == 0 && HostCache.lookups == 2)
        case "cloud-error":
            HostCache.lookupError = NSError(domain: "CloudReadFailure", code: 9)
            do { _ = try await operation.downloadIPA(from: Fixture.remote); preconditionFailure() }
            catch { precondition((error as NSError).code == 9) }
            precondition(operation.requests == 0)
        case "miss":
            _ = try await operation.downloadIPA(from: Fixture.remote)
            precondition(operation.requests == 1 && HostCache.events == ["retain", "unpack"])
            precondition(FileManager.default.fileExists(atPath: operation.context.recoveryPackageURL!.path))
            precondition(!FileManager.default.fileExists(atPath: operation.context.temporaryDirectory.appendingPathComponent("network.tmp").path))
        case "old-package":
            try makeShared()
            let previous = Data("previous update ZIP".utf8)
            try previous.write(to: Fixture.shared)
            _ = try await operation.downloadIPA(from: Fixture.remote)
            precondition(operation.requests == 1 && HostCache.lookups == 1)
            precondition((try? Data(contentsOf: Fixture.shared)) == previous, "Reading an old saved package does not delete it")
        case "cancel":
            HostCache.cancel = { operation.isCancelled = true }
            do { _ = try await operation.downloadIPA(from: Fixture.remote); preconditionFailure() }
            catch { precondition(error as? OperationError != nil) }
            precondition(operation.requests == 0)
        case "other-routes":
            operation.context.targetsRunningStore = false
            _ = try await operation.downloadIPA(from: Fixture.remote)
            precondition(operation.requests == 1 && HostCache.lookups == 0 && HostCache.events.isEmpty)
            let local = DownloadHarness()
            local.context.targetsRunningStore = false
            try makeShared()
            _ = try await local.downloadIPA(from: Fixture.shared)
            precondition(local.requests == 0 && HostCache.lookups == 0)
            precondition(FileManager.default.fileExists(atPath: Fixture.shared.path))
        case "download-only-save", "download-only-cache", "download-only-save-failure", "download-only-invalid-build":
            try await checkDownloadOnly(CommandLine.arguments[1])
        default: preconditionFailure("Unknown scenario")
        }
        print("Passed \(CommandLine.arguments[1]) without live network requests")
    }

    private static func checkDownloadOnly(_ scenario: String) async throws {
        try makeShared()
        let previous = Data("previous mounted ZIP".utf8)
        try previous.write(to: Fixture.shared)
        try Fixture.payload.write(to: Fixture.durable)
        HostCache.automatic = scenario != "download-only-cache"
        HostCache.publicationFails = scenario == "download-only-save-failure"
        let wrongBuild = scenario == "download-only-invalid-build"
        let update = CombinedRecoveryBackup.Update(url: Fixture.remote, sha256: Fixture.hash,
                                                   version: "1.0", build: wrongBuild ? "20261129.98" : "20261129.97.1")
        let allowUpdate = CombinedRecoveryBackup.isAvailable(for: InstalledApp(bundleIdentifier: StoreApp.altstoreAppID))
        precondition(allowUpdate && !CombinedRecoveryBackup.isAvailable(for: InstalledApp(bundleIdentifier: "other.app")))
        do {
            let result = try await CombinedRecoveryBackup.downloadUpdate(
                update, bundleIdentifier: StoreApp.altstoreAppID, progress: Progress(totalUnitCount: 100)
            )
            switch (scenario, result) {
            case ("download-only-save", .saved), ("download-only-cache", .cached), ("download-only-save-failure", .saveFailed):
                precondition(HostCache.events == ["retain", "unpack", "capture", "publish"])
            default: preconditionFailure("Unexpected result \(result)")
            }
        } catch {
            precondition(wrongBuild && (error as NSError).code == 6)
            precondition(HostCache.events == ["retain", "unpack"])
        }
        precondition(HostCache.lookups == 1)
        let expected = scenario == "download-only-save" ? Fixture.payload : previous
        precondition((try? Data(contentsOf: Fixture.shared)) == expected)
        precondition((try? Data(contentsOf: Fixture.durable)) == Fixture.payload)
        precondition(DownloadTransferStatusStore.shared.text(for: StoreApp.altstoreAppID) == nil)
    }
}
