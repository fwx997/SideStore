"""Run Apple's strip on exact native images, preserving all runtime data."""

import hashlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile


def sha(data):
    return hashlib.sha256(data).hexdigest()


def load_verifier(path):
    spec = importlib.util.spec_from_file_location("strip_release", path)
    verifier = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(verifier)
    return verifier


def strip_image(data, path, verifier):
    _, _, local = verifier.snapshot(data)
    # The linker compatibility record is already minimal; no work is needed.
    count = sum(local.values())
    if count <= 1:
        return None
    path.write_bytes(data)
    after_path = path.with_suffix(".stripped")
    subprocess.run(["xcrun", "strip", "-x", "-o", str(after_path), str(path)], check=True)
    after = after_path.read_bytes()
    receipt = verifier.verify(data, after)
    receipt["tool"] = "xcrun strip -x"
    return after, receipt


def run(artifact, verifier_path, destination):
    verifier = load_verifier(verifier_path)
    destination.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(artifact) as transport:
        if "Payload/LiveContainer.app/Info.plist" in transport.namelist():
            original = artifact.read_bytes()
        else:
            original = from_transport(transport)
    records = []
    replacements = {}
    with tempfile.TemporaryDirectory(prefix="siboot-native-slim-") as temporary:
        with zipfile.ZipFile(io.BytesIO(original)) as ipa:
            for index, name in enumerate(ipa.namelist()):
                data = ipa.read(name)
                if not data.startswith(b"\xcf\xfa\xed\xfe"):
                    continue
                selected = strip_image(data, Path(temporary) / str(index), verifier)
                if selected is None:
                    continue
                after, receipt = selected
                target = destination / "images" / str(index)
                target.parent.mkdir(exist_ok=True)
                target.write_bytes(after)
                replacements[name] = after
                records.append({"path": name, "image": target.relative_to(destination).as_posix(), **receipt})
    output = destination / "LiveContainer+SideStore+SideInstaller.ipa"
    with zipfile.ZipFile(io.BytesIO(original)) as before, zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED) as after:
        for item in before.infolist():
            after.writestr(item, replacements.get(item.filename, before.read(item)))
    with zipfile.ZipFile(output) as after, zipfile.ZipFile(io.BytesIO(original)) as before:
        assert after.testzip() is None and before.namelist() == after.namelist()
        for name in before.namelist():
            assert after.read(name) == replacements.get(name, before.read(name))
    result = {"tool": subprocess.check_output(["xcrun", "--find", "strip"], text=True).strip(),
              "artifact_sha256": sha(artifact.read_bytes()), "native_ipa_sha256": sha(original),
              "native_ipa_bytes": len(original), "files": records,
              "saved_bytes": sum(item["saved_bytes"] for item in records),
              "output_sha256": sha(output.read_bytes()), "output_bytes": output.stat().st_size}
    (destination / "report.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({"images": len(records), "saved_bytes": result["saved_bytes"]}))


def from_transport(transport):
    names = [name for name in transport.namelist() if name.endswith(".ipa")]
    if len(names) != 1 or transport.testzip():
        raise ValueError("Expected one intact, verified native IPA")
    return transport.read(names[0])


if __name__ == "__main__":
    run(*(Path(value) for value in sys.argv[1:]))
