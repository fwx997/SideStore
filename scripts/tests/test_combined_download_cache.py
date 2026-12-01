"""Exercise the production download route with counted network and host boundaries."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

from test_combined_distribution import method

ROOT = Path(__file__).resolve().parents[2]
OPERATIONS = ROOT / "SideStore/Core/Operations"


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("swiftc"), "Objective-C bridge requires macOS")
class CombinedDownloadCacheTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temporary = tempfile.TemporaryDirectory(prefix="combined-download-")
        cls.addClassCleanup(cls.temporary.cleanup)
        directory = Path(cls.temporary.name)
        production = (OPERATIONS / "StandaloneOperations/DownloadAppOperation.swift").read_text(encoding="utf-8")
        declarations = ["private func acquireInstallationFile(", "private func reusableUpdatePackage(",
                        "private func prepareInstallationFile(", "func downloadIPA("]
        extracted = "import Foundation\nimport CoreFoundation\nextension DownloadHarness {\n"
        extracted += "\n".join(method(production, declaration) for declaration in declarations) + "\n}\n"
        extracted += production[production.index("final class DownloadProgressDelegate"):]
        source = directory / "Download.swift"
        source.write_text(extracted, encoding="utf-8")
        download = directory / "RecoveryDownload.swift"
        download.write_text((OPERATIONS / "CombinedRecoveryDownload.swift").read_text(encoding="utf-8")
                            .replace("import SideSign\n", ""), encoding="utf-8")
        cls.binary = directory / "download-tests"
        subprocess.run(["swiftc", "-swift-version", "6", "-parse-as-library",
                        str(OPERATIONS / "CombinedAppDistribution.swift"),
                        str(OPERATIONS / "CombinedRecoveryBackup.swift"),
                        str(OPERATIONS / "DownloadTransferStatus.swift"), str(source), str(download),
                        str(Path(__file__).parent / "fixtures/combined_download_cache_main.swift"),
                        "-o", str(cls.binary)], check=True, timeout=120)

    def scenario(self, name):
        result = subprocess.run([str(self.binary), name], capture_output=True, text=True, timeout=20)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_shared_package_hit_avoids_network(self): self.scenario("shared-hit")
    def test_failed_extraction_reuses_completed_download(self): self.scenario("failed-extraction")
    def test_cloud_sync_waits_without_server_fallback(self): self.scenario("cloud-pending")
    def test_unreadable_cloud_folder_does_not_download(self): self.scenario("cloud-error")
    def test_genuine_miss_downloads_once(self): self.scenario("miss")
    def test_old_shared_package_does_not_block_a_new_download(self): self.scenario("old-package")
    def test_cancel_during_lookup_never_downloads(self): self.scenario("cancel")
    def test_unrelated_apps_and_local_imports_keep_their_routes(self): self.scenario("other-routes")
    def test_download_only_replaces_the_mounted_zip_when_enabled(self): self.scenario("download-only-save")
    def test_download_only_remains_cached_when_automatic_saving_is_disabled(self): self.scenario("download-only-cache")
    def test_failed_replacement_preserves_the_download_and_previous_export(self): self.scenario("download-only-save-failure")
    def test_download_only_rejects_a_mismatched_build_before_replacement(self): self.scenario("download-only-invalid-build")


if __name__ == "__main__": unittest.main()
