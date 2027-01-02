import Foundation

public struct ALTAnisetteData: Sendable {
    public var machineID = "fixture", oneTimePassword = "fixture", localUserID = "fixture", routingInfo = "1"
    public var deviceID = "fixture", serialNumber = "C02000010000", clientInfo = "fixture", clientTime = "fixture"
    public var locale = "fixture", timeZone = "fixture"
    public init() {}
}

public struct AnisetteRequestHeaders: Sendable {
    public init() {}
}

public enum AnisetteError: Error {
    case noServersConfigured, allServersFailed, busy
    case outdatedV1Server(URL, String)
}

public final class AnisetteDataManager: Sendable {
    public static let shared = AnisetteDataManager()
    public static let fixture = Fixture()
    public func clearCache() {}

    public func fetchAnisetteDataWithFailover(
        servers: [URL], identifier: UUID, existingAdiBlob: Data?, headers: AnisetteRequestHeaders,
        onError: (@Sendable (Error) async throws -> Bool)?
    ) async throws -> (ALTAnisetteData, Data?) {
        precondition(servers.count == 1)
        return try await Self.fixture.fetch(servers[0].absoluteString, blob: existingAdiBlob)
    }

    public actor Fixture {
        public private(set) var requests: [String] = []
        public private(set) var blobs: [Data?] = []
        private var scenario = ""
        public func configure(_ value: String) { scenario = value }

        func fetch(_ server: String, blob: Data?) throws -> (ALTAnisetteData, Data?) {
            requests.append(server)
            blobs.append(blob)
            if scenario == "cancelled" { throw CancellationError() }
            if scenario == "invalid-first" {
                var data = ALTAnisetteData()
                if server == "https://a.invalid" { data.serialNumber = "0" }
                return (data, Data([9]))
            }
            guard server == "https://c.invalid" else { throw AnisetteError.busy }
            return (ALTAnisetteData(), Data([9]))
        }
    }
}