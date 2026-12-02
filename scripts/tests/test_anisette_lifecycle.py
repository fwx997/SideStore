"""Execute the patched provider and request failure cleanup with isolated ADI sessions."""
from pathlib import Path
import importlib.util
import shutil
import subprocess
import tempfile
import unittest

from test_combined_distribution import method

ROOT = Path(__file__).resolve().parents[2]
DEPENDENCY = ROOT / "Dependencies/SideSign"
FIXTURES = Path(__file__).parent / "fixtures/anisette_cleanup"
SOURCES = ["Sources/Anisette/AnisetteDataManager.swift",
           "Sources/Anisette/RemoteAnisetteDataProvider.swift"]
spec = importlib.util.spec_from_file_location("anisette_patches", ROOT / "scripts/apply_signing_patches.py")
patches = importlib.util.module_from_spec(spec)
spec.loader.exec_module(patches)


def dependency_fixture(directory):
    for name in SOURCES:
        original = subprocess.check_output(
            ["git", "-c", "safe.directory=" + DEPENDENCY.as_posix(), "-C", str(DEPENDENCY), "show", "HEAD:" + name]
        )
        path = directory / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(original)
    marker = directory / "Sources/CodeSigning/CodeSignerAPI.swift"
    marker.parent.mkdir(parents=True)
    marker.write_text("// Test checkout marker\n", encoding="utf-8")
    return directory


class AnisetteLifecycleTests(unittest.TestCase):
    def test_exact_dependency_patch_is_repeatable(self):
        with tempfile.TemporaryDirectory(prefix="anisette-lifecycle-") as temporary:
            source = dependency_fixture(Path(temporary))
            self.assertEqual(patches.apply_patch(source, patches.ANISETTE_PATCH), "applied")
            files = {path: path.read_bytes() for path in source.rglob("*.swift")}
            self.assertEqual(patches.apply_patch(source, patches.ANISETTE_PATCH), "already applied")
            self.assertEqual(files, {path: path.read_bytes() for path in source.rglob("*.swift")})

    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler is required for ADI failure cleanup")
    def test_failed_apple_request_cancels_only_its_native_session(self):
        with tempfile.TemporaryDirectory(prefix="anisette-cleanup-swift-") as temporary:
            directory = Path(temporary)
            source = dependency_fixture(directory / "SideSign")
            patches.apply_patch(source, patches.ANISETTE_PATCH)
            objects = []
            for module in ("anisette_core", "AnisetteKit"):
                compiled = directory / (module + ".o")
                subprocess.run(["swiftc", "-swift-version", "6", "-parse-as-library", "-I", str(directory),
                                "-module-name", module, "-emit-module-path", str(directory / (module + ".swiftmodule")),
                                "-emit-module", "-emit-object", str(FIXTURES / (module + ".swift")),
                                "-o", str(compiled)], check=True, timeout=90)
                objects.append(str(compiled))
            manager = (source / SOURCES[0]).read_text(encoding="utf-8")
            extracted = directory / "Request.swift"
            extracted.write_text("import Foundation\nimport AnisetteKit\nextension ManagerFixture {\n" +
                                 method(manager, "public func fetchAnisetteData(").replace("public func", "func", 1) +
                                 "\n}\nextension FailoverFixture {\n" +
                                 method(manager, "public func fetchAnisetteDataWithFailover(").replace("public func", "func", 1) +
                                 "\n}\n", encoding="utf-8")
            binary = directory / "cleanup"
            subprocess.run(["swiftc", "-swift-version", "6", "-I", str(directory),
                            str(source / "Sources/Anisette/ManagedLocalAnisetteDataProvider.swift"),
                            str(extracted), str(FIXTURES / "Regression.swift"), *objects, "-o", str(binary)],
                           check=True, timeout=90)
            subprocess.run([str(binary)], check=True, timeout=30)


if __name__ == "__main__":
    unittest.main()
