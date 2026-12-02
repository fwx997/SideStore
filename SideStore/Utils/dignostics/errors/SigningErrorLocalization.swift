import Foundation

/// Translate known signing failures when they are displayed, including saved
/// errors from older builds. Keep the original NSError intact for diagnostics.
enum SigningErrorLocalization {
    static func description(for error: NSError, bundle: Bundle = .main) -> String {
        let original = error.localizedDescription
        let normalized = original.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let key: String

        switch error.domain {
        case "AnisetteKit.AnisetteError" where normalized.hasPrefix("ADI native error (-45061):"):
            key = "Device Anisette could not prepare Apple sign-in data (-45061). Retry with a working internet connection. If it still fails, turn off On-Device Anisette in SideStore settings, reopen SideStore, and try again."
        case "AnisetteKit.AnisetteError" where normalized.hasPrefix("ADI native error (-45063):"):
            key = "The previous on-device Anisette provisioning session did not finish (-45063). Close and reopen SideStore, then retry. Signing certificates are preserved."
        case "AnisetteKit.AnisetteError" where normalized == "HTTP error (401): Apple PTM/TK endpoint returned HTTP 401":
            key = "Apple rejected the on-device Anisette provisioning request (HTTP 401). Try a configured remote Anisette server."
        case "SideSign.ServerError" where normalized.range(
            of: #"^Your session has expired\. Please log in\.(?: \(-?\d+\))?$"#,
            options: [.regularExpression, .caseInsensitive]) != nil:
            key = "Your Apple ID session has expired. Open Settings in SideStore and sign in again with the same Apple ID, then retry. If you sign out first, keep the signing certificate."
        case "SideStore.OperationError", "AltStore.OperationError":
            if normalized == "Invalid parameters: FetchProvisioningProfilesOperation: context.targetAppBundle is nil" {
                key = "The app files needed for refresh could not be read. Open the app and retry. If this keeps happening, update the combined app or re-sign the affected app in SideStore."
            } else {
                key = normalized == "You are not signed in." ? normalized : original
            }
        default:
            key = original
        }

        let translated = localizedText(key, bundle: bundle)
        if translated == original, error.domain.hasPrefix("SideSign."),
           original.range(of: #"\p{Han}"#, options: .regularExpression) == nil {
            let explanation = "The signing service returned an error. Original details:"
            return bundle.localizedString(forKey: explanation, value: explanation, table: nil) + "\n" + original
        }
        return translated
    }

    static func message(for error: NSError, bundle: Bundle = .main) -> String {
        let recovery = error.localizedRecoverySuggestion.map {
            localizedText($0, bundle: bundle)
        }
        return [description(for: error, bundle: bundle), recovery].compactMap { $0 }.joined(separator: "\n\n")
    }

    static func localizedText(_ text: String, bundle: Bundle = .main) -> String {
        let exact = bundle.localizedString(forKey: text, value: text, table: nil)
        if exact != text { return exact }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for (key, expression) in templates {
            guard let match = expression.firstMatch(in: text, range: range) else { continue }
            let arguments: [CVarArg] = (1..<match.numberOfRanges).compactMap {
                Range(match.range(at: $0), in: text).map { String(text[$0]) }
            }
            let translated = bundle.localizedString(forKey: key, value: key, table: nil)
            return String(format: translated, arguments: arguments)
        }
        return text
    }

    private static let templates: [(String, NSRegularExpression)] = formatKeys.compactMap { key in
        let pattern = "^" + key.components(separatedBy: "%@").map(NSRegularExpression.escapedPattern(for:)).joined(separator: "(.*?)") + "$"
        guard let expression = try? NSRegularExpression(pattern: pattern, options: .dotMatchesLineSeparators) else { return nil }
        return (key, expression)
    }

    private static let formatKeys: [String] = [
        "The provided parameters are invalid: %@",
        "The certificate request is invalid: %@",
        "There is no certificate with serial number '%@' for this team.",
        "The App ID name contains invalid characters: '%@'",
        "The bundle identifier is invalid: '%@'",
        "Bundle identifier unavailable: %@",
        "There is no App ID with identifier '%@' on this team.",
        "Maximum App ID limit reached: %@",
        "The app group is invalid: '%@'",
        "App group does not exist: '%@'",
        "The identifier for the requested provisioning profile is invalid: '%@'",
        "Could not find provisioning profile with identifier '%@'.",
        "Authentication handshake failed: %@",
        "Invalid anisette data: %@",
        "Maximum number of certificates reached: %@",
        "Invalid server response: %@\n%@",
        "Invalid server response: unparseable format\n%@",
        "Invalid server response: missing required key '%@'\n%@",
        "The app is invalid: %@",
        "The provided path does not contain an app bundle: %@",
        "The app is missing its Info.plist: %@",
        "Could not find matching provisioning profile for bundle identifier '%@'.",
        "Failed to generate certificate request: %@",
        "Failed to import PKCS#12 file: %@",
        "Failed to export PKCS#12 file: %@",
        "Failed to decrypt PKCS#12 file: %@",
        "Invalid certificate data: %@"
    ]
}
