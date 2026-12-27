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

# Production blobs from SideStore/SideSign#15, 963bb456. Review again on a dependency bump.
BLOBS = {
    "Sources/Constants.swift": "d7d59d885348e53263b7e3bb05a35867da80cd43",
    "Sources/SideSignHeaders.swift": "c1dea813c20f1ee313cbf396c113976491c42cd2",
    "Sources/DeveloperPortal/Authentication.swift": "5ea026a96ad6dd8ab3ffbcdb87179eb9df9bec0f",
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
    return FIXTURE.read_text(encoding="utf-8").replace("// CONSTANTS", types).replace(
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

    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler required")
    def test_real_request_default_legacy_and_custom_headers(self):
        main = self.directory / "main.swift"
        main.write_text(production_code(self.directory), encoding="utf-8")
        binary = self.directory / "login"
        subprocess.run(["swiftc", "-swift-version", "6", str(main), "-o", str(binary)], check=True, timeout=120)
        subprocess.run([str(binary)], check=True, timeout=20)