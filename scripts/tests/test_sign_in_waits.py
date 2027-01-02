"""Run actual Foundation transports against silent peers and offline Apple responses."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from sign_in_test_support import AUTHENTICATION, ROOT, progress_source
from test_anisette_lifecycle import dependency_fixture, patches
from test_combined_distribution import method
from websocket_fixture import ProvisioningServer

FIXTURE = Path(__file__).parent / "fixtures/sign_in_waits"


class SignInWaitTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler and Foundation WebSocket transport required")
    def test_production_waits_progress_and_cancellation(self):
        with tempfile.TemporaryDirectory(prefix="sign-in-waits-") as temporary:
            directory = Path(temporary)
            dependency = dependency_fixture(directory / "SideSign")
            patches.apply_patch(dependency, patches.ANISETTE_PATCH)
            module = directory / "AnisetteKit.o"
            subprocess.run([
                "swiftc", "-swift-version", "6", "-parse-as-library", "-module-name", "AnisetteKit",
                "-emit-module-path", str(directory / "AnisetteKit.swiftmodule"), "-emit-module",
                "-emit-object", str(FIXTURE / "AnisetteKit.swift"), "-o", str(module),
            ], check=True, timeout=90)
            auth = AUTHENTICATION.read_text(encoding="utf-8")
            source = (FIXTURE / "Regression.swift").read_text(encoding="utf-8")
            source = source.replace("// PROGRESS", progress_source())
            source = source.replace("// HTTP_DEADLINE", method(auth, "internal func authenticationData("))
            source = source.replace("// SEND_REQUEST", method(auth, "func sendAuthenticationRequest("))
            source = source.replace("// PARSE_RESPONSE", method(auth, "private func parsePlistOrJSON("))
            flow = (ROOT / "SideStore/Handlers/SignInFlowHandler.swift").read_text(encoding="utf-8")
            source = source.replace("// RUN_SIGN_IN", method(flow, "func runSignIn("))
            source = source.replace("// CANCEL_SIGN_IN", method(flow, "private func cancelSignIn("))
            entry = directory / "Regression.swift"
            entry.write_text(source, encoding="utf-8")
            binary = directory / "waits"
            subprocess.run([
                "swiftc", "-swift-version", "6", "-I", str(directory),
                str(dependency / "Sources/Anisette/RemoteAnisetteDataProvider.swift"),
                str(entry), str(module), "-o", str(binary),
            ], check=True, timeout=90)
            with ProvisioningServer() as server:
                subprocess.run([str(binary), f"http://127.0.0.1:{server.server_port}"], check=True, timeout=30)
                self.assertEqual(server.requests.get(("GET", "pre-cancel"), 0), 0)
                self.assertEqual(server.requests.get(("GET", "headers-silent"), 0), 0)
                self.assertEqual(server.requests[("GET", "retry")], 2)
                self.assertEqual(server.requests[("POST", "headers-silent")], 1)