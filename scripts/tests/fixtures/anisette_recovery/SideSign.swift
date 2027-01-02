import AnisetteKit
import Foundation

public struct ALTAnisetteData: Sendable {
    public let request: Int
    public init(request: Int) { self.request = request }
}

public enum Constants {
    public enum Anisette {
        public static let defaultClientInfo = "<MacBookPro18,3> <macOS;26.6;25F84> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    }
}

public enum AnisetteMode: Sendable {
    case remoteODA(sourceURL: URL, fallbackURL: URL)
}

public final class AnisetteDataManager: Sendable {
    public static let fixture = Fixture()
    public static let sharedForTest = AnisetteDataManager(baseDirectory: nil)
    public let baseAnisetteDirectory = URL(fileURLWithPath: "/unused-fixture-directory")
    public var libsDir: URL { baseAnisetteDirectory }
    public var provisioningDir: URL { baseAnisetteDirectory }

    public init(baseDirectory: URL?) {}
    public func isReady() -> Bool { true }

    public func fetchAnisetteData(mode: AnisetteMode, identifier: UUID, existingAdiBlob: Data?,
                                  headers: AnisetteRequestHeaders) async throws -> (ALTAnisetteData, Data?) {
        try await Self.fixture.generate(identifier, existingAdiBlob)
    }

    public actor Fixture {
        public private(set) var inputs: [Data?] = []
        public private(set) var identifiers = Set<UUID>()
        public private(set) var mostConcurrent = 0
        private var active = 0
        private var failEveryRequest: AnisetteError?
        private var delayNanoseconds: UInt64 = 20_000_000

        public func setDelay(_ value: UInt64) { delayNanoseconds = value }

        public func reset(failure: AnisetteError? = nil) {
            inputs = []
            identifiers = []
            mostConcurrent = 0
            failEveryRequest = failure
        }

        func generate(_ identifier: UUID, _ blob: Data?) async throws -> (ALTAnisetteData, Data?) {
            inputs.append(blob)
            identifiers.insert(identifier)
            let request = inputs.count
            active += 1
            mostConcurrent = max(mostConcurrent, active)
            defer { active -= 1 }
            try await Task.sleep(nanoseconds: delayNanoseconds)
            if let error = failEveryRequest { throw error }
            if blob == Data([1]) { throw AnisetteError.adiError(code: -45_061, description: "Device not provisioned") }
            return (ALTAnisetteData(request: request), blob == nil ? Data([2]) : nil)
        }
    }
}