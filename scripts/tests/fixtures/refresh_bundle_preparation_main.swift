import Foundation
import CoreFoundation

enum FixtureError: Error { case expiredSession, stopAfterInspection, unexpectedStep, expectation(String) }
enum OperationError: Error {
    case invalidParameters(String), missingAppBundle(reason: String), invalidApp(reason: String)
}
enum PermissionReviewMode { case all, added, none }
enum AlternateIconMode { case preserve }
typealias ALTEntitlement = String
typealias CertificateStatus = Int
protocol OperationLogging {}
func debugLog(_ message: String) {}
func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else {
        FileHandle.standardError.write(Data(("Regression failed: " + message + "\n").utf8))
        throw FixtureError.expectation(message)
    }
}

enum Probe {
    static var root = URL(fileURLWithPath: "/unused")
    static var host = URL(fileURLWithPath: "/unused/LiveContainer.app")
    static let hostID = "com.kdt.livecontainer.TEAM123456"
    static var context: InstallAppOperationContext?
    static var installed: InstalledApp!
    static var downloaded: URL?
    static var steps: [PipelineStep] = []
    static var profileBundles: [URL] = []
    static var injectedProfiles = 0
    static var downloadCalls = 0
    static var expiredSession = false
    static var verifiedForResign = false
}

extension Bundle {
    enum Info {
        static var activeBundleURL: URL { Probe.host.appendingPathComponent("Frameworks/SideStoreApp.framework") }
        static var activeBundleIdentifier: String { Probe.hostID }
    }
}
enum StoreApp { static let altstoreAppID = "com.kdt.livecontainer" }
extension UserDefaults {
    var permissionCheckingDisabled: Bool { false }
    var isLegacyDeactivationSupported: Bool { false }
}

protocol AppProtocol: Sendable {
    var name: String { get }
    var bundleIdentifier: String { get }
    var fileURL: URL { get }
}
struct FixtureBundle { let bundleURL: URL }
struct ALTApplication: AppProtocol, @unchecked Sendable {
    let fileURL: URL
    let bundleIdentifier: String
    let name: String
    let bundle: FixtureBundle
    let infoPlist: [String: Any]
    var entitlements: [String: any Sendable] { [:] }
    var appExtensions: [ALTApplication] {
        let children = (try? FileManager.default.contentsOfDirectory(at: fileURL.appendingPathComponent("PlugIns"),
                         includingPropertiesForKeys: nil)) ?? []
        return children.filter { $0.pathExtension == "appex" }.compactMap { ALTApplication(fileURL: $0) }
    }
    init?(fileURL: URL) {
        guard let data = try? Data(contentsOf: fileURL.appendingPathComponent("Info.plist")),
              let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let identifier = values["CFBundleIdentifier"] as? String else { return nil }
        self.fileURL = fileURL
        self.bundleIdentifier = identifier
        self.name = values["CFBundleDisplayName"] as? String ?? fileURL.lastPathComponent
        self.bundle = FixtureBundle(bundleURL: fileURL)
        self.infoPlist = values
    }
}
final class InstalledApp: AppProtocol, @unchecked Sendable {
    let bundleIdentifier: String
    var resignedBundleIdentifier: String
    let fileURL: URL
    let name = "Fixture App"
    let objectID = 1
    var appBundleFingerprint: String?
    var customBundleIdentifier: String?
    var storeApp: AppProtocol?
    var useMainProfile = false
    var customEntitlements: [String: any Sendable]?
    var appExtensions: [InstalledApp] = []
    var certificateStatus = 0
    init(_ identifier: String, resigned: String, cache: URL) {
        bundleIdentifier = identifier; resignedBundleIdentifier = resigned; fileURL = cache
    }
    func update(provisioningProfiles: [String: ALTProvisioningProfile]) throws {
        try expect(!provisioningProfiles.isEmpty, "Refresh did not receive provisioning profiles")
    }
}
enum AppOperation {
    case install(AppProtocol, String?), update(AppProtocol, String?), reinstall(AppProtocol, String?)
    case resign(InstalledApp, AlternateIconMode), refresh(InstalledApp), activate(InstalledApp), deactivate(InstalledApp)
    case backup(InstalledApp), restore(InstalledApp), removeApp(InstalledApp), removeDeactivatedApp(InstalledApp), deleteApp(InstalledApp)
    var app: AppProtocol {
        switch self {
        case .install(let app, _), .update(let app, _), .reinstall(let app, _): return app
        case .resign(let app, _), .refresh(let app), .activate(let app), .deactivate(let app), .backup(let app),
             .restore(let app), .removeApp(let app), .removeDeactivatedApp(let app), .deleteApp(let app): return app
        }
    }
    var bundleIdentifier: String { app.bundleIdentifier }
}

final class NSManagedObjectContext: @unchecked Sendable {
    func perform<T>(_ work: () throws -> T) async rethrows -> T { try work() }
    func object(with identifier: Int) -> Any { Probe.installed! }
}
struct ALTCertificate {}
struct ActiveCertificate { let certificate = ALTCertificate() }
final class CertificateManager {
    static let shared = CertificateManager()
    let activeCertificate: ActiveCertificate? = ActiveCertificate()
}
struct ALTTeam { let identifier = "TEAM123456" }
struct ALTProvisioningProfile: Sendable {
    let bundleIdentifier: String
    let name = "Fixture Profile"
    let uuid = "fixture"
    let expirationDate = Date(timeIntervalSince1970: 1000)
    let data = Data([1, 2, 3])
    let entitlements: [String: any Sendable] = [:]
}
final class AuthManager {
    static let shared = AuthManager()
    func getAuthenticatedTeam() async throws -> ALTTeam { ALTTeam() }
}
struct PendingProfileBatch {
    let bundleID: String
    let profiles: [String: ALTProvisioningProfile]
    let app: InstalledApp
    let certStatus: CertificateStatus?
}
final class SharedPipelineContext {
    func addPendingProfileBatch(_ batch: PendingProfileBatch) { fatalError("Unexpected cellular batch") }
}
struct PipelineExecutionHandler {}
final class RefreshGroup {
    let dbContext = NSManagedObjectContext()
    let sharedContext = SharedPipelineContext()
    var isCellularRefreshGroup = false
    var beginInstallationHandler: ((InstalledApp) -> Void)?
}
final class InstallAppOperationContext: @unchecked Sendable {
    let bundleIdentifier: String
    let dbBackgroundContext: NSManagedObjectContext
    let sharedContext: SharedPipelineContext
    var customBundleIdentifier: String?
    var appBundleFingerprint: String?
    var targetAppBundle: ALTApplication?
    var resignedAppBundle: ALTApplication?
    var installedApp: InstalledApp?
    var provisioningProfiles: [String: ALTProvisioningProfile]?
    var overrideProvisioningProfile: ALTProvisioningProfile?
    var useMainProfile = false
    var isCellularRefreshGroup = false
    var groupOperationsCount = 1
    var isStoreUpdate = false
    var usesRunningStoreBundle = false
    var targetCertStatus: CertificateStatus? = 1
    var alternateIconMode = AlternateIconMode.preserve
    var beginInstallationHandler: ((InstalledApp) -> Void)?
    var error: Error?
    var targetBundleIdentifier: String { customBundleIdentifier ?? bundleIdentifier }
    // CONTEXT_PROPERTIES
    lazy var temporaryDirectory: URL = {
        let directory = Probe.root.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()
    init(pipelineSteps: [PipelineExecutionStep], bundleIdentifier: String, dbBackgroundContext: NSManagedObjectContext,
         sharedContext: SharedPipelineContext, handler: PipelineExecutionHandler,
         additionalEntitlements: [ALTEntitlement: any Sendable], activeSigningCertificate: ALTCertificate?) {
        self.bundleIdentifier = bundleIdentifier
        self.dbBackgroundContext = dbBackgroundContext
        self.sharedContext = sharedContext
        Probe.context = self
    }
}
final class ProgressStore { func progress(for operation: AppOperation) -> Progress? { nil } }
final class PipelineRunner {
    let defaultEntitlements: [ALTEntitlement: any Sendable] = [:]
    let progress = ProgressStore()
    // RUNNER_METHODS
}
final class CellularRefreshManager {
    static let shared = CellularRefreshManager()
    func withRestorationScope<T>(_ work: () async throws -> T) async rethrows -> T { try await work() }
    func turnOffDataIfNeeded() async throws {}
    func turnOnDataIfNeeded() async throws {}
}
enum CombinedRecoveryBackup {
    static func captureVerifiedUpdate(_ context: InstallAppOperationContext) {}
    static func saveBeforeSelfReplacement(_ context: InstallAppOperationContext) async {}
}
enum OperationEntitlements {
    static func validateRefreshMemoryGrant(claimed: [String: any Sendable], profile: [String: any Sendable], bundleIdentifier: String) throws {}
}
func installProvisioningProfiles(_ data: Data) async throws { Probe.injectedProfiles += 1 }

class BasePipelineOperation<Context, Output>: OperationLogging {
    let context: Context
    let progress = Progress(totalUnitCount: 100)
    init(context: Context) throws { self.context = context }
    func execute(parentProgress: Progress? = nil) async throws -> Output { fatalError("Unimplemented fixture operation") }
    func executePreconditionCheck(parentProgress: Progress?) async throws { try Task.checkCancellation() }
    func setProgress(_ count: Int64) { progress.completedUnitCount = count }
    func debugLog(_ message: String) {}
    func verboseLog(_ message: String) {}
}
final class FetchProvisioningProfilesOperation: BasePipelineOperation<InstallAppOperationContext, [String: ALTProvisioningProfile]>, @unchecked Sendable {
    // FETCH_EXECUTE
    func provisionAndFetchProfile(for app: ALTApplication, parentAppBundle: ALTApplication?, team: ALTTeam) async throws -> ALTProvisioningProfile {
        Probe.profileBundles.append(app.fileURL)
        return ALTProvisioningProfile(bundleIdentifier: Probe.installed.resignedBundleIdentifier)
    }
}
final class CacheResignedMetadataOperation: BasePipelineOperation<InstallAppOperationContext, Void> {
    // CACHE_EXECUTE
    func cacheProvisioningProfiles(for app: InstalledApp) throws { fatalError("Refresh must not rewrite cached profiles") }
    func cacheInfoPlist(for app: InstalledApp, targetAppBundle: ALTApplication) throws { fatalError("Refresh must not rewrite bundle metadata") }
    func cacheEntitlements(for app: InstalledApp, targetAppBundle: ALTApplication, pendingRequests: [String: String]) throws { fatalError("Refresh must not rewrite entitlements") }
}
extension InstallAppOperationContext { var pendingMemoryCapabilityRequests: [String: String] { [:] } }
extension String { var isAltStoreAppID: Bool { hasPrefix(StoreApp.altstoreAppID) } }
class NoOpOperation: BasePipelineOperation<InstallAppOperationContext, Void> {
    override func execute(parentProgress: Progress? = nil) async throws {}
}
typealias UpdateAppCertificateOperation = NoOpOperation
typealias CacheAppOperation = NoOpOperation
typealias ChangeAppIconOperation = NoOpOperation
typealias PrepareAppExtensionBundleIDsOperation = NoOpOperation
typealias EmbedSigningCertOperation = NoOpOperation
final class VerifyAppOperation: NoOpOperation {
    init(permissionsMode: PermissionReviewMode, context: InstallAppOperationContext) throws { try super.init(context: context) }
}
final class VerifyCertificateOperation: NoOpOperation {
    init(context: InstallAppOperationContext, willResign: Bool) throws {
        Probe.verifiedForResign = willResign
        try super.init(context: context)
    }
    override func execute(parentProgress: Progress? = nil) async throws {
        if Probe.expiredSession { throw FixtureError.expiredSession }
    }
}
final class DownloadAppOperation: BasePipelineOperation<InstallAppOperationContext, ALTApplication> {
    let destination: URL
    init(app: AppProtocol, destinationURL: URL, context: InstallAppOperationContext) throws {
        destination = destinationURL
        try super.init(context: context)
    }
    override func execute(parentProgress: Progress? = nil) async throws -> ALTApplication {
        Probe.downloadCalls += 1
        try FileManager.default.copyItem(at: Probe.downloaded!, to: destination)
        return ALTApplication(fileURL: destination)!
    }
}
final class UserCustomizationOperation: NoOpOperation {
    override func execute(parentProgress: Progress? = nil) async throws { throw FixtureError.stopAfterInspection }
}
final class RemoveAppExtensionsOperation: BasePipelineOperation<InstallAppOperationContext, ALTApplication> {
    init(context: InstallAppOperationContext, localAppExtensions: [ALTApplication]?) throws { try super.init(context: context) }
    override func execute(parentProgress: Progress? = nil) async throws -> ALTApplication { context.targetAppBundle! }
}
final class PatchInfoPlistOperation: NoOpOperation {
    override func execute(parentProgress: Progress? = nil) async throws {
        try Data("staged-only".utf8).write(to: context.targetAppBundle!.fileURL.appendingPathComponent("patched"))
    }
}
final class ResignAppOperation: BasePipelineOperation<InstallAppOperationContext, ALTApplication> {
    override func execute(parentProgress: Progress? = nil) async throws -> ALTApplication {
        try Data("signed-staged-copy".utf8).write(to: context.targetAppBundle!.fileURL.appendingPathComponent("Executable"))
        throw FixtureError.stopAfterInspection
    }
}
final class PipelineExecutor {
    static let shared = PipelineExecutor()
    // EXECUTOR_METHODS
    func logOperationResult(result: Any?, loggerType: any OperationLogging.Type, operation: PipelineStep) {}
}

func writePlist(_ values: [String: Any], to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: url)
}
@discardableResult
func makeBundle(_ url: URL, id: String, marker: String = "original", combined: Bool = false) throws -> URL {
    var info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleExecutable": "Executable",
                            "CFBundleVersion": "42", "CFBundleShortVersionString": "3.9", "fixtureMarker": marker]
    if combined { info["LCEmbeddedApps"] = ["SideStore", "SideInstaller"] }
    try writePlist(info, to: url.appendingPathComponent("Info.plist"))
    try Data(marker.utf8).write(to: url.appendingPathComponent("Executable"))
    return url
}
func makeHost() throws {
    try makeBundle(Probe.host, id: Probe.hostID, combined: true)
    try makeBundle(Probe.host.appendingPathComponent("Frameworks/SideStoreApp.framework"), id: "com.SideStore.SideStore")
    try makeBundle(Probe.host.appendingPathComponent("Frameworks/SideInstallerApp.framework"), id: "com.frizzlem.sideinstaller")
    for name in ["LiveProcess", "SideInstallerLiveActivity"] {
        try makeBundle(Probe.host.appendingPathComponent("PlugIns/\(name).appex"), id: Probe.hostID + "." + name)
    }
}
struct StoredFile: Equatable { let data: Data; let modified: Date? }
func snapshot(_ directory: URL) throws -> [String: StoredFile] {
    let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey])!
    var result: [String: StoredFile] = [:]
    for case let url as URL in files {
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        result[url.path] = StoredFile(data: try Data(contentsOf: url), modified: attributes[.modificationDate] as? Date)
    }
    return result
}
func setup(_ scenario: String) throws -> AppOperation {
    let cache = Probe.root.appendingPathComponent("cache/App.app")
    let isOther = scenario.hasPrefix("other-")
    let base = isOther ? "example.other" : StoreApp.altstoreAppID
    let app = InstalledApp(base, resigned: isOther ? "example.other.TEAM123456" : Probe.hostID, cache: cache)
    app.useMainProfile = !isOther
    Probe.installed = app
    switch scenario {
    case "host-corrupt", "other-corrupt":
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data("corrupt plist".utf8).write(to: cache.appendingPathComponent("Info.plist"))
    case "host-stale", "other-wrong-cache": try makeBundle(cache, id: "example.wrong")
    case "other-valid": try makeBundle(cache, id: base)
    case "host-wrong-record": app.resignedBundleIdentifier = "com.kdt.livecontainer.OTHERTEAM"
    case "other-impersonates-host": app.customBundleIdentifier = StoreApp.altstoreAppID
    case "host-incomplete": try FileManager.default.removeItem(at: Probe.host.appendingPathComponent("Frameworks/SideInstallerApp.framework/Executable"))
    case "session-expired": Probe.expiredSession = true
    case "resign": return .resign(app, .preserve)
    case "update", "import":
        let downloaded = try makeBundle(Probe.root.appendingPathComponent("incoming/LiveContainer.app"), id: base, marker: "new-update")
        Probe.downloaded = downloaded
        return scenario == "update" ? .update(app, nil) : .install(ALTApplication(fileURL: downloaded)!, nil)
    default: break
    }
    return .refresh(app)
}
func verifySuccess(_ scenario: String) throws {
    try expect(["host-missing", "host-corrupt", "host-stale", "other-valid"].contains(scenario), "An invalid or unfinished pipeline unexpectedly succeeded")
    let context = Probe.context!
    try expect(Probe.steps == [.updateAppCertificate, .verifyCertificate, .fetchProvisioningProfiles, .cacheResignedMetadata, .refreshApp], "Production refresh order changed")
    try expect(!Probe.verifiedForResign, "Refresh unexpectedly became full signing")
    try expect(!context.usesRunningStoreBundle && !context.shouldUseRunningStoreBundle, "Refresh enabled mutable running-bundle staging")
    try expect(context.resignedAppBundle == nil && Probe.downloadCalls == 0, "Refresh downloaded or signed an IPA")
    try expect(Probe.injectedProfiles == 1, "Refresh did not inject exactly one profile")
    let expected = scenario == "other-valid" ? Probe.installed.fileURL : Probe.host
    let paths = Probe.profileBundles.map { $0.standardizedFileURL.path }
    try expect(paths == [expected.standardizedFileURL.path], "Profiles were fetched from the wrong bundle: \(paths), expected \(expected.path)")
}
func verifyFailure(_ error: Error, scenario: String) throws {
    if scenario == "session-expired" {
        guard case FixtureError.expiredSession = error else { throw error }
        try expect(Probe.steps == [.updateAppCertificate, .verifyCertificate], "Session expiry was hidden by a later profile error")
        try expect(Probe.profileBundles.isEmpty && Probe.injectedProfiles == 0, "Work continued after session expiry")
        return
    }
    if ["resign", "update", "import"].contains(scenario) {
        guard case FixtureError.stopAfterInspection = error else { throw error }
        let context = Probe.context!
        let staged = context.targetAppBundle!.fileURL
        try expect(staged.standardizedFileURL.path != Probe.host.standardizedFileURL.path, "A mutating pipeline selected the running host directly")
        if scenario == "resign" {
            try expect(context.usesRunningStoreBundle && context.shouldUseRunningStoreBundle, "Resign did not stage the running host")
            let contents = try Data(contentsOf: staged.appendingPathComponent("Executable"))
            try expect(contents == Data("signed-staged-copy".utf8), "The staged signer did not run")
            try expect(Probe.profileBundles.map { $0.standardizedFileURL.path } == [staged.standardizedFileURL.path], "Resign fetched profiles from an unstaged bundle")
        } else {
            try expect(!context.shouldUseRunningStoreBundle && Probe.downloadCalls == 1, "Update/import reused the running host")
            try expect(context.targetAppBundle!.infoPlist["fixtureMarker"] as? String == "new-update", "Update/import lost its selected bundle")
        }
        return
    }
    let rejected = ["host-incomplete", "host-wrong-record", "other-impersonates-host", "other-missing", "other-corrupt", "other-wrong-cache"]
    guard rejected.contains(scenario) else { throw error }
    try expect(Probe.steps.isEmpty && Probe.profileBundles.isEmpty && Probe.injectedProfiles == 0, "Invalid input reached Apple/device work")
    if ["other-missing", "other-corrupt"].contains(scenario) {
        guard case OperationError.missingAppBundle(let reason) = error else { throw error }
        try expect(reason.contains("re-sign or reinstall") && !reason.contains(Probe.root.path), "Missing-cache guidance is not actionable")
    }
}

@main struct RefreshBundleRegression {
    static func main() async throws {
        let scenario = CommandLine.arguments[1]
        Probe.root = FileManager.default.temporaryDirectory.appendingPathComponent("refresh-bundle-" + UUID().uuidString)
        Probe.host = Probe.root.appendingPathComponent("LiveContainer.app")
        defer { try? FileManager.default.removeItem(at: Probe.root) }
        try makeHost()
        let operation = try setup(scenario)
        let before = try snapshot(Probe.host)
        do {
            _ = try await PipelineRunner().performPipeline(for: operation, handler: PipelineExecutionHandler(), group: RefreshGroup())
            try verifySuccess(scenario)
        } catch {
            try verifyFailure(error, scenario: scenario)
        }
        let after = try snapshot(Probe.host)
        try expect(after == before, "The installed host files or timestamps changed")
        print("Refresh bundle pipeline passed: " + scenario)
    }
}
