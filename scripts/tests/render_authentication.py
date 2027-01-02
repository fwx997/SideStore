"""Mount the real sign-in storyboard and controller on iPhone/iPad simulators."""
import argparse
import importlib.util
import json
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import sys
import time

from sign_in_test_support import ROOT, progress_source

BUNDLE = "com.sidestore.AuthenticationPreview"


def command(*arguments, timeout=120):
    return subprocess.check_output(arguments, text=True, timeout=timeout).strip()


def build(output):
    app = output / "AuthenticationPreview.app"
    app.mkdir()
    sdk = command("xcrun", "--sdk", "iphonesimulator", "--show-sdk-path")
    arch = "arm64" if platform.machine() == "arm64" else "x86_64"
    target = f"{arch}-apple-ios17.4-simulator"
    module = output / "SideSign.swift"
    module.write_text("""import Foundation
public struct ALTAccount: Sendable { public init() {} }
public struct ALTAppleAPISession: Sendable { public init() {} }
public enum DeveloperPortalError: Error {
    case userCancelled
    case accountRepairRequired(url: URL, message: String)
}
""" + progress_source(), encoding="utf-8")
    object_file = output / "SideSign.o"
    command("xcrun", "--sdk", "iphonesimulator", "swiftc", "-swift-version", "6", "-parse-as-library",
            "-sdk", sdk, "-target", target, "-module-name", "SideSign",
            "-emit-module-path", str(output / "SideSign.swiftmodule"), "-emit-module", "-emit-object",
            str(module), "-o", str(object_file))
    production = [
        "AltStore/Authentication/AuthenticationViewController.swift",
        "AltStore/Components/NavigationBar.swift", "AltStore/Components/ToastView.swift",
        "AltStore/Extensions/UIKit+ActivityIndicating.swift",
        "AltStore/Extensions/UIScreen+CompactHeight.swift",
        "AltStore/Extensions/UISpringTimingParameters+Conveniences.swift",
    ]
    command("xcrun", "--sdk", "iphonesimulator", "swiftc", "-swift-version", "5", "-parse-as-library",
            "-sdk", sdk, "-target", target, "-module-name", "SideStore", "-I", str(output),
            *[str(ROOT / name) for name in production],
            str(Path(__file__).parent / "fixtures/AuthenticationPreview.swift"),
            str(object_file), "-o", str(app / "AuthenticationPreview"), timeout=180)
    command("xcrun", "ibtool", "--compile", str(app / "Authentication.storyboardc"),
            "--minimum-deployment-target", "17.4", "--target-device", "iphone", "--target-device", "ipad",
            "--module", "SideStore", str(ROOT / "AltStore/Authentication/Authentication.storyboard"))
    assets = output / "Colors.xcassets"
    assets.mkdir()
    (assets / "Contents.json").write_text('{"info":{"author":"xcode","version":1}}', encoding="utf-8")
    colors = {
        "Primary": ROOT / "AltStore/Core/Resources/Colors.xcassets/Primary.colorset",
        "SettingsBackground": ROOT / "AltStore/Resources/Assets.xcassets/Colors/SettingsBackground.colorset",
        "SettingsHighlighted": ROOT / "AltStore/Resources/Assets.xcassets/Colors/SettingsHighlighted.colorset",
    }
    for name, source in colors.items():
        shutil.copytree(source, assets / (name + ".colorset"))
    command("xcrun", "actool", "--compile", str(app), "--platform", "iphonesimulator",
            "--minimum-deployment-target", "17.4", "--target-device", "iphone", "--target-device", "ipad", str(assets))
    info = {
        "CFBundleIdentifier": BUNDLE, "CFBundleExecutable": "AuthenticationPreview",
        "CFBundleName": "Authentication Preview", "CFBundlePackageType": "APPL",
        "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0", "MinimumOSVersion": "17.4",
        "UIDeviceFamily": [1, 2], "UILaunchScreen": {},
        "UIApplicationSceneManifest": {"UIApplicationSupportsMultipleScenes": False,
            "UISceneConfigurations": {"UIWindowSceneSessionRoleApplication": [
                {"UISceneConfigurationName": "Preview", "UISceneDelegateClassName": "AuthPreviewScene"}]}},
    }
    (app / "Info.plist").write_bytes(plistlib.dumps(info))
    command("codesign", "--force", "--sign", "-", str(app))
    return app


def capture(device, family, style, output):
    print(command("xcrun", "simctl", "launch", "--terminate-running-process", device, BUNDLE, style), flush=True)
    container = Path(command("xcrun", "simctl", "get_app_container", device, BUNDLE, "data")) / "Documents"
    result = container / "result.json"
    deadline = time.monotonic() + 45
    while not result.exists() and time.monotonic() < deadline:
        time.sleep(0.2)
    for path in container.iterdir():
        if path.suffix in {".png", ".json"}:
            shutil.copy2(path, output / f"{family}-{style}-{path.name}")
    if not result.exists():
        log = command("xcrun", "simctl", "spawn", device, "log", "show", "--last", "2m",
                      "--style", "compact", "--predicate", 'process == "AuthenticationPreview"', timeout=30)
        (output / f"{family}-{style}-failure.txt").write_text(log, encoding="utf-8")
        command("xcrun", "simctl", "io", device, "screenshot", str(output / f"{family}-{style}-failure.png"))
        raise RuntimeError("Production login preview did not finish; diagnostics preserved")
    record = json.loads(result.read_text())
    assert record["passed"] and record["cancelled"] == 1, record
    command("xcrun", "simctl", "terminate", device, BUNDLE)
    for path in container.iterdir():
        if path.suffix in {".json", ".png"}:
            path.unlink()
    print(f"Production login layout and lifecycle passed: {family} {style}", flush=True)


def render(app, family, runtime, selected, output):
    device = selected["udid"]
    record = {"device": selected["name"], "runtime": runtime, "status": "started"}
    try:
        if selected["state"] != "Booted":
            command("xcrun", "simctl", "boot", device)
        command("xcrun", "simctl", "bootstatus", device, "-b", timeout=600)
        command("xcrun", "simctl", "install", device, str(app), timeout=300)
        for style in ("light", "dark"):
            capture(device, family, style, output)
        record["status"] = "passed"
    finally:
        (output / f"{family}-environment.json").write_text(json.dumps(record, indent=2), encoding="utf-8")
        subprocess.run(["xcrun", "simctl", "shutdown", device], check=False, timeout=30)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--simulator-tools", type=Path, required=True)
    parser.add_argument("--families", choices=("iPhone", "iPad"), nargs="+", default=("iPhone", "iPad"))
    args = parser.parse_args()
    sys.path.insert(0, str(args.simulator_tools.parent))
    spec = importlib.util.spec_from_file_location("companion_simulators", args.simulator_tools)
    helpers = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(helpers)
    args.output.mkdir(parents=True, exist_ok=True)
    app = build(args.output)
    simulator = Path(command("xcode-select", "-p")) / "Applications/Simulator.app"
    subprocess.run(["open", "-a", str(simulator)], check=True, timeout=30)
    for family, runtime, selected in helpers.simulator_models():
        if family in args.families:
            render(app, family, runtime, selected, args.output)


if __name__ == "__main__":
    main()