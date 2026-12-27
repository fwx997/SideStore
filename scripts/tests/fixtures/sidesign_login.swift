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
}

struct DeveloperPortal {
    let customHeaders: SideSignHeaders

    // BUILD_REQUEST
}

func verify(_ config: SideSignHeaders, app: String?, bundle: String?, agent: String) throws {
    let portal = DeveloperPortal(customHeaders: config)
    for operation in ["init", "complete", "apptokens"] {
        let request = try portal.makeAuthenticationRequest(
            parameters: ["o": operation], anisetteData: AnisetteData()
        )
        precondition(request.url == Constants.URLs.grandSlamAuth && request.httpMethod == "POST")
        precondition(request.value(forHTTPHeaderField: "X-Apple-Client-App-Name") == app)
        precondition(request.value(forHTTPHeaderField: "X-Apple-I-Client-Bundle-Id") == bundle)
        precondition(request.value(forHTTPHeaderField: "X-MMe-Client-Info") == "offline-test")
        precondition(request.value(forHTTPHeaderField: "User-Agent") == agent)
        let plist = try PropertyListSerialization.propertyList(from: request.httpBody!, format: nil)
        let fields = plist as! [String: [String: String]]
        precondition(fields["Header"] == ["Version": config.grandSlam.headerVersion])
        precondition(fields["Request"] == ["o": operation])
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