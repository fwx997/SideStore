"""Share the production progress declaration with isolated native fixtures."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
AUTHENTICATION = ROOT / "Dependencies/SideSign/Sources/DeveloperPortal/Authentication.swift"


def progress_source():
    source = AUTHENTICATION.read_text(encoding="utf-8")
    return source[source.index("public enum AuthenticationProgress {"):source.index("private enum PushedCodeState {")]


def side_sign_fixture(original, directory):
    destination = directory / "SideSign.swift"
    destination.write_text(original.read_text(encoding="utf-8") + "\n" + progress_source(), encoding="utf-8")
    return destination