import Foundation
import AnisetteKit

enum Constants {
    enum Anisette { static let remoteRequestTimeout: TimeInterval = 15 }
    enum URLs {
        static let v3GetHeaders = "v3/get_headers"
        static let v3ProvisioningSession = "v3/provisioning_session"
    }
}
protocol AnisetteProvisioningCleanup { func cancelPendingProvisioning() }
extension HTTPURLResponse { var isSuccess: Bool { (200..<300).contains(statusCode) } }

// PROGRESS

struct AnisetteData: Sendable {}
enum ServerError: Error {
    case badServerResponse(reason: String, jsonPayload: String)
    case invalidResponseFormat(rawPayload: String)
    case missingKey(key: String, jsonPayload: String)
    case underlyingError(code: Int, message: String)
}
enum DeveloperPortalError: Error {
    case incorrectCredentials(cause: String?)
    case appSpecificPasswordRequired(cause: String?)
    case incorrectVerificationCode(cause: String?)
}
enum GrandSlamAuthErrorCodes {
    static let incorrectCredentials = -22406
    static let appSpecificPasswordRequired = -1
    static let appSpecificPasswordRequiredFallback = -2
    static let incorrectVerificationCode = -21669
}
func debugLog(_ message: String) {}
func verboseLog(_ message: String) {}
func prettyJSONString(from value: Any) -> String { "" }
func sanitizeHeadersForLogging(_ headers: [String: String]) -> [String: String] { [:] }
extension Data { func hexEncodedString() -> String { "" } }

final class DeveloperPortal: Sendable {
    let session: URLSession
    init(session: URLSession) { self.session = session }
    func makeAuthenticationRequest(parameters: [String: any Sendable], anisetteData: AnisetteData) throws -> URLRequest {
        let operation = parameters["o"] as! String
        return URLRequest(url: URL(string: "https://offline.invalid/\(operation)")!)
    }
    // HTTP_DEADLINE
    // SEND_REQUEST
    // PARSE_RESPONSE
}

final class OfflineProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var requests: [String] = []
    private nonisolated(unsafe) static var stops = 0
    static var observed: [String] { lock.withLock { requests } }
    static var stopped: Int { lock.withLock { stops } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let name = request.url!.lastPathComponent
        Self.lock.withLock { Self.requests.append(name) }
        if name == "silent" { return }
        let status = name == "rejected" ? -22406 : 0
        let body = Data(#"{"Response":{"Status":{"ec":\#(status)}}}"#.utf8)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { Self.lock.withLock { Self.stops += 1 } }
}

actor RequestState {
    private(set) var finished = false
    func finish() { finished = true }
}

actor StageRecorder {
    private(set) var stages: [AuthenticationProgress.Stage] = []
    func add(_ stage: AuthenticationProgress.Stage) { stages.append(stage) }
}

struct SignInResult: Sendable {}
final class SignInOperation: Sendable {
    let portal: DeveloperPortal
    init(_ portal: DeveloperPortal) { self.portal = portal }
    func execute() async throws -> SignInResult {
        do {
            _ = try await portal.authenticationData(for: URLRequest(url: URL(string: "https://offline.invalid/silent")!))
            return SignInResult()
        } catch {
            try Task.checkCancellation()
            throw error
        }
    }
}
@MainActor final class FlowFixture {
    var loginCancelled = false
    var activeLoginTask: Task<SignInResult, Error>?
    var activeAuthCompletionHandler: (() -> Void)?
    var credentialsContinuation: CheckedContinuation<(String, String), Error>?
    var presentedAuthVC: Int? = 1
    let navigationController = NavigationFixture()
    // RUN_SIGN_IN
    // CANCEL_SIGN_IN
    func cancelFromPage() { cancelSignIn() }
    func verifyStopped() {
        precondition(loginCancelled && activeLoginTask == nil && presentedAuthVC == nil)
        precondition(navigationController.dismissed == 1)
    }
    final class NavigationFixture {
        var presentingViewController: Int? = 1
        var dismissed = 0
        func dismiss(animated: Bool) { presentingViewController = nil; dismissed += 1 }
    }
}

@main enum Regression {
    static func start(_ provider: RemoteAnisetteDataProvider) async throws -> UInt32 {
        let result = try await provider.startProvision(libDir: "", provisioningDir: "", identifier: [1], spim: [2])
        precondition(result.cpim == Data([7, 8]))
        return result.session
    }

    static func end(_ provider: RemoteAnisetteDataProvider, _ session: UInt32) async throws {
        let data = try await provider.endProvision(libDir: "", provisioningDir: "", identifier: [1],
                                                  session: session, ptm: [3], tk: [4])
        precondition(data == Data([9]))
    }

    static func timeout(_ operation: @Sendable () async throws -> Void) async throws {
        let begin = ProcessInfo.processInfo.systemUptime
        do { try await operation(); preconditionFailure("Expected a timeout") }
        catch { precondition((error as? URLError)?.code == .timedOut, "Preserve timeout so failover can advance: \(error)") }
        precondition(ProcessInfo.processInfo.systemUptime - begin < 3, "A silent peer must not keep the request alive")
    }

    static func cancellation<T: Sendable>(_ task: Task<T, Error>) async throws {
        try await Task.sleep(nanoseconds: 80_000_000)
        let begin = ProcessInfo.processInfo.systemUptime
        task.cancel()
        do { _ = try await task.value; preconditionFailure("Expected cancellation") }
        catch { precondition(error is CancellationError) }
        precondition(ProcessInfo.processInfo.systemUptime - begin < 2)
    }

    static func main() async throws {
        let base = URL(string: CommandLine.arguments[1])!
        func provider(_ name: String, timeout: TimeInterval = 0.25) -> RemoteAnisetteDataProvider {
            RemoteAnisetteDataProvider(serverURL: base.appendingPathComponent(name), provisioningTimeout: timeout)
        }
        for mode in ["silent", "repeat", "late"] {
            let remote = provider(mode)
            try await timeout { _ = try await start(remote) }
        }
        let retry = provider("retry")
        try await timeout { _ = try await start(retry) }
        let retriedSession = try await start(retry)
        try await end(retry, retriedSession)
        let stalledStart = provider("silent", timeout: 5)
        try await cancellation(Task { try await start(stalledStart) })
        let stalledEnd = provider("end-silent")
        let waitingSession = try await start(stalledEnd)
        try await timeout { try await end(stalledEnd, waitingSession) }
        let cancelledEnd = provider("end-silent", timeout: 5)
        let cancelledSession = try await start(cancelledEnd)
        try await cancellation(Task { try await end(cancelledEnd, cancelledSession) })

        let independent = provider("success", timeout: 5)
        let independentSession = try await start(independent)
        let owned = provider("silent", timeout: 5)
        let state = RequestState()
        let pending = Task {
            do {
                let value = try await start(owned)
                await state.finish()
                return value
            } catch {
                await state.finish()
                throw error
            }
        }
        try await Task.sleep(nanoseconds: 80_000_000)
        let alreadyFinished = await state.finished
        precondition(!alreadyFinished, "The ownership check needs an active initial receive")
        let cleanupStarted = ProcessInfo.processInfo.systemUptime
        owned.cancelPendingProvisioning()
        do { _ = try await pending.value; preconditionFailure("Cleanup missed the initial receive") }
        catch {
            // Closing a WebSocket may report POSIX ENOTCONN or URL cancellation.
            // Task cancellation and deadlines are normalized by their own paths.
            precondition(ProcessInfo.processInfo.systemUptime - cleanupStarted < 2,
                         "Owned cleanup must wake the initial receive before its deadline")
        }
        try await end(independent, independentSession)
        let neverStarted = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await start(provider("pre-cancel"))
        }
        do { _ = try await neverStarted.value; preconditionFailure() }
        catch { precondition(error is CancellationError) }
        let headers = provider("headers-silent", timeout: 5)
        try await cancellation(Task {
            try await headers.getAnisetteHeaders(libDir: "", provisioningDir: "", identifier: [1], adiPb: [2])
        })
        try await appleRequests()
        print("Production waits passed: silent/start/end/repeating/late peers, cancel, retry, ownership, HTTP deadlines and progress isolation")
    }

    static func appleRequests() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OfflineProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let portal = DeveloperPortal(session: session)
        let request = URLRequest(url: URL(string: "https://offline.invalid/silent")!)
        try await timeout { _ = try await portal.authenticationData(for: request, timeout: 0.15) }
        try await cancellation(Task { try await portal.authenticationData(for: request) })
        let stages = StageRecorder()
        try await AuthenticationProgress.$handler.withValue({ stage in await stages.add(stage) }) {
            for operation in ["init", "complete", "apptokens"] {
                _ = try await portal.sendAuthenticationRequest(parameters: ["o": operation], anisetteData: AnisetteData())
            }
        }
        let reported = await stages.stages
        precondition(reported == [.contactingApple, .checkingPassword, .fetchingAccount])
        precondition(AuthenticationProgress.handler == nil, "A finished attempt cannot update a different login")
        do {
            _ = try await portal.sendAuthenticationRequest(parameters: ["o": "rejected"], anisetteData: AnisetteData())
            preconditionFailure()
        } catch DeveloperPortalError.incorrectCredentials {}
        precondition(OfflineProtocol.observed == ["silent", "silent", "init", "complete", "apptokens", "rejected"],
                     "Timeout, cancellation and password errors cannot replay requests")
        precondition(OfflineProtocol.stopped >= 2, "Timed-out URLSession work is cancelled before returning")
        let closed = await FlowFixture()
        let closingTask = Task { try await closed.runSignIn(SignInOperation(portal)) }
        try await Task.sleep(nanoseconds: 80_000_000)
        let start = ProcessInfo.processInfo.systemUptime
        await closed.cancelFromPage()
        do { _ = try await closingTask.value; preconditionFailure("Closing the page left the request running") }
        catch { precondition(error is CancellationError) }
        precondition(ProcessInfo.processInfo.systemUptime - start < 2)
        await closed.verifyStopped()
        let external = await FlowFixture()
        try await cancellation(Task { try await external.runSignIn(SignInOperation(portal)) })
        try await Task.sleep(nanoseconds: 50_000_000)
        await external.verifyStopped()
    }
}