import Foundation

/// Translate known signing failures when they are displayed, including saved
/// errors from older builds. Keep the original NSError intact for diagnostics.
enum SigningErrorLocalization {
    static func description(for error: NSError, bundle: Bundle = .main) -> String {
        let original = error.localizedDescription
        let normalized = original.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let key: String

        switch error.domain {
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

        return bundle.localizedString(forKey: key, value: key, table: nil)
    }

    static func message(for error: NSError, bundle: Bundle = .main) -> String {
        let recovery = error.localizedRecoverySuggestion.map {
            bundle.localizedString(forKey: $0, value: $0, table: nil)
        }
        return [description(for: error, bundle: bundle), recovery].compactMap { $0 }.joined(separator: "\n\n")
    }
}
