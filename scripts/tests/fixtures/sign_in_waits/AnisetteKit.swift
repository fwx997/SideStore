import Foundation

public struct AnisetteDataResponse: Sendable {
    public init(from headers: [String: String]) throws {}
}

public enum AnisetteError: Error {
    case invalidURL, invalidAnisetteData
    case badServerResponse(statusCode: Int, payload: String)
}

public protocol AnisetteDataProvider: Sendable {
    var requiresLocalLibraries: Bool { get }
    func getAnisetteHeaders(libDir: String, provisioningDir: String, identifier: [UInt8], adiPb: [UInt8]) async throws -> AnisetteDataResponse
    func startProvision(libDir: String, provisioningDir: String, identifier: [UInt8], spim: [UInt8]) async throws -> (cpim: Data, session: UInt32)
    func endProvision(libDir: String, provisioningDir: String, identifier: [UInt8], session: UInt32, ptm: [UInt8], tk: [UInt8]) async throws -> Data
}