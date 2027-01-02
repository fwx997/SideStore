import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// CONSTANTS
    public enum URLs {
        public static let grandSlamAuth = URL(string: "https://example.invalid/login")!
    }
}

// CONFIG

struct AnisetteData {
    let clientInfo = "offline-test"
    var serialNumber = "fixture-serial"
}

struct DeveloperPortal {
    let customHeaders: SideSignHeaders

    // BUILD_REQUEST
}

func verify(_ config: SideSignHeaders, app: String?, bundle: String?, agent: String, serial: String = "fixture-serial") throws {
    let portal = DeveloperPortal(customHeaders: config)
    for operation in ["init", "complete", "apptokens"] {
        let request = try portal.makeAuthenticationRequest(
            parameters: ["o": operation, "cpd": ["svct": "fixture", "X-Apple-I-SRL-NO": serial]],
            anisetteData: AnisetteData(serialNumber: serial)
        )
        precondition(request.url == Constants.URLs.grandSlamAuth && request.httpMethod == "POST")
        precondition(request.value(forHTTPHeaderField: "X-Apple-Client-App-Name") == app)
        precondition(request.value(forHTTPHeaderField: "X-Apple-I-Client-Bundle-Id") == bundle)
        precondition(request.value(forHTTPHeaderField: "X-MMe-Client-Info") == "offline-test")
        precondition(request.value(forHTTPHeaderField: "X-Apple-I-SRL-NO") == serial)
        precondition(request.value(forHTTPHeaderField: "X-Apple-App-Info") == config.grandSlam.authApp)
        precondition(request.value(forHTTPHeaderField: "User-Agent") == agent)
        let plist = try PropertyListSerialization.propertyList(from: request.httpBody!, format: nil)
        let fields = plist as! [String: Any]
        precondition(fields["Header"] as? [String: String] == ["Version": config.grandSlam.headerVersion])
        let params = fields["Request"] as! [String: Any]
        precondition(params["o"] as? String == operation)
        let cpd = params["cpd"] as! [String: String]
        precondition(cpd["capp"] == app && cpd["svct"] == "fixture")
        for name in ["X-Apple-Client-App-Name", "X-Apple-I-Client-Bundle-Id"] {
            precondition(cpd[name] == request.value(forHTTPHeaderField: name))
        }
        precondition(cpd["X-Apple-I-SRL-NO"] == request.value(forHTTPHeaderField: "X-Apple-I-SRL-NO"))
    }
}

let standard = SideSignHeaders()
try verify(standard, app: "SideStore", bundle: "com.SideStore.SideStore", agent: Constants.GrandSlam.userAgent)

let encoder = JSONEncoder()
let decoder = JSONDecoder()
var old = try JSONSerialization.jsonObject(with: encoder.encode(standard)) as! [String: Any]
old["grandSlam"] = ["service": "old", "headerVersion": "1.0", "authApp": "keep", "userAgent": "existing"]
let legacy = try decoder.decode(SideSignHeaders.self, from: JSONSerialization.data(withJSONObject: old))
precondition(legacy.grandSlam.service == "old" && legacy.grandSlam.authApp == "keep")
precondition(legacy.grandSlam.headerVersion == "1.0")
try verify(legacy, app: "SideStore", bundle: "com.SideStore.SideStore", agent: "existing")

var custom = standard
custom.grandSlam.clientAppName = "Fixture"
custom.grandSlam.clientBundleID = "invalid.example.fixture"
let roundTrip = try decoder.decode(SideSignHeaders.self, from: encoder.encode(custom))
precondition(roundTrip == custom)
try verify(roundTrip, app: "Fixture", bundle: "invalid.example.fixture", agent: Constants.GrandSlam.userAgent)
custom.grandSlam.clientAppName = ""
try verify(custom, app: nil, bundle: "invalid.example.fixture", agent: Constants.GrandSlam.userAgent)
custom.grandSlam.clientBundleID = ""
try verify(custom, app: nil, bundle: nil, agent: Constants.GrandSlam.userAgent)

#if canImport(CryptoKit)
import CryptoKit
// REGISTRATION
let first = Data("original".utf8)
let current = Data("same-configuration".utf8)
let stamp = SignInRegistration.digest(current, first)
let before = SignInRegistration(profile: current, stored: first, stamp: nil, interactive: false, configured: nil)
precondition(before.blob == first && before.serial == nil)
let updated = SignInRegistration(profile: current, stored: first, stamp: nil, interactive: true, configured: "0")
precondition(updated.blob == nil && updated.serial == "C02000010000")
for previous in [nil, "", "0", "C02000000000", " C02000000000 "] as [String?] {
    let resolved = SignInRegistration.resolvedSerial(previous)
    precondition(resolved == "C02000010000")
    try verify(standard, app: "SideStore", bundle: "com.SideStore.SideStore", agent: Constants.GrandSlam.userAgent, serial: resolved)
}
precondition(SignInRegistration.resolvedSerial("custom") == "custom")
let previousProfile = Data("previous-configuration".utf8)
let previousStamp = SignInRegistration.digest(previousProfile, first)
let refresh = SignInRegistration(profile: current, stored: first, stamp: previousStamp,
                                 interactive: false, configured: nil, previousProfile: previousProfile)
precondition(refresh.profile == previousProfile && refresh.blob == first && refresh.serial == "C02000000000")
let signingIn = SignInRegistration(profile: current, stored: first, stamp: previousStamp,
                                   interactive: true, configured: nil, previousProfile: previousProfile)
precondition(signingIn.profile == current && signingIn.blob == nil && signingIn.serial == "C02000010000")
let saved = SignInRegistration(profile: current, stored: first, stamp: stamp, interactive: true, configured: nil)
precondition(saved.blob == first && saved.serial == updated.serial)
let changed = SignInRegistration(profile: Data(), stored: first, stamp: stamp, interactive: true, configured: "custom")
precondition(changed.blob == nil && changed.serial == "custom")
let replaced = SignInRegistration(profile: current, stored: Data([42]), stamp: stamp, interactive: true, configured: "")
precondition(replaced.blob == nil && replaced.serial == updated.serial)
#endif
struct ALTAnisetteData {
    var machineID = "field", oneTimePassword = "field", localUserID = "field", routingInfo = "field"
    var deviceID = "field", serialNumber = "serial", clientInfo = "field", clientTime = "field"
    var locale = "field", timeZone = "field"
}
enum DeveloperPortalError: Error { case invalidAnisetteData(cause: String) }
// PREFLIGHT
try SignInPreflight.validate(ALTAnisetteData())
for invalid in [ALTAnisetteData(machineID: "  "), ALTAnisetteData(serialNumber: "0"),
                ALTAnisetteData(clientInfo: "bad\r\nvalue"), ALTAnisetteData(localUserID: "")] {
    do {
        try SignInPreflight.validate(invalid)
        fatalError("invalid sign-in data was accepted")
    } catch DeveloperPortalError.invalidAnisetteData { }
}