import Foundation
import SideSign

func debugLog(_ message: String) {}
enum DeveloperPortalError: Error { case invalidAnisetteData(cause: String) }
protocol AnisetteServerHandler: Sendable {
    func warnOutdatedAnisetteServer() async throws -> Bool
}

enum AnisetteSignIn {
    @TaskLocal static var current: Bool?
}

enum OnDeviceAnisetteManager {
    static let shared = Manager()
    struct Manager: Sendable {
        func fetchAnisetteData() async throws -> ALTAnisetteData { fatalError("unexpected ODA") }
    }
}

actor AnisetteConfigManager {
    static let shared = AnisetteConfigManager()
    private let identifier = UUID()
    private(set) var accepted = [Data]()
    func prepareRegistration(local: Bool, ignoreStored: Bool) -> (UUID, AnisetteRequestHeaders, Registration) {
        precondition(!local && !ignoreStored)
        return (identifier, AnisetteRequestHeaders(), Registration())
    }
    func accept(_ value: Data) { accepted.append(value) }
    struct Registration: Sendable {
        let blob = Data([1])
        func accept(_ value: Data) async { await AnisetteConfigManager.shared.accept(value) }
    }
}

extension UserDefaults {
    var useOnDeviceAnisette: Bool { false }
    var disableAnisetteRotation: Bool { bool(forKey: "disableAnisetteRotation") }
    var menuAnisetteList: String { string(forKey: "menuAnisetteList") ?? "" }
    var defaultServerURL: String {
        get { string(forKey: "defaultServerURL") ?? "" }
        set { set(newValue, forKey: "defaultServerURL") }
    }
}

actor AnisetteServersManager {
    static let shared = AnisetteServersManager()
    static let defaultSource = "https://directory.invalid/servers.json"
    private var scenario = ""
    private var servers = ["https://a.invalid", "https://b.invalid"]
    private(set) var syncs = 0
    var isOfflineMode: Bool { scenario == "offline" }

    func configure(_ value: String) {
        scenario = value
        if value == "empty" { servers = [] }
    }
    func getActiveServerURLs() -> [String] { servers }
    func syncOnFailureIfNeeded() {
        syncs += 1
        if scenario == "selection-changed" { AnisetteRotation.shared.select("https://chosen.invalid") }
        if scenario == "new-server" || scenario == "empty" {
            servers = ["https://a.invalid", "https://b.invalid", "https://c.invalid", "https://c.invalid"]
        }
    }
}

enum AnisetteAvailability {
    static func checkFailures() async {}
    static func next(_ routes: inout [AnisetteRotation.Route], preferFirst: Bool) async throws -> AnisetteRotation.Route? {
        try Task.checkCancellation()
        return routes.isEmpty ? nil : routes.removeFirst()
    }
    // REFRESH
}

@main enum Regression {
    static func main() async throws {
        let scenario = CommandLine.arguments[1]
        let defaults = UserDefaults.standard
        let keys = ["disableAnisetteRotation", "menuAnisetteURL", "menuAnisetteList",
                    "SideStore.lastSuccessfulLoginRoute", "SideStore.lastSuccessfulRenewalRoute"]
        let previous = keys.map { defaults.object(forKey: $0) }
        for key in keys { defaults.removeObject(forKey: key) }
        defer { for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) } }
        defaults.set("https://a.invalid", forKey: "menuAnisetteURL")
        defaults.set(scenario == "disabled", forKey: "disableAnisetteRotation")
        if scenario == "custom-list" { defaults.set("https://custom.invalid/list", forKey: "menuAnisetteList") }
        await AnisetteServersManager.shared.configure(scenario)
        await AnisetteDataManager.fixture.configure(scenario)
        var succeeded = false
        var cancelled = false
        do {
            _ = try await AnisetteSignIn.$current.withValue(true) { try await AnisetteProvider.fetch() }
            succeeded = true
        } catch {
            cancelled = error is CancellationError
            if !cancelled { precondition(error is AnisetteError) }
        }
        let requests = await AnisetteDataManager.fixture.requests
        let syncs = await AnisetteServersManager.shared.syncs
        let accepted = await AnisetteConfigManager.shared.accepted
        let success = ["new-server", "empty", "invalid-first"].contains(scenario)
        precondition(succeeded == success)
        precondition(cancelled == ["cancelled", "selection-changed"].contains(scenario))
        precondition(accepted == (success ? [Data([9])] : []))
        precondition(Set(requests).count == requests.count, "a failed registration was repeated")
        let blobs = await AnisetteDataManager.fixture.blobs
        precondition(blobs.allSatisfy { $0 == Data([1]) }, "failed registration changed the saved identity")
        if ["disabled", "offline", "custom-list", "cancelled", "invalid-first"].contains(scenario) {
            precondition(syncs == 0)
        } else {
            precondition(syncs == 1)
        }
        if scenario == "new-server" { precondition(requests == ["https://a.invalid", "https://b.invalid", "https://c.invalid"]) }
        if scenario == "empty" { precondition(requests == ["https://a.invalid", "https://b.invalid", "https://c.invalid"]) }
        if scenario == "disabled" || scenario == "cancelled" { precondition(requests == ["https://a.invalid"]) }
        if scenario == "invalid-first" { precondition(requests == ["https://a.invalid", "https://b.invalid"]) }
    }
}