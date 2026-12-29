"""Compile the production rotation policy and check the real completion paths."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
CORE = ROOT / "SideStore/Core"
ANIS = CORE / "Anisette"

HARNESS = r'''
import Foundation

@main struct RotationTests {
    static func main() async {
        let suite = "RotationTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let r = AnisetteRotation(defaults: defaults)
        let urls = ["a", "b", "c"].map { URL(string: "https://\($0).invalid")! }
        let a = urls[0].absoluteString, b = urls[1].absoluteString, c = urls[2].absoluteString
        func order(_ t: Double = 100) -> [String] {
            r.candidates(urls, now: t).map(\.address)
        }
        precondition(order() == [a, b, c])
        precondition(r.candidates([]).isEmpty)
        r.select(b)
        precondition(order() == [b, c, a])
        let old = r.candidates(urls)[0]
        r.failed(old, now: 100)
        precondition(order() == [b, c, a])
        r.fetched(old)
        r.failed(old, now: 101)
        precondition(order(102) == [b, c, a])
        r.failed(old, now: 102)
        precondition(order(103) == [c, a, b])
        precondition(order(702) == [b, c, a])
        precondition(r.probeTarget([a, c], now: 110) == nil)
        precondition(r.probeTarget([b], now: 240)?.address == b)
        precondition(r.probeTarget([b], now: 241) == nil)
        r.setRotation(false)
        precondition(order() == [b])
        precondition(r.candidates([urls[2]]).map(\.address) == [c])
        r.setRotation(true)
        r.select(a)
        r.renewed(old)
        precondition(order(250) == [a, c, b])
        precondition(order(703) == [a, b, c])
        let routes = r.candidates(urls)
        let batch = RenewalServers()
        batch.begin(["one","two"])
        batch.issued(routes[1], for: "one")
        batch.issued(routes[2], for: "two")
        batch.issued(routes[2], for: "install")
        batch.finish("install", success: true, rotation: r)
        batch.finish("two", success: false, rotation: r)
        precondition(order().first == a)
        batch.finish("one", success: true, rotation: r)
        precondition(order().first == b)
        precondition(AnisetteRotation(defaults: defaults).candidates(urls).first?.address == b)
        precondition(r.candidates([urls[2],urls[2]]).count == 1)
        r.select(c)
        precondition(order().first == c)
        let fresh = r.candidates(urls)
        r.loggedIn(fresh[1])
        r.renewed(fresh[2])
        let restored = AnisetteRotation(defaults: defaults)
        precondition(restored.candidates(urls, signingIn: true).first?.address == a)
        precondition(restored.candidates(urls).first?.address == b)
        precondition(restored.candidates([urls[1]], signingIn: true).first?.address == b)
        r.select(c)
        r.loggedIn(fresh[1])
        precondition(r.candidates(urls, signingIn: true).first?.address == c)
        r.setRotation(false)
        precondition(r.candidates(urls, signingIn: true).map(\.address) == [c])
        r.setRotation(true)
        let probe = r.candidates(urls)
        let (ready, _) = try! await AnisetteRotation.firstReady(probe) { route in
            route.address == b
        }
        precondition(ready?.address == b && order().first == c)
        let (none, failed) = try! await AnisetteRotation.firstReady(probe, limit: 1) { _ in false }
        precondition(none == nil && failed == Set([a,b,c]))
        let (timedOut, rejected) = try! await AnisetteRotation.firstReady(
            probe, limit: 1, timeoutNanoseconds: 5_000_000
        ) { _ in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            return true
        }
        precondition(timedOut == nil && rejected.isEmpty)
        r.fetched(probe[0], now: 10)
        precondition(r.recentlyReady(probe[0], now: 20))
        precondition(!r.recentlyReady(probe[0], now: 41))
        r.failed(probe[0], now: 21)
        precondition(!r.recentlyReady(probe[0], now: 22))
        let cancelled = Task {
            try await AnisetteRotation.firstReady(probe) { _ in
                try? await Task.sleep(nanoseconds: 100_000_000)
                return true
            }
        }
        cancelled.cancel()
        do { _ = try await cancelled.value; preconditionFailure() }
        catch { precondition(error is CancellationError) }
        let receipt = AnisetteReceipt()
        await AnisetteReceipt.$current.withValue(receipt) {
            await Task { AnisetteReceipt.current?.route = routes[2] }.value
        }
        precondition(receipt.route?.address == c && AnisetteReceipt.current == nil)
        precondition(!AnisetteRotation.validMetadata(Data()))
        precondition(!AnisetteRotation.validMetadata(Data(repeating: 42, count: 8193)))
        let metadata = Data(#"{"client_info":"<Mac OS X;26><com.apple.AuthKit/1>","user_agent":"test"}"#.utf8)
        precondition(AnisetteRotation.validMetadata(metadata))
    }
}

enum AnisetteServersManager {
    static let shared = Catalog()
    static let defaultSource = "test"
    actor Catalog {
        let isOfflineMode = false
        func getActiveServerURLs() -> [String] { [] }
    }
}

extension UserDefaults {
    var disableAnisetteRotation: Bool { false }
    var menuAnisetteList: String { "" }
}
'''


class AnisetteRotationTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "needs the Swift toolchain")
    def test_policy(self):
        with tempfile.TemporaryDirectory() as directory:
            fixture = Path(directory) / "RotationTests.swift"
            fixture.write_text(HARNESS, encoding="utf-8")
            output = Path(directory) / "rotation"
            subprocess.run(["swiftc", "-parse-as-library", str(ANIS / "AnisetteRotation.swift"),
                            str(fixture), "-o", str(output)], check=True)
            subprocess.run([str(output)], check=True)

    def test_completion_boundaries(self):
        read = lambda path: (CORE / path).read_text(encoding="utf-8")
        self.assertIn("AnisetteReceipt.current?.route = result.1", read("Auth/AuthManager.swift"))
        self.assertIn("renewalServers.issued(receipt.route", read("Operations/PipelineOperations/FetchProvisioningProfilesOperation.swift"))
        self.assertIn("renewalServers.finish(bundleIdentifier", read("Operations/RefreshGroup.swift"))
        provider = read("Anisette/AnisetteProvider.swift")
        self.assertNotIn(".renewed(", provider)
        self.assertNotIn(".loggedIn(", provider)
        self.assertLess(provider.index("AnisetteAvailability.next("), provider.index("fetchAnisetteDataWithFailover("))
        self.assertIn("servers: [server]", provider)
        self.assertIn("if case .refresh = $0", read("Operations/PipelineRunner.swift"))

    def test_sidebar_targets(self):
        source = (ROOT / "AltStore/TabBarController.swift").read_text(encoding="utf-8")
        self.assertIn("self.select(.myApps)", source.split("@objc func openCombinedUpdate()")[1].split("@objc func importApp")[0])
        self.assertIn("self.mode = .tabSidebar", source)
        self.assertIn("UIDevice.current.userInterfaceIdiom == .pad", source)
        self.assertIn("self.activeNavigationController?.popToRootViewController", source)