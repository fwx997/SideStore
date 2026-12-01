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
    func resolveDeviceIdentifier() async -> UUID { identifier }
    func makeRequestHeaders() async -> AnisetteRequestHeaders { AnisetteRequestHeaders() }
}

@main
enum Regression {
    static func main() async throws {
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

    static func verifyFailure(_ error: AnisetteError, stored: Data?, attempts: Int) async {
        let config = AnisetteConfigManager.shared
        await AnisetteDataManager.fixture.reset(failure: error)
        config.anisetteAdiBlob = stored?.base64EncodedString()
        do {
            _ = try await OnDeviceAnisetteManager.shared.fetchAnisetteData()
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
