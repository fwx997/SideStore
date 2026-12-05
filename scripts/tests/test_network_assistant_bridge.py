"""Exercise the real Swift-to-Objective-C helper bridge with asynchronous blocks."""
from pathlib import Path
import os
import platform
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]

HEADER = r'''
#import <Foundation/Foundation.h>
void fixtureConfigure(const char *status, const char *message, BOOL mainQueue);
int fixtureRuns(void);
int fixtureOffers(void);
'''

OBJC = r'''
#import "Fixture.h"
#import <dispatch/dispatch.h>
static NSString *nextStatus;
static NSString *nextMessage;
static BOOL useMainQueue;
static int runCount;
static int offerCount;

void fixtureConfigure(const char *status, const char *message, BOOL mainQueue) {
    nextStatus = [NSString stringWithUTF8String:status];
    nextMessage = message ? [NSString stringWithUTF8String:message] : nil;
    useMainQueue = mainQueue;
}
int fixtureRuns(void) { return runCount; }
int fixtureOffers(void) { return offerCount; }

@interface LCNetworkAssistant : NSObject
+ (void)run:(NSString *)operation completion:(void (^)(NSString *, NSString *))completion;
+ (void)offerInstallation;
@end
@implementation LCNetworkAssistant
+ (void)run:(NSString *)operation completion:(void (^)(NSString *, NSString *))completion {
    NSCAssert([operation isEqualToString:@"check"], @"Unexpected operation");
    runCount += 1;
    NSString *status = nextStatus;
    NSString *message = nextMessage;
    dispatch_queue_t queue = useMainQueue ? dispatch_get_main_queue() : dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0);
    // The caller's stack has returned before Objective-C invokes its copied block.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC), queue, ^{
        @autoreleasepool { completion(status, message); }
    });
}
+ (void)offerInstallation { offerCount += 1; }
@end
'''

SWIFT = r'''
import Foundation

@main
struct NativeNetworkBridgeRegression {
    @MainActor static func main() async throws {
        fixtureConfigure("verified", nil, true)
        try await CombinedMaintenanceSettings.checkNetworkAssistant()
        fixtureConfigure("verified", nil, false)
        try await Task.detached { try await CombinedMaintenanceSettings.checkNetworkAssistant() }.value
        fixtureConfigure("verified", "already available", true)
        try await Task.detached { try await CombinedMaintenanceSettings.checkNetworkAssistant() }.value
        precondition(fixtureRuns() == 3 && fixtureOffers() == 0)

        fixtureConfigure("missing", nil, true)
        do {
            try await CombinedMaintenanceSettings.checkNetworkAssistant()
            preconditionFailure("Missing helper must not report success")
        } catch {
            let value = error as NSError
            precondition(value.domain == "LCNetworkAssistant" && value.code == 1)
            precondition(!value.localizedDescription.isEmpty)
        }
        precondition(fixtureOffers() == 1)
        fixtureConfigure("incompatible", "native callback detail", false)
        do {
            try await Task.detached { try await CombinedMaintenanceSettings.checkNetworkAssistant() }.value
            preconditionFailure("Wrong helper must not report success")
        } catch {
            precondition((error as NSError).localizedDescription == "native callback detail")
        }
        precondition(fixtureRuns() == 5 && fixtureOffers() == 1)
        print("Native dynamic helper calls, delayed copied blocks, nil messages and actor crossings passed")
    }
}
'''


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("swiftc") and shutil.which("clang"),
                     "macOS Swift and Objective-C runtime are required")
class NetworkAssistantBridgeTests(unittest.TestCase):
    def test_dynamic_async_callbacks_in_swift_5_and_6(self):
        source = ROOT / "SideStore/Core/DeviceApi/VPNAppPreferences.swift"
        self.check_source(source, SWIFT)

    @unittest.skipUnless(os.environ.get("SIDEINSTALLER_SOURCE"), "SideInstaller checkout was not supplied")
    def test_sideinstaller_dynamic_async_callbacks_in_swift_5_and_6(self):
        source = Path(os.environ["SIDEINSTALLER_SOURCE"]) / "ios-app/CompanionMaintenanceSettings.swift"
        harness = SWIFT.replace("CombinedMaintenanceSettings.checkNetworkAssistant()",
                                'CompanionMaintenanceSettings.runNetworkAssistant("check")')
        harness = harness.replace('value.domain == "LCNetworkAssistant" && value.code == 1',
                                  'value.domain == "NetworkAssistant" && value.code == 2')
        # SideInstaller is MainActor-isolated; the production host always calls
        # back on the main queue. Keep detached callers, which must hop there.
        harness = harness.replace('nil, false)', 'nil, true)')
        harness = harness.replace('"native callback detail", false)', '"native callback detail", true)')
        self.check_source(source, harness)

    def check_source(self, source, harness_source):
        with tempfile.TemporaryDirectory(prefix="ss-network-bridge-") as name:
            directory = Path(name)
            header = directory / "Fixture.h"
            fixture = directory / "Fixture.m"
            harness = directory / "Harness.swift"
            obj = directory / "Fixture.o"
            header.write_text(HEADER, encoding="utf-8")
            fixture.write_text(OBJC, encoding="utf-8")
            harness.write_text(harness_source, encoding="utf-8")
            if os.environ.get("SS_BRIDGE_DIAGNOSE_NOESCAPE") == "1":
                previous = directory / "PriorNoescape.swift"
                previous.write_text(source.read_text(encoding="utf-8").replace("@escaping Completion", "Completion"), encoding="utf-8")
                source = previous
            target = platform.machine() + "-apple-macos13.0"
            result = subprocess.run(["clang", "-target", target, "-fobjc-arc", "-fblocks", "-c", str(fixture), "-o", str(obj)],
                                    capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            for version in ("5", "6"):
                binary = directory / ("native-bridge-" + version)
                result = subprocess.run(["swiftc", "-target", target, "-swift-version", version, "-parse-as-library",
                                         "-Xfrontend", "-enable-actor-data-race-checks", "-import-objc-header", str(header),
                                         str(source), str(harness), str(obj), "-framework", "Foundation", "-o", str(binary)],
                                        capture_output=True, text=True, timeout=120)
                self.assertEqual(result.returncode, 0, "Swift " + version + ": " + result.stdout + result.stderr)
                result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=20)
                self.assertEqual(result.returncode, 0, "Swift " + version + ": " + result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
