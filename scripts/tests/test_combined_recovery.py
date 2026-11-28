"""Exercise the production host bridge without installing or replacing an app."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("swiftc"), "Objective-C runtime requires macOS")
class CombinedRecoveryTests(unittest.TestCase):
    def test_only_verified_self_updates_reach_the_optional_host_bridge(self):
        with tempfile.TemporaryDirectory() as directory:
            binary = Path(directory) / "recovery-bridge"
            subprocess.run(["swiftc", "-swift-version", "6", "-parse-as-library",
                            str(ROOT / "SideStore/Core/Operations/CombinedRecoveryBackup.swift"),
                            str(Path(__file__).parent / "fixtures/combined_recovery_main.swift"),
                            "-o", str(binary)], check=True, timeout=120)
            subprocess.run([str(binary)], check=True, timeout=20)


if __name__ == "__main__": unittest.main()
