"""Render persisted signing errors through the production helper and Chinese bundle."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from test_combined_distribution import method
from sign_in_test_support import side_sign_fixture


ROOT = Path(__file__).resolve().parents[2]
SWIFTC = shutil.which("swiftc")


@unittest.skipUnless(SWIFTC, "Swift compiler is required for error presentation regressions")
class SigningErrorLocalizationTests(unittest.TestCase):
    def test_saved_errors_and_server_responses(self):
        with tempfile.TemporaryDirectory(prefix="signing-errors-") as temporary:
            work = Path(temporary)
            bundle = work / "zh-Hans.lproj"
            bundle.mkdir()
            shutil.copy2(ROOT / "AltStore/zh-Hans.lproj/Localizable.strings", bundle / "Localizable.strings")
            executable = work / "signing-errors"
            subprocess.run([
                SWIFTC,
                str(ROOT / "SideStore/Utils/dignostics/errors/SigningErrorLocalization.swift"),
                str(ROOT / "SideStore/Core/Operations/Errors/OperationError.swift"),
                str(ROOT / "scripts/tests/fixtures/signing_errors/main.swift"),
                "-o", str(executable),
            ], check=True, timeout=90)
            subprocess.run([str(executable), str(bundle)], check=True, timeout=30)

    def test_native_anisette_recovers_only_rejected_cached_provisioning(self):
        fixtures = ROOT / "scripts/tests/fixtures/anisette_recovery"
        with tempfile.TemporaryDirectory(prefix="anisette-recovery-") as temporary:
            work = Path(temporary)
            objects = []
            for module in ("AnisetteKit", "SideSign"):
                compiled = work / (module + ".o")
                source = fixtures / (module + ".swift")
                if module == "SideSign":
                    source = side_sign_fixture(source, work)
                subprocess.run([SWIFTC, "-parse-as-library", "-I", str(work), "-module-name", module,
                                "-emit-module-path", str(work / (module + ".swiftmodule")),
                                "-emit-module", "-emit-object", str(source),
                                "-o", str(compiled)], check=True, timeout=90)
                objects.append(str(compiled))
            executable = work / "anisette-recovery"
            manager = ROOT / "SideStore/Core/Anisette/OnDeviceAnisetteManager.swift"
            config = (ROOT / "SideStore/Core/Anisette/AnisetteConfigManager.swift").read_text(encoding="utf-8")
            headers = work / "Headers.swift"
            headers.write_text("import Foundation\nimport AnisetteKit\nimport SideSign\nextension HeaderHarness {\n" +
                               method(config, "public func makeRequestHeaders(").replace("public func", "func", 1) +
                               "\n}\n", encoding="utf-8")
            subprocess.run([SWIFTC, "-I", str(work), str(manager), str(headers), str(fixtures / "Regression.swift"),
                            *objects, "-o", str(executable)], check=True, timeout=90)
            subprocess.run([str(executable)], check=True, timeout=30)
            for scenario in ("http401", "pending", "remote-failure", "remote-cancelled", "queued-cancel"):
                subprocess.run([str(executable), scenario], check=True, timeout=30)


if __name__ == "__main__":
    unittest.main()