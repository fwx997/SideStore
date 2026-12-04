"""Execute production cellular coordination and shortcut-deadline failure paths."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SWIFTC = shutil.which("swiftc")
SOURCES = ROOT / "SideStore/Core/Shortcuts"

HARNESS = r'''
import Foundation

enum Failure: Error { case operation }
enum ShortcutOutcome: Sendable, Equatable { case success, error, cancel, reject, silent }

final class Fixture: @unchecked Sendable {
    let lock = NSLock()
    var pause = true
    var cellular: Bool? = true
    var foreground = true
    var ready = true
    var pending: String?
    var calls: [String] = []
    var urls: [URL] = []
    var outcomes: [ShortcutOutcome] = []
    var helperName: String?
    var assistantError: CellularRefreshError?
    var assistantChecks = 0
    var wrongHelperOutput = false
    var owned: CellularRefreshCoordinator!

    init(pending: String? = nil) {
        self.pending = pending
        owned = CellularRefreshCoordinator(environment: .init(
            shouldPause: { [unowned self] in self.lock.withLock { self.pause } },
            cellularAvailable: { [unowned self] in self.lock.withLock { self.cellular } },
            isForeground: { [unowned self] in self.lock.withLock { self.foreground } },
            openURL: { [unowned self] url in self.open(url) },
            endpointReady: { [unowned self] in self.lock.withLock { self.ready } },
            pendingID: { [unowned self] in self.lock.withLock { self.pending } },
            savePendingID: { [unowned self] id in self.lock.withLock { self.pending = id } },
            settings: { [unowned self] in .init(offName: "Turn Off & Data", onName: "Turn On Data",
                               callbackScheme: "livecontainer2", offDelay: 0, onDelay: 0, helperName: self.helperName) },
            prepareAssistant: { [unowned self] in
                self.assistantChecks += 1
                if let error = self.assistantError { throw error }
            }
        ), callbackTimeout: 0.04, ownerTimeout: 1, readyTimeout: 0.04)
    }

    func open(_ url: URL) -> Bool {
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        precondition(parts.host == "x-callback-url" && parts.path == "/run-shortcut")
        let name = parts.queryItems!.first { $0.name == "name" }!.value!
        let outcome: ShortcutOutcome = lock.withLock {
            precondition(pending != nil, "Recovery must be durable BEFORE launching the disable action")
            calls.append(name)
            urls.append(url)
            return outcomes.isEmpty ? .success : outcomes.removeFirst()
        }
        if outcome == .reject { return false }
        if outcome == .silent { return true }
        let kind = outcome == .error ? "error" : outcome == .cancel ? "cancel" : "success"
        var receipt = URLComponents(string: parts.queryItems!.first { $0.name == "x-" + kind }!.value!)!
        if helperName != nil, kind == "success" {
            let text = parts.queryItems!.first { $0.name == "text" }!.value!
            let input = try! JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: String]
            precondition(["cellular-pause", "cellular-restore"].contains(input["operation"]!))
            receipt.queryItems!.append(URLQueryItem(name: "result", value: wrongHelperOutput ? "wrong-version" : "lc-network-v1:" + input["operation"]!))
        }
        let callback = receipt.url!
        precondition(callback.scheme == "livecontainer2")
        var wrong = URLComponents(url: callback, resolvingAgainstBaseURL: false)!
        wrong.scheme = "sidestore"
        precondition(!owned.handleCallback(wrong.url!))
        wrong.scheme = callback.scheme
        wrong.queryItems = [URLQueryItem(name: "token", value: UUID().uuidString)]
        precondition(!owned.handleCallback(wrong.url!))
        precondition(owned.handleCallback(callback)) // May arrive before openURL returns.
        precondition(!owned.handleCallback(callback), "Duplicate callback must be harmless")
        return true
    }

    func roundTrip() async throws {
        try await owned.withRestorationScope {
            try await owned.turnOffDataIfNeeded()
            try await owned.turnOnDataIfNeeded()
        }
    }
}

@available(macOS 13.0, *)
@main
struct CellularRegression {
    static func expect(_ expected: CellularRefreshError, _ operation: () async throws -> Void) async {
        do { try await operation(); preconditionFailure("Expected \(expected)") }
        catch { precondition(error as? CellularRefreshError == expected, "Unexpected error: \(error)") }
    }

    static func main() async throws {
        try await sharedAssistant()
        try await normalAndUnavailable()
        try await shortcutsAndReadiness()
        try await failuresAndCancellation()
        try await concurrentOperations()
        try await recoveryAndStaleCallbacks()
        try await deadlineResults()
        try await sessionResults()
        print("Cellular restoration and background deadline regressions passed")
    }

    static func sharedAssistant() async throws {
        let ready = Fixture()
        ready.helperName = "三合一网络助手"
        try await ready.roundTrip()
        precondition(ready.assistantChecks == 1 && ready.pending == nil)
        precondition(ready.calls == ["三合一网络助手", "三合一网络助手"])
        let missing = Fixture()
        missing.helperName = "三合一网络助手"
        missing.assistantError = .shortcutFailed("助手尚未添加")
        await expect(.shortcutFailed("助手尚未添加")) { try await missing.roundTrip() }
        precondition(missing.pending == nil && missing.calls.isEmpty,
                     "Check failure must not touch radio state or create pending cleanup")
        let wrong = Fixture()
        wrong.helperName = "三合一网络助手"
        wrong.wrongHelperOutput = true
        await expect(.recoveryRequired) { try await wrong.roundTrip() }
        precondition(wrong.pending != nil, "A wrong-version receipt must not discard pending recovery")
    }

    static func normalAndUnavailable() async throws {
        let normal = Fixture()
        try await normal.roundTrip()
        precondition(normal.pending == nil && normal.calls == ["Turn Off & Data", "Turn On Data"])
        let wifi = Fixture()
        wifi.pause = false
        try await wifi.roundTrip()
        precondition(wifi.calls.isEmpty && wifi.pending == nil)
        let alreadyOff = Fixture()
        alreadyOff.cellular = false
        try await alreadyOff.roundTrip()
        precondition(alreadyOff.calls.isEmpty && alreadyOff.pending == nil)
        let noPath = Fixture()
        noPath.cellular = false
        noPath.ready = false
        await expect(.endpointNotReady) { try await noPath.roundTrip() }
        precondition(noPath.calls.isEmpty && noPath.pending == nil)
        let unknownPath = Fixture()
        unknownPath.cellular = nil
        await expect(.networkUnknown) { try await unknownPath.roundTrip() }
        precondition(unknownPath.calls.isEmpty && unknownPath.pending == nil)
        let background = Fixture()
        background.foreground = false
        await expect(.foregroundRequired) { try await background.roundTrip() }
        precondition(background.calls.isEmpty && background.pending == nil)
    }

    static func shortcutsAndReadiness() async throws {
        let rejected = Fixture()
        rejected.outcomes = [.reject]
        await expect(.shortcutRejected("Turn Off & Data")) { try await rejected.roundTrip() }
        precondition(rejected.calls.count == 1 && rejected.pending == nil)
        let failed = Fixture()
        failed.outcomes = [.error, .success]
        await expect(.shortcutFailed("Turn Off & Data")) { try await failed.roundTrip() }
        precondition(failed.calls.count == 2 && failed.pending == nil)
        let cancelled = Fixture()
        cancelled.outcomes = [.cancel, .success]
        await expect(.shortcutCancelled("Turn Off & Data")) { try await cancelled.roundTrip() }
        precondition(cancelled.calls.count == 2 && cancelled.pending == nil)
        let timedOut = Fixture()
        timedOut.outcomes = [.silent, .success]
        await expect(.shortcutTimedOut("Turn Off & Data")) { try await timedOut.roundTrip() }
        precondition(timedOut.calls.count == 2 && timedOut.pending == nil)
        let unready = Fixture()
        unready.ready = false
        await expect(.endpointNotReady) { try await unready.roundTrip() }
        precondition(unready.calls.count == 2 && unready.pending == nil)
    }

    static func failuresAndCancellation() async throws {
        let failed = Fixture()
        do {
            try await failed.owned.withRestorationScope {
                try await failed.owned.turnOffDataIfNeeded()
                throw Failure.operation
            }
            preconditionFailure("Expected operation failure")
        } catch Failure.operation { }
        precondition(failed.calls.count == 2 && failed.pending == nil)
        let cancelled = Fixture()
        let task = Task {
            try await cancelled.owned.withRestorationScope {
                try await cancelled.owned.turnOffDataIfNeeded()
                withUnsafeCurrentTask { $0?.cancel() }
                try Task.checkCancellation()
            }
        }
        do { try await task.value; preconditionFailure("Expected cancellation") }
        catch is CancellationError { }
        precondition(cancelled.calls.count == 2 && cancelled.pending == nil)
        let restorationFailed = Fixture()
        restorationFailed.outcomes = [.success, .reject]
        await expect(.recoveryRequired) { try await restorationFailed.roundTrip() }
        precondition(restorationFailed.calls.count == 2 && restorationFailed.pending != nil)
    }

    static func concurrentOperations() async throws {
        let fixture = Fixture()
        async let first: Void = fixture.roundTrip()
        async let second: Void = fixture.roundTrip()
        _ = try await (first, second)
        precondition(fixture.calls == ["Turn Off & Data", "Turn On Data", "Turn Off & Data", "Turn On Data"])
        precondition(fixture.pending == nil)
        let nested = Fixture()
        try await nested.owned.withRestorationScope {
            try await nested.owned.turnOffDataIfNeeded()
            try await nested.owned.withRestorationScope {
                try await nested.owned.turnOffDataIfNeeded()
            }
        }
        precondition(nested.calls.count == 2 && nested.pending == nil)
    }

    static func recoveryAndStaleCallbacks() async throws {
        let cold = Fixture(pending: "saved-before-process-exit")
        cold.foreground = false
        try await cold.owned.recoverPendingData()
        precondition(cold.calls.isEmpty && cold.pending != nil)
        cold.foreground = true
        try await cold.owned.recoverPendingData()
        try await cold.owned.recoverPendingData()
        precondition(cold.calls == ["Turn On Data"] && cold.pending == nil)
        let failed = Fixture(pending: "saved-failed")
        failed.outcomes = [.reject]
        await expect(.recoveryRequired) { try await failed.owned.recoverPendingData() }
        try await failed.owned.recoverPendingData()
        precondition(failed.calls == ["Turn On Data"] && failed.pending != nil)
        let finished = Fixture()
        try await finished.roundTrip()
        let parts = URLComponents(url: finished.urls[0], resolvingAgainstBaseURL: false)!
        let old = URL(string: parts.queryItems!.first { $0.name == "x-success" }!.value!)!
        precondition(!finished.owned.handleCallback(old))
        precondition(!finished.owned.handleCallback(URL(string: "livecontainer2://cellular-refresh/success?token=wrong")!))
        precondition(finished.calls.count == 2 && finished.pending == nil)
    }

    static func deadlineResults() async throws {
        let completedEarly = BackgroundRefreshWaiter()
        completedEarly.finish(.success(()))
        completedEarly.finish(.failure(Failure.operation))
        try await completedEarly.wait(timeout: 0.04, onTimeout: { preconditionFailure("Already completed") })
        let failedEarly = BackgroundRefreshWaiter()
        failedEarly.finish(.failure(Failure.operation))
        do { try await failedEarly.wait(timeout: 0.04, onTimeout: {}); preconditionFailure("Expected failure") }
        catch Failure.operation { }
        let pending = BackgroundRefreshWaiter()
        do { try await pending.wait(timeout: 0.01, onTimeout: {}); preconditionFailure("Must not claim success") }
        catch BackgroundRefreshPendingError.stillRunning { }
        pending.finish(.success(())) // Late completion must not resume twice.
        let lateFailure = BackgroundRefreshWaiter()
        do { try await lateFailure.wait(timeout: 0.01, onTimeout: {}); preconditionFailure("Must not claim success") }
        catch BackgroundRefreshPendingError.stillRunning { }
        lateFailure.finish(.failure(Failure.operation))
        let cancelled = BackgroundRefreshWaiter()
        let task = Task { try await cancelled.wait(timeout: 1, onTimeout: {}) }
        task.cancel()
        do { try await task.value; preconditionFailure("Expected cancellation") }
        catch is CancellationError { }
        cancelled.finish(.success(()))
    }

    static func sessionResults() async throws {
        let completed = BackgroundRefreshSession(deadline: .now + .seconds(1))
        try completed.dispatch { completed.finish(.success(())) }
        completed.finish(.failure(Failure.operation))
        try await completed.wait()

        let failed = BackgroundRefreshSession(deadline: .now + .seconds(1))
        do { try failed.dispatch { throw Failure.operation }; preconditionFailure("Expected factory failure") }
        catch Failure.operation { }
        do { try await failed.wait(); preconditionFailure("Expected saved failure") }
        catch Failure.operation { }

        try await startupDeadline()
        try await dispatchedDeadline()
        try await cancelledSession()
    }

    static func startupDeadline() async throws {
        let expired = BackgroundRefreshSession(deadline: .now - .seconds(1))
        do { try expired.dispatch { preconditionFailure("Late startup dispatched a refresh") } }
        catch BackgroundRefreshPendingError.notStarted { }
        do { try await expired.wait(); preconditionFailure("Must not claim a refresh started") }
        catch BackgroundRefreshPendingError.notStarted { }

        let preparing = BackgroundRefreshSession(deadline: .now + .milliseconds(20))
        do { try await preparing.wait(); preconditionFailure("Startup must be bounded") }
        catch BackgroundRefreshPendingError.notStarted { }
        do { try preparing.checkCanContinue(); preconditionFailure("Late database startup continued") }
        catch BackgroundRefreshPendingError.notStarted { }
        do { try preparing.dispatch { preconditionFailure("Expired startup dispatched work") } }
        catch BackgroundRefreshPendingError.notStarted { }
    }

    static func dispatchedDeadline() async throws {
        let pending = BackgroundRefreshSession(deadline: .now + .milliseconds(20))
        let operationFinished = BackgroundRefreshWaiter()
        let releaseOperation = BackgroundRefreshWaiter()
        try pending.dispatch {
            Task {
                // Keep work pending until expiry has actually been observed.
                // Sleeping 80ms raced the 20ms timer on a busy CI runner.
                try await releaseOperation.waitForResult()
                pending.finish(.success(()))
                operationFinished.finish(.success(()))
            }
        }
        do { try await pending.wait(); preconditionFailure("Must not report success before completion") }
        catch BackgroundRefreshPendingError.stillRunning { }
        releaseOperation.finish(.success(()))
        try await operationFinished.wait(timeout: 1, onTimeout: {})
        do { try await pending.wait(); preconditionFailure("Late result changed the timeout outcome") }
        catch BackgroundRefreshPendingError.stillRunning { }
    }

    static func cancelledSession() async throws {
        let cancelled = BackgroundRefreshSession(deadline: .now + .seconds(1))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await cancelled.wait()
        }
        do { try await task.value; preconditionFailure("Expected cancellation") }
        catch is CancellationError { }
        do { try cancelled.dispatch { preconditionFailure("Cancelled session dispatched work") } }
        catch is CancellationError { }
        cancelled.finish(.success(()))
    }
}
'''


@unittest.skipUnless(SWIFTC, "swiftc is required to execute the production cellular coordinator")
class CellularRefreshTests(unittest.TestCase):
    def test_callbacks_recovery_and_background_deadline(self):
        with tempfile.TemporaryDirectory(prefix="ss-cellular-") as directory:
            source = Path(directory) / "CellularRegression.swift"
            binary = Path(directory) / "CellularRegression"
            source.write_text(HARNESS, encoding="utf-8")
            command = [SWIFTC, "-swift-version", "5", "-parse-as-library"]
            production = [SOURCES / "CellularRefreshCoordinator.swift", SOURCES / "BackgroundRefreshWaiter.swift"]
            result = subprocess.run(command + [str(p) for p in production] + [str(source), "-o", str(binary)], capture_output=True, text=True, timeout=120)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
