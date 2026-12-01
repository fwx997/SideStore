"""Run the production refresh setup and executor against real fixture bundles.

Apple/device calls and Core Data are test doubles. The runner, step definitions,
executor dispatch, profile preconditions, refresh operation and staging code are
compiled from production sources, so a missing setup step reaches the real guard.
"""

from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
OPERATIONS = ROOT / "SideStore/Core/Operations"
FIXTURE = Path(__file__).parent / "fixtures/refresh_bundle_preparation_main.swift"
SWIFTC = shutil.which("swiftc")


def member(source, signature):
    start = source.index(signature)
    opening = source.index("{", start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end].replace("private func", "func", 1)


def executor_dispatch(source):
    method = member(source, "private func executeStep(")
    start = method.index("            switch step {") + len("            switch step {\n")
    end = method.index("\n            }\n        } catch", start)
    cases = re.split(r"(?=            case \.)", method[start:end])
    exercised = {"downloadApp", "verifyApp", "cacheApp", "stageApp", "userCustomization",
                 "updateAppCertificate", "verifyCertificate", "fetchProvisioningProfiles",
                 "cacheResignedMetadata", "refreshApp", "patchInfoPlist", "changeAppIcon",
                 "removeAppExtensions", "prepareAppExtensionBundleIDs", "embedSigningCert", "resignApp"}
    selected = [case for case in cases if re.match(r"            case \.(\w+):", case)
                and re.match(r"            case \.(\w+):", case)[1] in exercised]
    body = "".join(selected) + "\n            default: loggerType = NoOpOperation.self; throw FixtureError.unexpectedStep\n"
    method = method[:start] + body + method[end:]
    return method.replace('var result: Any? = "()"', 'Probe.steps.append(step)\n        var result: Any? = "()"', 1)


def production_source():
    runner = (OPERATIONS / "PipelineRunner.swift").read_text(encoding="utf-8")
    contexts = (OPERATIONS / "OperationContexts.swift").read_text(encoding="utf-8")
    executor = (OPERATIONS / "PipelineExecutor.swift").read_text(encoding="utf-8")
    definitions = (OPERATIONS / "OperationStepDefinition.swift").read_text(encoding="utf-8")
    steps = (OPERATIONS / "OperationStep.swift").read_text(encoding="utf-8")
    fetch = (OPERATIONS / "PipelineOperations/FetchProvisioningProfilesOperation.swift").read_text(encoding="utf-8")
    cache = (OPERATIONS / "PipelineOperations/CacheResignedMetadataOperation.swift").read_text(encoding="utf-8")
    stage = (OPERATIONS / "PipelineOperations/StageAppOperation.swift").read_text(encoding="utf-8")
    refresh = (OPERATIONS / "PipelineOperations/RefreshAppOperation.swift").read_text(encoding="utf-8")
    helpers = member(runner, "private func prepareRefreshBundle(") if "private func prepareRefreshBundle(" in runner else ""
    substitutions = {
        "// RUNNER_METHODS": member(runner, "private func performPipeline(") + "\n" + helpers,
        "// CONTEXT_PROPERTIES": member(contexts, "var targetsRunningStore:") + "\n" + member(contexts, "var shouldUseRunningStoreBundle:"),
        "// EXECUTOR_METHODS": member(executor, "func executePipeline(") + "\n" + executor_dispatch(executor),
        "// FETCH_EXECUTE": member(fetch, "override func execute("),
        "// CACHE_EXECUTE": member(cache, "override func execute("),
    }
    harness = FIXTURE.read_text(encoding="utf-8")
    for marker, implementation in substitutions.items():
        harness = harness.replace(marker, implementation)
    declarations = member(definitions, "struct PipelineExecutionStep:") + "\n" + member(definitions, "struct PipelineStepDefinition")
    step_cases = steps[steps.index("enum PipelineStep:"):steps.index("    fileprivate static let stepMap:")]
    declarations += "\n" + step_cases.replace("OperationStep", "Hashable", 1) + "}\n"
    imports = r"^(?:@preconcurrency )?import (UIKit|Foundation|CoreData|SideSign)\s*$"
    declarations += "\n" + re.sub(imports, "", stage + "\n" + refresh, flags=re.M)
    return harness + "\n" + declarations


@unittest.skipUnless(SWIFTC, "swiftc is required for the production refresh pipeline regression")
class RefreshBundlePreparationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.directory = tempfile.TemporaryDirectory(prefix="ss-refresh-bundle-")
        cls.addClassCleanup(cls.directory.cleanup)
        directory = Path(cls.directory.name)
        source = directory / "Regression.swift"
        source.write_text(production_source(), encoding="utf-8")
        cls.binary = directory / "regression"
        command = [SWIFTC, "-parse-as-library", "-g", str(source),
                   str(OPERATIONS / "CombinedAppDistribution.swift"), "-o", str(cls.binary)]
        result = subprocess.run(command, capture_output=True, text=True, timeout=120)
        if result.returncode:
            raise AssertionError(result.stdout + result.stderr)

    def scenario(self, name):
        result = subprocess.run([str(self.binary), name], capture_output=True, text=True, timeout=25)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_self_refresh_uses_running_host_without_cache(self): self.scenario("host-missing")
    def test_self_refresh_ignores_corrupt_cache(self): self.scenario("host-corrupt")
    def test_self_refresh_ignores_stale_two_app_cache(self): self.scenario("host-stale")
    def test_host_missing_companion_fails_before_portal_calls(self): self.scenario("host-incomplete")
    def test_host_and_installed_record_must_match(self): self.scenario("host-wrong-record")
    def test_other_app_cannot_impersonate_running_host(self): self.scenario("other-impersonates-host")
    def test_normal_app_refresh_uses_its_own_cache(self): self.scenario("other-valid")
    def test_normal_app_missing_cache_has_actionable_error(self): self.scenario("other-missing")
    def test_normal_app_corrupt_cache_has_actionable_error(self): self.scenario("other-corrupt")
    def test_normal_app_wrong_cache_never_fetches_profiles(self): self.scenario("other-wrong-cache")
    def test_expired_session_stops_before_fetch_profiles(self): self.scenario("session-expired")
    def test_update_keeps_downloaded_bundle(self): self.scenario("update")
    def test_import_keeps_selected_bundle(self): self.scenario("import")
    def test_resign_changes_only_staged_copy(self): self.scenario("resign")


if __name__ == "__main__":
    unittest.main()
