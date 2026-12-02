import Foundation
import anisette_core

public struct AnisetteDataResponse: Sendable {}
public struct AnisetteRequestHeaders: Sendable {
    public var clientInfo: String? = nil
    public var routingInfo: String? = nil
    public init() {}
}
public struct AnisetteData: Sendable { public let routingInfo = "fixture-routing"; public init() {} }
public enum ProvisioningStorage: Sendable { case memory(existingBlob: Data?) }
public enum AnisetteMode: Sendable { case remote(server: URL), local }
public enum AnisetteError: Error { case modeNotConfigured, endFailed, noServersConfigured, allServersFailed }
public protocol AnisetteDataProvider: Sendable {
    var requiresLocalLibraries: Bool { get }
    func getAnisetteHeaders(libDir: String, provisioningDir: String, identifier: [UInt8], adiPb: [UInt8]) async throws -> AnisetteDataResponse
    func startProvision(libDir: String, provisioningDir: String, identifier: [UInt8], spim: [UInt8]) async throws -> (cpim: Data, session: UInt32)
    func endProvision(libDir: String, provisioningDir: String, identifier: [UInt8], session: UInt32, ptm: [UInt8], tk: [UInt8]) async throws -> Data
}

public struct NativeAnisetteDataProvider: AnisetteDataProvider {
    public init() {}
    public var requiresLocalLibraries: Bool { true }
    public func getAnisetteHeaders(libDir: String, provisioningDir: String, identifier: [UInt8], adiPb: [UInt8]) throws -> AnisetteDataResponse { AnisetteDataResponse() }
    public func startProvision(libDir: String, provisioningDir: String, identifier: [UInt8], spim: [UInt8]) throws -> (cpim: Data, session: UInt32) {
        (Data([4]), NativeFixture.start())
    }
    public func endProvision(libDir: String, provisioningDir: String, identifier: [UInt8], session: UInt32, ptm: [UInt8], tk: [UInt8]) throws -> Data {
        if tk.isEmpty { throw AnisetteError.endFailed }
        NativeFixture.end(session)
        return Data([9])
    }
}
public typealias UnicornAnisetteDataProvider = NativeAnisetteDataProvider

public final class AnisetteClient: @unchecked Sendable {
    private let lock = NSLock()
    private var receivedRouting: String?
    public var lastRoutingInfo: String? { lock.withLock { receivedRouting } }
    public let provider: any AnisetteDataProvider
    public let failure: (any Error)?
    public let failEnd: Bool
    public init(provider: any AnisetteDataProvider, failure: (any Error)? = nil, failEnd: Bool = false) {
        self.provider = provider
        self.failure = failure
        self.failEnd = failEnd
    }
    public func getAnisetteData(identifier: UUID, storage: ProvisioningStorage, headers: AnisetteRequestHeaders?) async throws -> ([String: String], Data?) {
        lock.withLock { receivedRouting = headers?.routingInfo }
        let started = try await provider.startProvision(libDir: "/fixture/libs", provisioningDir: "/fixture/provisioning", identifier: [1, 2, 3], spim: [4])
        if let failure { throw failure }
        let blob = try await provider.endProvision(libDir: "/fixture/libs", provisioningDir: "/fixture/provisioning", identifier: [1, 2, 3],
                                                 session: started.session, ptm: [5], tk: failEnd ? [] : [6])
        return ([:], blob)
    }
}
