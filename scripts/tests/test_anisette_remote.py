"""Exercise remote registration failover without contacting Apple or a server."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from test_combined_distribution import method
from sign_in_test_support import side_sign_fixture

ROOT = Path(__file__).resolve().parents[2]
CORE = ROOT / "SideStore/Core/Anisette"
FIXTURE = Path(__file__).parent / "fixtures/anisette_remote"


class RemoteRegistrationTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler required")
    def test_production_remote_registration_and_directory_recovery(self):
        with tempfile.TemporaryDirectory(prefix="anisette-remote-") as temporary:
            directory = Path(temporary)
            module = directory / "SideSign.o"
            fixture = side_sign_fixture(FIXTURE / "SideSign.swift", directory)
            subprocess.run([
                "swiftc", "-swift-version", "6", "-parse-as-library", "-module-name", "SideSign",
                "-emit-module-path", str(directory / "SideSign.swiftmodule"), "-emit-module",
                "-emit-object", str(fixture), "-o", str(module),
            ], check=True, timeout=90)
            source = (CORE / "AnisetteAvailability.swift").read_text(encoding="utf-8")
            regression = (FIXTURE / "Regression.swift").read_text(encoding="utf-8")
            entry = directory / "Regression.swift"
            entry.write_text(regression.replace("// REFRESH", method(source, "static func refreshedRoutes(")), encoding="utf-8")
            binary = directory / "registration"
            subprocess.run([
                "swiftc", "-swift-version", "6", "-I", str(directory),
                str(CORE / "AnisetteProvider.swift"), str(CORE / "AnisetteRotation.swift"),
                str(entry), str(module), "-o", str(binary),
            ], check=True, timeout=90)
            for scenario in ["new-server", "empty", "no-new-server", "catalogue-failure", "disabled",
                             "offline", "custom-list", "cancelled", "selection-changed", "invalid-first"]:
                with self.subTest(scenario=scenario):
                    subprocess.run([str(binary), scenario], check=True, timeout=20)