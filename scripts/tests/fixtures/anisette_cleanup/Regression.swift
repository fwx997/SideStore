import Foundation
import AnisetteKit
import anisette_core

func debugLog(_ message: String) {}
enum Constants {
    enum Anisette {
        static let defaultClientInfo = "fixture"
        static let remoteCacheDuration: TimeInterval = 5
    }
}
struct RemoteCache {
    let serverURL: URL
    let identifier: UUID
    let data: AnisetteData
    let newAdiBlob: Data?
    let timestamp: Date
}
final class ManagerFixture {
    typealias RemoteAnisetteCacheEntry = RemoteCache
    var activeMode: AnisetteMode? = .local
    let localRoutingInfoLock = NSLock()
    var localRoutingInfo: [UUID: String] = [:]
    var remoteCache: RemoteCache?
    let client: AnisetteClient

    init(_ provider: ManagedLocalAnisetteDataProvider, failure: (any Error)? = nil, failEnd: Bool = false) {
        client = AnisetteClient(provider: provider, failure: failure, failEnd: failEnd)
    }
    func getClient(for mode: AnisetteMode, clientInfo: String) async throws -> AnisetteClient { client }
    static func validateAndCreateAnisetteData(from headers: [String: String]) throws -> AnisetteData { AnisetteData() }
}

actor FailoverFixture {
    private(set) var calls = 0

    func fetchAnisetteData(
        mode: AnisetteMode? = nil, identifier: UUID, existingAdiBlob: Data? = nil,
        headers: AnisetteRequestHeaders? = nil,
        onError: (@Sendable (Error) async throws -> Bool)? = nil
    ) async throws -> (data: AnisetteData, newAdiBlob: Data?) {
        calls += 1
        throw CancellationError()
    }
}

@main struct Regression {
    static func main() async throws {
        let another = ManagedLocalAnisetteDataProvider()
        let active = try another.startProvision(libDir: "/fixture/libs", provisioningDir: "/fixture/provisioning", identifier: [1, 2, 3], spim: [4])
        let rejected = NSError(domain: "Apple PTM/TK", code: 401)
        let first = ManagedLocalAnisetteDataProvider()
        do {
            _ = try await ManagerFixture(first, failure: rejected).fetchAnisetteData(identifier: UUID())
            preconditionFailure()
        } catch { precondition((error as NSError) === rejected, "Keep the original Apple error") }
        precondition(NativeFixture.cancellations == [2], "A failure cannot cancel the other provider's session")
        first.cancelPendingProvisioning()
        precondition(NativeFixture.cancellations == [2], "Cleanup is idempotent")
        _ = try another.endProvision(libDir: "/fixture/libs", provisioningDir: "/fixture/provisioning", identifier: [1, 2, 3], session: active.session, ptm: [5], tk: [6])
        let success = ManagedLocalAnisetteDataProvider()
        _ = try await ManagerFixture(success).fetchAnisetteData(identifier: UUID())
        success.cancelPendingProvisioning()
        precondition(NativeFixture.cancellations == [2] && NativeFixture.completions == [1, 3])
        let cancelled = ManagedLocalAnisetteDataProvider()
        do { _ = try await ManagerFixture(cancelled, failure: CancellationError()).fetchAnisetteData(identifier: UUID()); preconditionFailure() }
        catch { precondition(error is CancellationError) }
        let unfinished = ManagedLocalAnisetteDataProvider()
        do { _ = try await ManagerFixture(unfinished, failEnd: true).fetchAnisetteData(identifier: UUID()); preconditionFailure() }
        catch { precondition(error is AnisetteError) }
        precondition(NativeFixture.cancellations == [2, 4, 5])
        let servers = [URL(string: "https://first.invalid")!, URL(string: "https://second.invalid")!]
        let failover = FailoverFixture()
        do { _ = try await failover.fetchAnisetteDataWithFailover(servers: servers, identifier: UUID()); preconditionFailure() }
        catch { precondition(error is CancellationError) }
        let attempted = await failover.calls
        precondition(attempted == 1, "Cancellation cannot try the next remote server")
        let neverStarted = FailoverFixture()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await neverStarted.fetchAnisetteDataWithFailover(servers: servers, identifier: UUID())
        }
        do { try await task.value; preconditionFailure() }
        catch { precondition(error is CancellationError) }
        let cancelledAttempts = await neverStarted.calls
        precondition(cancelledAttempts == 0, "A cancelled request cannot start remote failover")
        let routing = ManagerFixture(ManagedLocalAnisetteDataProvider())
        let identity = UUID()
        _ = try await routing.fetchAnisetteData(identifier: identity)
        _ = try await routing.fetchAnisetteData(identifier: identity)
        precondition(routing.client.lastRoutingInfo == "fixture-routing", "Request-scoped clients retain this identity's routing information")
        var override = AnisetteRequestHeaders()
        override.routingInfo = "custom-routing"
        _ = try await routing.fetchAnisetteData(identifier: identity, headers: override)
        precondition(routing.client.lastRoutingInfo == "custom-routing")
        print("Native cleanup preserves session ownership and routing; cancelled remote failover stops immediately")
    }
}
