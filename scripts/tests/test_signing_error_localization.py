"""Render persisted signing errors through the production helper and Chinese bundle."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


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


if __name__ == "__main__":
    unittest.main()
