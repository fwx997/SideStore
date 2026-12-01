import Foundation

let chinese = Bundle(path: CommandLine.arguments[1])!

func rendered(_ domain: String, _ code: Int, _ text: String) -> String {
    let error = NSError(domain: domain, code: code, userInfo: [NSLocalizedDescriptionKey: text])
    let result = SigningErrorLocalization.message(for: error, bundle: chinese)
    precondition(error.domain == domain && error.code == code && error.localizedDescription == text,
                 "Presentation must preserve the original error for diagnostics")
    return result
}

for code in [29, 30] {
    let text = rendered("SideStore.OperationError", code, "You are not signed in.")
    precondition(text.contains("尚未登录 Apple ID") && text.contains("设置"))
}

for text in ["Your session has expired. Please log in.",
             "Your session has expired. Please log in. (-1)",
             "Your session has expired. Please log in. (-20209)"] {
    let translated = rendered("SideSign.ServerError", 3, text)
    precondition(translated.contains("Apple ID 登录已过期") && translated.contains("保留签名证书"))
    precondition(!translated.contains("Your session"))
}

let missing = rendered("SideStore.OperationError", 9,
    "Invalid parameters: \nFetchProvisioningProfilesOperation: context.targetAppBundle is nil")
precondition(missing.contains("无法读取续签所需的应用文件") && !missing.contains("targetAppBundle"))

let unrelated = "The certificate for 应用甲 has expired."
precondition(rendered("SideSign.ServerError", 3, unrelated) == unrelated,
             "Certificate errors must not be relabeled as login failures")
let foreign = "Your session has expired. Please log in. (-1)"
precondition(rendered("OtherService", 3, foreign) == foreign,
             "A different service must not receive Apple ID recovery advice")
precondition(rendered("SideSign.ServerError", 3, "Apple ID 登录已过期。") == "Apple ID 登录已过期。")

let original = NSError(domain: "SideStore.OperationError", code: 29, userInfo: [
    NSLocalizedDescriptionKey: "You are not signed in.",
    NSLocalizedRecoverySuggestionErrorKey: "保留原配对文件。"
])
precondition(SigningErrorLocalization.message(for: original, bundle: chinese).hasSuffix("\n\n保留原配对文件。"))
print("Passed persisted login, expired session, missing bundle, unrelated error, and recovery-message checks")
