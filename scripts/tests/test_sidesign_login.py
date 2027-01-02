"""Test the pinned SideSign request factory without sending any Apple requests."""
import hashlib
import importlib.util
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
DEPENDENCY = ROOT / "Dependencies/SideSign"
FIXTURE = ROOT / "scripts/tests/fixtures/sidesign_login.swift"
PATCHES = ROOT / "scripts/apply_signing_patches.py"
SPEC = importlib.util.spec_from_file_location("login_patches", PATCHES)
patches = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(patches)

# Based on SideStore/SideSign#15, 963bb456. Review again on a dependency bump.
BLOBS = {
    "Sources/Constants.swift": "d7d59d885348e53263b7e3bb05a35867da80cd43",
    "Sources/SideSignHeaders.swift": "e4b354c56edaa1e22bd71308a1c543763f2cb123",
    "Sources/DeveloperPortal/Authentication.swift": "35e3f3d93933b5e777423036330c37749448f621",
}


def materialize(directory):
    for relative in BLOBS:
        path = directory / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(subprocess.check_output([
            "git", "-c", "safe.directory=" + DEPENDENCY.as_posix(),
            "-C", str(DEPENDENCY), "show", "HEAD:" + relative,
        ]))
    marker = directory / "Sources/CodeSigning/CodeSignerAPI.swift"
    marker.parent.mkdir(parents=True)
    marker.touch()


def production_code(directory):
    sources = directory / "Sources"
    constants = (sources / "Constants.swift").read_text(encoding="utf-8")
    types = constants[constants.index("public enum Constants {"):constants.index("    public static let defaultAccountRepairMessage")]
    config = (sources / "SideSignHeaders.swift").read_text(encoding="utf-8")
    auth = (sources / "DeveloperPortal/Authentication.swift").read_text(encoding="utf-8")
    make = auth[auth.index("    func makeAuthenticationRequest("):auth.index("    func sendAuthenticationRequest(")]
    registration = (ROOT / "SideStore/Core/Anisette/AnisetteConfigManager.swift").read_text(encoding="utf-8")
    policy = registration[registration.index("struct SignInRegistration:"):registration.index("    func save(_ data: Data)")] + "}"
    provider = (ROOT / "SideStore/Core/Anisette/AnisetteProvider.swift").read_text(encoding="utf-8")
    gate = provider[provider.index("enum SignInPreflight {"):provider.index("enum AnisetteProvider {")]
    return FIXTURE.read_text(encoding="utf-8").replace("// PREFLIGHT", gate).replace("// REGISTRATION", policy).replace("// CONSTANTS", types).replace(
        "// CONFIG", config
    ).replace("// BUILD_REQUEST", make)


class SideSignLoginTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="sidesign-login-")
        self.addCleanup(tmp.cleanup)
        self.directory = Path(tmp.name)
        materialize(self.directory)
        self.assertEqual(patches.apply_patch(self.directory, patches.LOGIN_PATCH), "applied")

    def test_production_sources_match_reviewed_change_and_reapply_cleanly(self):
        self.assertEqual(patches.apply_patch(self.directory, patches.LOGIN_PATCH), "already applied")
        for relative, expected in BLOBS.items():
            body = (self.directory / relative).read_bytes().replace(b"\r\n", b"\n")
            raw = b"blob %d\0" % len(body) + body
            self.assertEqual(hashlib.sha1(raw).hexdigest(), expected, relative)
        auth = (self.directory / "Sources/DeveloperPortal/Authentication.swift").read_text(encoding="utf-8")
        self.assertEqual(auth.count("try await sendAuthenticationRequest("), 3)
        self.assertIn("let request = try makeAuthenticationRequest(", auth)
        self.assertIn("let requestURL = Constants.URLs.grandSlamAuth", auth)
        self.assertIn("apply_patch(args.dependency, LOGIN_PATCH)", PATCHES.read_text(encoding="utf-8"))

    def test_preflight_runs_before_route_selection_and_staging(self):
        provider = (ROOT / "SideStore/Core/Anisette/AnisetteProvider.swift").read_text(encoding="utf-8")
        check = provider.index("if interactive { try SignInPreflight.validate(data) }")
        self.assertLess(check, provider.index("rotation.fetched(route)"))
        self.assertLess(check, provider.index("await registration.accept(blob)"))
        self.assertIn("if AnisetteSignIn.current != nil { try SignInPreflight.validate(local) }", provider)
        auth = (self.directory / "Sources/DeveloperPortal/Authentication.swift").read_text(encoding="utf-8")
        second = auth.split("private func makeTwoFactorAuthRequest(", 1)[1].split("return request", 1)[0]
        self.assertLess(second.index("h.grandSlam.applicationHeaders"), second.index("headers.forEach"))

    def test_interactive_registration_is_committed_only_after_login(self):
        core = ROOT / "SideStore/Core"
        sign = (core / "Operations/StandaloneOperations/SignInOperation.swift").read_text(encoding="utf-8")
        self.assertLess(sign.index("AnisetteSignIn.$current.withValue"), sign.index("try await AuthManager.shared.signIn("))
        loop = sign.split("private func authenticationLoop()", 1)[1].split("private func checkLoginCancellation", 1)[0]
        sequence = ["try await self.signIn(", "try await self.fetchTeam(",
                    "try await checkLoginCancellation(committing: true)", "try await self.saveTeamAndAccount(",
                    "await attempt.commit()", "storeAccount(", "AnisetteRotation.shared.loggedIn(",
                    "await handler.handleSignInResult(.success"]
        offsets = [loop.index(step) for step in sequence]
        self.assertEqual(offsets, sorted(offsets))
        self.assertIn("try await ALTAppleAPI.shared.fetchTeams(for: account, session: session)", sign)
        self.assertNotIn("DeveloperPortalProxy.shared.fetchTeams(", sign)
        self.assertLess(loop.index("continue"), loop.index("try await self.fetchTeam("))
        self.assertEqual(sign.count("try await AuthManager.shared.signIn("), 1)
        for name in ("AnisetteProvider", "OnDeviceAnisetteManager"):
            code = (core / f"Anisette/{name}.swift").read_text(encoding="utf-8")
            self.assertIn("await AnisetteConfigManager.shared.prepareRegistration(", code)
            self.assertIn("await registration.accept(", code)
            self.assertNotIn(".anisetteAdiBlob =", code)

    def test_cancelled_login_and_team_picker_do_not_complete_twice(self):
        flow = (ROOT / "SideStore/Handlers/SignInFlowHandler.swift").read_text(encoding="utf-8")
        team = (ROOT / "AltStore/Authentication/SelectTeamViewController.swift").read_text(encoding="utf-8")
        sign = (ROOT / "SideStore/Core/Operations/StandaloneOperations/SignInOperation.swift").read_text(encoding="utf-8")
        cleanup = sign.split("private func startAuthentication(", 1)[0]
        self.assertIn("await AuthManager.shared.signOut(keepCertificate: true)", cleanup)
        self.assertNotIn("AuthManager.shared.signOut()", cleanup)
        self.assertIn("self.loginCancelled = true", flow)
        self.assertIn("guard !loginCancelled, !navigationController.isBeingDismissed", flow)
        self.assertIn("!self.loginCancelled, let pending = self.credentialsContinuation else {", flow)
        self.assertIn("completionHandler(.failure(CancellationError()))", flow)
        self.assertIn("?.checkLoginCancellation(committing: committing)", sign)
        self.assertIn("try await checkLoginCancellation()\n        return try await AuthManager.shared.signIn(", sign)
        self.assertIn("guard isMovingFromParent || isBeingDismissed", team)
        self.assertIn("finish(.failure(CancellationError()))", team)
        self.assertIn("finish(.success(teams[indexPath.row]))", team)
        self.assertLess(team.index("completionHandler = nil"), team.index("complete(result)"))

    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler required")
    def test_real_request_default_legacy_and_custom_headers(self):
        main = self.directory / "main.swift"
        main.write_text(production_code(self.directory), encoding="utf-8")
        binary = self.directory / "login"
        subprocess.run(["swiftc", "-swift-version", "6", str(main), "-o", str(binary)], check=True, timeout=120)
        subprocess.run([str(binary)], check=True, timeout=20)