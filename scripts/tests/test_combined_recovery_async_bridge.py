"""Run both recovery IMPs against Objective-C that retains their completion blocks."""
from pathlib import Path
import os
import platform
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]

OBJC = r'''
#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
@interface LCRecoveryBackup : NSObject
+ (void)reusePackageWithSHA256:(NSString *)sha256 destination:(NSURL *)destination completion:(void (^)(NSURL *, NSError *))completion;
+ (void)publishAutomaticallyForBuild:(NSString *)build packageRevision:(NSString *)revision completion:(void (^)(BOOL, NSError *))completion;
@end
@implementation LCRecoveryBackup
+ (void)reusePackageWithSHA256:(NSString *)sha256 destination:(NSURL *)destination completion:(void (^)(NSURL *, NSError *))completion {
    NSCAssert([sha256 isEqualToString:@"fixture-hash"], @"Wrong SHA");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        @autoreleasepool { completion(destination, nil); }
    });
}
+ (void)publishAutomaticallyForBuild:(NSString *)build packageRevision:(NSString *)revision completion:(void (^)(BOOL, NSError *))completion {
    NSCAssert([revision isEqualToString:@"fixture-revision"], @"Wrong revision");
    BOOL fail = [build isEqualToString:@"failure"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        @autoreleasepool { completion(!fail, fail ? [NSError errorWithDomain:@"fixture" code:2 userInfo:nil] : nil); }
    });
}
@end
'''

SWIFT = r'''
import Foundation
final class FixtureBundle: @unchecked Sendable {
    let fileURL = URL(fileURLWithPath: "/fixture/LiveContainer.app")
    let buildVersion = "fixture-build"
}
final class InstallAppOperationContext: @unchecked Sendable {
    var targetsRunningStore = true
    var shouldUseRunningStoreBundle = false
    var recoveryUpdateCaptured = false
    var recoveryUpdateSaved = false
    var recoveryPackageURL: URL?
    var ipaURL: URL?
    var targetAppBundle: FixtureBundle?
}
@main struct RecoveryAsyncBridgeRegression {
    @MainActor static func main() async throws {
        let expected = URL(fileURLWithPath: "/fixture/Complete.zip")
        if CommandLine.arguments[1] == "reuse" {
            let actual = try await Task.detached {
                try await CombinedRecoveryBackup.reusablePackage(sha256: "fixture-hash", destination: expected)
            }.value
            precondition(actual == expected)
        } else {
            let saved = try await CombinedRecoveryBackup.publishAutomatically(build: "fixture-build", revision: "fixture-revision")
            precondition(saved)
            do {
                _ = try await CombinedRecoveryBackup.publishAutomatically(build: "failure", revision: "fixture-revision")
                preconditionFailure("Asynchronous failure must propagate")
            } catch { precondition((error as NSError).code == 2) }
        }
        print("Asynchronously retained recovery completion passed")
    }
}
'''


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("swiftc") and shutil.which("clang"),
                     "macOS Objective-C and Swift are required")
class CombinedRecoveryAsyncBridgeTests(unittest.TestCase):
    def test_reuse_and_publish_callbacks_outlive_the_imp_call(self):
        production = ROOT / "SideStore/Core/Operations/CombinedRecoveryBackup.swift"
        with tempfile.TemporaryDirectory(prefix="ss-recovery-async-") as name:
            directory = Path(name)
            target = platform.machine() + "-apple-macos13.0"
            fixture, harness, obj = directory / "Fixture.m", directory / "Harness.swift", directory / "Fixture.o"
            fixture.write_text(OBJC, encoding="utf-8")
            harness.write_text(SWIFT, encoding="utf-8")
            subprocess.run(["clang", "-target", target, "-fobjc-arc", "-fblocks", "-c", str(fixture), "-o", str(obj)],
                           check=True, timeout=60)
            source = production
            if os.environ.get("SS_BRIDGE_DIAGNOSE_NOESCAPE") == "1":
                source = directory / "PriorNoescape.swift"
                source.write_text(production.read_text(encoding="utf-8").replace("@escaping Completion", "Completion"), encoding="utf-8")
            for version in ("5", "6"):
                binary = directory / ("recovery-async-" + version)
                result = subprocess.run(["swiftc", "-target", target, "-swift-version", version, "-parse-as-library",
                                         "-Xfrontend", "-enable-actor-data-race-checks", str(source), str(harness), str(obj),
                                         "-framework", "Foundation", "-o", str(binary)],
                                        capture_output=True, text=True, timeout=120)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                for scenario in ("reuse", "publish"):
                    result = subprocess.run([str(binary), scenario], capture_output=True, text=True, timeout=20)
                    self.assertEqual(result.returncode, 0, "Swift " + version + " " + scenario + ": " + result.stdout + result.stderr)


if __name__ == "__main__": unittest.main()
