"""Reuse verified app builds, optionally rebuilding SideStore from current source."""

import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import urllib.request
import zipfile


def api(path):
    request = urllib.request.Request("https://api.github.com" + path, headers={
        "Authorization": "Bearer " + os.environ["GH_TOKEN"],
        "Accept": "application/vnd.github+json",
    })
    with urllib.request.urlopen(request, timeout=60) as response:
        return json.load(response)


def download_artifact(artifact, destination):
    # gh downloads artifacts without forwarding its API token to blob storage.
    temporary = Path("build/reused") / str(artifact["id"])
    temporary.mkdir(parents=True, exist_ok=True)
    subprocess.run(["gh", "run", "download", os.environ["REUSE_BUILD_RUN"], "--repo", os.environ["GITHUB_REPOSITORY"],
                    "--name", artifact["name"], "--dir", str(temporary)], check=True)
    files = list(temporary.rglob("*.ipa"))
    if len(files) != 1:
        raise ValueError("The reused artifact must contain one IPA")
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_bytes(files[0].read_bytes())


def download_strip_receipt(artifact, destination):
    temporary = Path("build/reused") / str(artifact["id"])
    temporary.mkdir(parents=True, exist_ok=True)
    subprocess.run(["gh", "run", "download", os.environ["REUSE_BUILD_RUN"], "--repo", os.environ["GITHUB_REPOSITORY"],
                    "--name", artifact["name"], "--dir", str(temporary)], check=True)
    files = list(temporary.rglob("strip-release.json"))
    if len(files) != 1:
        raise ValueError("The reused build must contain exactly one strip receipt")
    destination.write_bytes(files[0].read_bytes())


def validate_strip_receipt(installer_path, receipt):
    if receipt.get("tool") != "xcrun strip -x" or not receipt.get("files"):
        raise ValueError("The reused strip receipt is incomplete")
    records = receipt["files"]
    with zipfile.ZipFile(installer_path) as archive:
        plists = [name for name in archive.namelist() if name == "Payload/SideInstaller.app/Info.plist"
                  or name.startswith("Payload/SideInstaller.app/") and name.endswith(".appex/Info.plist")]
        executables = set()
        for name in plists:
            executable = plistlib.loads(archive.read(name))["CFBundleExecutable"]
            if not executable or Path(executable).name != executable:
                raise ValueError("The reused executable name is invalid")
            executables.add(name.removeprefix("Payload/").removesuffix("Info.plist") + executable)
        if not executables or len(records) != len(executables) or {item["path"] for item in records} != executables:
            raise ValueError("The reused strip receipt does not cover every executable")
        for item in records:
            data = archive.read("Payload/" + item["path"])
            if hashlib.sha256(data).hexdigest() != item["after_sha256"] or len(data) != item["after_bytes"]:
                raise ValueError("The reused strip receipt belongs to a different executable")
            if not (item["loader_invariants_preserved"] is True and item["runtime_sections_preserved"] > 0
                    and 0 <= item["local_symbols_after"] <= item["local_symbols_before"]
                    and item["before_bytes"] - item["after_bytes"] == item["saved_bytes"] >= 0):
                raise ValueError("The reused strip invariants did not pass")
    if receipt["saved_bytes"] != sum(item["saved_bytes"] for item in records):
        raise ValueError("The reused strip size total is incorrect")


def store_source(run, artifact):
    # With a separate workflow repository, head_sha identifies the workflow, not the app.
    if os.environ["GITHUB_REPOSITORY"] != "fwx997/LiveContainer-CI":
        return run["head_sha"]
    match = re.fullmatch(r"SideStore-.+\+([0-9a-f]{8})\.ipa", artifact["name"])
    if not match:
        raise ValueError("Expected a versioned SideStore artifact with a source revision")
    short = match.group(1)
    commit = subprocess.check_output(["git", "rev-parse", "--verify", short + "^{commit}"], text=True).strip()
    if not re.fullmatch(r"[0-9a-f]{40}", commit) or not commit.startswith(short):
        raise ValueError("Could not resolve the SideStore source revision")
    return commit


def main():
    rebuild_sidestore = os.environ.get("REBUILD_SIDESTORE", "false") == "true"
    run_id = os.environ["REUSE_BUILD_RUN"]
    if not run_id.isdigit():
        raise ValueError("The reused run must be a numeric Actions run ID")
    base = "/repos/" + os.environ["GITHUB_REPOSITORY"] + "/actions/runs/" + run_id
    run = api(base)
    jobs = api(base + "/jobs?per_page=100")["jobs"]
    steps = [step for job in jobs for step in job.get("steps", []) if step["conclusion"] == "success"]
    succeeded = {step["name"] for step in steps}
    required = {"Test SideInstaller and siboot", "Build complete SideInstaller and Minis bootstrap"}
    # A store-only build already verifies and republishes the exact installer
    # artifact, including its source revision. Preserve that proven chain when
    # correcting only the host; the IPA source check below still applies.
    if not required.issubset(succeeded) and "Reuse exact verified application artifacts" in succeeded:
        required = {"Reuse exact verified application artifacts"}
    if not rebuild_sidestore:
        required.update({"Test SideStore signing, recovery, and background refresh", "Build SideStore"})
    if not required.issubset(succeeded):
        raise ValueError("The reused application builds and native regressions did not all pass")
    artifacts = api(base + "/artifacts?per_page=100")["artifacts"]
    installer = next(item for item in artifacts if item["name"] == "SideInstaller-and-siboot")
    installer_path = Path("SideInstaller-build/build/SideInstaller.ipa")
    download_artifact(installer, installer_path)
    with zipfile.ZipFile(installer_path) as archive:
        commit = archive.read("CertificateReuseBuild/source-commit.txt").decode().strip()
        if commit != os.environ["EXPECTED_SIDEINSTALLER"] or archive.testzip():
            raise ValueError("The reused installer belongs to a different source revision")
    log_artifacts = [item for item in artifacts if item["name"] == "package-build-logs"]
    if len(log_artifacts) != 1:
        raise ValueError("The reused build must contain one build-log artifact")
    strip_path = installer_path.with_name("strip-release.json")
    download_strip_receipt(log_artifacts[0], strip_path)
    validate_strip_receipt(installer_path, json.loads(strip_path.read_text()))
    reused_paths = [installer_path]
    reused_ids = [installer["id"], log_artifacts[0]["id"]]
    source = os.environ["GITHUB_SHA"]
    if rebuild_sidestore and os.environ["GITHUB_REPOSITORY"] == "fwx997/LiveContainer-CI":
        source = subprocess.check_output(["git", "rev-parse", "--verify", "HEAD^{commit}"], text=True).strip()
    if not rebuild_sidestore:
        store = next(item for item in artifacts if item["name"].startswith("SideStore-") and item["name"].endswith(".ipa"))
        store_path = Path("SideStore.ipa")
        download_artifact(store, store_path)
        source = store_source(run, store)
        version = validate_store(store_path, source)
        if os.environ["GITHUB_REPOSITORY"] == "fwx997/LiveContainer-CI" and store["name"] != f"SideStore-{version}.ipa":
            raise ValueError("The downloaded SideStore version differs from the original artifact name")
        # Host-only corrections must not conceal changes to application code.
        subprocess.run(["git", "diff", "--exit-code", source, "HEAD", "--", "AltStore", "SideStore", "Shared",
                        "Dependencies", "Makefile", "xcconfigs", "scripts/patches", "scripts/apply_signing_patches.py"], check=True)
        with Path(os.environ["GITHUB_ENV"]).open("a") as environment:
            environment.write("SIDESTORE_VERSION=" + version + "\n")
        reused_paths.append(store_path)
        reused_ids.append(store["id"])
    receipt = {"run_id": int(run_id), "mode": "rebuild-sidestore" if rebuild_sidestore else "host-only",
               "sidestore_source": source,
               "sideinstaller_source": commit, "verified_steps": sorted(required), "artifacts": reused_ids,
               "strip_receipt_sha256": hashlib.sha256(strip_path.read_bytes()).hexdigest(),
               "sha256": {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in reused_paths}}
    Path("reused-build.json").write_text(json.dumps(receipt, indent=2))
    print("Reused verified application artifacts:", receipt["mode"], commit)


def validate_store(store_path, source_commit):
    with zipfile.ZipFile(store_path) as archive:
        if archive.testzip():
            raise ValueError("The reused SideStore IPA is corrupt")
        info = plistlib.loads(archive.read("Payload/SideStore.app/Info.plist"))
        version = info["CFBundleShortVersionString"]
        if source_commit[:8] not in version:
            raise ValueError("The SideStore source version differs from the original successful build")
    return version


if __name__ == "__main__":
    main()