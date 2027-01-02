import AnisetteKit
import Foundation
import SideSign

func debugLog(_ message: String) {}

extension FileManager {
    var altstoreSharedDirectory: URL? { nil }
    var applicationSupportDirectory: URL { URL(fileURLWithPath: "/unused-fixture-directory") }
}

extension UserDefaults {
    var menuAnisetteList: String { "" }
}

enum AppConstants {
    enum Anisette {
        static let defaultClientInfo = Constants.Anisette.defaultClientInfo.replacingOccurrences(of: "<macOS;", with: "<Mac OS X;")
        static let defaultUserAgent = "fixture-user-agent"
        static let hiddenBaseDirectoryName = "anisette"
        static let appSupportSubdirectory = "fixture"
        static let defaultODAMetadataURL = URL(string: "https://example.test/oda.json")!
    }
}

enum AnisetteServersManager {
    static let defaultSource = "https://example.test/servers.json"
}

final class AnisetteConfigManager: @unchecked Sendable {
    static let shared = AnisetteConfigManager()
    let identifier = UUID()
    var anisetteAdiBlob: String?
    func prepareRegistration(local: Bool, ignoreStored: Bool = false) async -> (UUID, AnisetteRequestHeaders, Registration) {
        precondition(local && !ignoreStored)
        let blob = anisetteAdiBlob.flatMap { Data(base64Encoded: $0) }
        return (identifier, AnisetteRequestHeaders(), Registration(blob: blob))
    }

    struct Registration: Sendable {
        let blob: Data?

        func accept(_ data: Data) async {
            AnisetteConfigManager.shared.anisetteAdiBlob = data.base64EncodedString()
        }
    }
}

struct HeaderConfig {
    var clientInfo: String
    var userAgent = ""
    var customLocalUserID: String?
    var customDeviceID: String?
    var customLocale: String?
    var customTimeZone: String?
    var customSerialNumber: String?
    var customRoutingInfo: String?
}
struct HeaderHarness {
    let config: HeaderConfig
    func loadConfig() -> HeaderConfig { config }
}

enum AnisetteProvider {
    static let fixture = RemoteFixture()

    static func fetchRemote(ignoreStoredBlob: Bool = false) async throws -> ALTAnisetteData {
        try await fixture.fetch(ignoreStoredBlob)
    }

    actor RemoteFixture {
        private(set) var freshRequests: [Bool] = []
        private(set) var identifiers: [UUID] = []
        var failing = false
        var cancelled = false

        func failRequests(_ value: Bool) { failing = value }
        func cancelRequests(_ value: Bool) { cancelled = value }
        func fetch(_ fresh: Bool) async throws -> ALTAnisetteData {
            freshRequests.append(fresh)
            identifiers.append(AnisetteConfigManager.shared.identifier)
            try Task.checkCancellation()
            if cancelled { throw CancellationError() }
            if failing { throw AnisetteError.readFailure }
            AnisetteConfigManager.shared.anisetteAdiBlob = Data([9]).base64EncodedString()
            return ALTAnisetteData(request: 99)
        }
    }
}

@main
enum Regression {
    static func main() async throws {
        let defaultHeaders = HeaderHarness(config: HeaderConfig(clientInfo: Constants.Anisette.defaultClientInfo)).makeRequestHeaders()
        precondition(defaultHeaders.clientInfo == AppConstants.Anisette.defaultClientInfo)
        precondition(defaultHeaders.clientInfo!.contains("<Mac OS X;"))
        let custom = HeaderHarness(config: HeaderConfig(clientInfo: "custom client"))
        precondition(custom.makeRequestHeaders().clientInfo == "custom client")
        precondition(HeaderHarness(config: HeaderConfig(clientInfo: "")).makeRequestHeaders().clientInfo == AppConstants.Anisette.defaultClientInfo)
        if CommandLine.arguments.count > 1 {
            if CommandLine.arguments[1] == "queued-cancel" {
                try await queuedCancellation()
                return
            }
            try await recoveryScenario(CommandLine.arguments[1])
            return
        }
        let manager = OnDeviceAnisetteManager.shared
        let config = AnisetteConfigManager.shared
        let fixture = AnisetteDataManager.fixture
        let stale = Data([1])
        let fresh = Data([2])
        let rejected = AnisetteError.adiError(code: -45_061, description: "Device not provisioned")
        config.anisetteAdiBlob = stale.base64EncodedString()

        async let first = manager.fetchAnisetteData()
        async let second = manager.fetchAnisetteData()
        let requests = try await [first.request, second.request]
        let inputs = await fixture.inputs
        let identities = await fixture.identifiers
        let mostConcurrent = await fixture.mostConcurrent
        precondition(inputs == [stale, nil, fresh] && Set(requests) == [2, 3])
        precondition(identities == [config.identifier] && mostConcurrent == 1)
        precondition(config.anisetteAdiBlob == fresh.base64EncodedString())

        await verifyFailure(.readFailure, stored: fresh, attempts: 1)
        await verifyFailure(rejected, stored: stale, attempts: 2)
        await verifyFailure(rejected, stored: nil, attempts: 1)
    }

    static func queuedCancellation() async throws {
        let manager = OnDeviceAnisetteManager.shared
        let fixture = AnisetteDataManager.fixture
        await fixture.setDelay(1_500_000_000)
        let first = Task { try await manager.fetchAnisetteData() }
        while await fixture.inputs.isEmpty { await Task.yield() }
        let cancelled = Task { try await manager.fetchAnisetteData() }
        try await Task.sleep(nanoseconds: 50_000_000)
        let start = ProcessInfo.processInfo.systemUptime
        cancelled.cancel()
        do { _ = try await cancelled.value; preconditionFailure("Expected queue cancellation") }
        catch { precondition(error is CancellationError) }
        precondition(ProcessInfo.processInfo.systemUptime - start < 0.5, "A queued cancellation must not wait for the active request")
        _ = try await first.value
        await fixture.setDelay(20_000_000)
        _ = try await manager.fetchAnisetteData()
        let count = await fixture.inputs.count
        let concurrent = await fixture.mostConcurrent
        precondition(count == 2 && concurrent == 1, "Cancellation releases only its queue slot")
        print("Queued cancellation is immediate; the active and next native requests remain usable")
    }

    static func recoveryScenario(_ name: String) async throws {
        let native = AnisetteDataManager.fixture
        let remote = AnisetteProvider.fixture
        let config = AnisetteConfigManager.shared
        let manager = OnDeviceAnisetteManager.shared
        let stored = Data([3]).base64EncodedString()
        config.anisetteAdiBlob = stored
        let error: AnisetteError = name == "pending"
            ? .adiError(code: -45_063, description: "Pending ADI session")
            : .httpError(statusCode: 401, message: "Apple PTM/TK endpoint returned HTTP 401")
        await native.reset(failure: error)
        precondition(!OnDeviceAnisetteManager.canRecoverRemotely(AnisetteError.readFailure))
        precondition(!OnDeviceAnisetteManager.canRecoverRemotely(
            AnisetteError.httpError(statusCode: 401, message: "Another endpoint returned HTTP 401")))
        precondition(!OnDeviceAnisetteManager.canRecoverRemotely(CancellationError()))
        if name == "remote-failure" {
            await remote.failRequests(true)
            do { _ = try await manager.fetchAnisetteData(); preconditionFailure("Expected recovery failure") }
            catch {
                precondition((error as NSError).domain == "SideStore.AnisetteFallback")
                precondition((error as NSError).userInfo[NSUnderlyingErrorKey] != nil)
            }
            precondition(config.anisetteAdiBlob == stored)
            await remote.failRequests(false)
        }
        if name == "remote-cancelled" {
            await remote.cancelRequests(true)
            do { _ = try await manager.fetchAnisetteData(); preconditionFailure("Expected cancellation") }
            catch { precondition(error is CancellationError, "Remote cancellation must remain cancellation") }
            precondition(config.anisetteAdiBlob == stored)
            await remote.cancelRequests(false)
        }
        let first = try await manager.fetchAnisetteData()
        let second = try await manager.fetchAnisetteData()
        precondition(first.request == 99 && second.request == 99)
        let nativeInputs = await native.inputs
        let remoteInputs = await remote.freshRequests
        let identifiers = await remote.identifiers
        precondition(nativeInputs == [Data([3])], "A rejected native request is not repeated in the same process")
        let retried = name == "remote-failure" || name == "remote-cancelled"
        precondition(remoteInputs == (retried ? [true, true, false] : [true, false]))
        precondition(identifiers.allSatisfy { $0 == config.identifier })
        precondition(config.anisetteAdiBlob == Data([9]).base64EncodedString())
    }

    static func verifyFailure(_ error: AnisetteError, stored: Data?, attempts: Int) async {
        let config = AnisetteConfigManager.shared
        await AnisetteDataManager.fixture.reset(failure: error)
        config.anisetteAdiBlob = stored?.base64EncodedString()
        do {
            _ = try await OnDeviceAnisetteManager.fetchWithProvisioningRetry(stored) { blob in
                try await AnisetteDataManager.sharedForTest.fetchAnisetteData(
                    mode: .remoteODA(sourceURL: AppConstants.Anisette.defaultODAMetadataURL, fallbackURL: AppConstants.Anisette.defaultODAMetadataURL),
                    identifier: config.identifier, existingAdiBlob: blob, headers: AnisetteRequestHeaders()
                )
            }
            preconditionFailure("Expected the original error")
        } catch let failure as AnisetteError {
            precondition(failure == error)
        } catch {
            preconditionFailure("Expected a native provisioning error")
        }
        let observed = await AnisetteDataManager.fixture.inputs
        precondition(observed.count == attempts && observed[0] == stored)
        precondition(config.anisetteAdiBlob == stored?.base64EncodedString())
    }
}