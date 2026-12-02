import Foundation

let chinese = Bundle(path: CommandLine.arguments[1])!

// Route the production enum's Foundation lookup to the actual Chinese resource
// bundle so these checks are independent of the CI machine's preferred language.
func NSLocalizedString(_ key: String, comment: String) -> String {
    chinese.localizedString(forKey: key, value: key, table: nil)
}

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
let unrelatedResult = rendered("SideSign.ServerError", 3, unrelated)
precondition(!unrelatedResult.contains("登录已过期") && unrelatedResult.hasSuffix(unrelated),
             "Certificate errors must retain their original detail and not be relabeled as login failures")
let foreign = "Your session has expired. Please log in. (-1)"
precondition(rendered("OtherService", 3, foreign) == foreign,
             "A different service must not receive Apple ID recovery advice")
let adi = "ADI native error (-45061): ADIOTPRequest failed (Device not provisioned (-45061)): -45061"
let localizedADI = rendered("AnisetteKit.AnisetteError", 5, adi)
precondition(localizedADI.contains("设备端 Anisette 未能准备 Apple 登录数据") && localizedADI.contains("-45061"))
precondition(rendered("OtherService", 5, adi) == adi)
let pending = "ADI native error (-45063): ADIProvisioningStart failed (Pending ADI session (-45063)): -45063"
let pendingText = rendered("AnisetteKit.AnisetteError", 5, pending)
precondition(pendingText.contains("初始化会话未正常结束") && pendingText.contains("-45063"))
let rejected = "HTTP error (401): Apple PTM/TK endpoint returned HTTP 401"
precondition(rendered("AnisetteKit.AnisetteError", 5, rejected).contains("Apple 拒绝了设备端 Anisette"))
precondition(rendered("OtherService", 5, rejected) == rejected)
precondition(rendered("SideSign.ServerError", 3, "Apple ID 登录已过期。") == "Apple ID 登录已过期。")

let original = NSError(domain: "SideStore.OperationError", code: 29, userInfo: [
    NSLocalizedDescriptionKey: "You are not signed in.",
    NSLocalizedRecoverySuggestionErrorKey: "保留原配对文件。"
])
precondition(SigningErrorLocalization.message(for: original, bundle: chinese).hasSuffix("\n\n保留原配对文件。"))

let badID = rendered("SideSign.DeveloperPortalError", 7, "The bundle identifier is invalid: 'com.example.test'")
precondition(badID.contains("应用包标识无效") && badID.contains("com.example.test"))
let privateKey = rendered("SideSign.CertificateError", 2, "Failed to import PKCS#12 file: Invalid password")
precondition(privateKey.contains("导入 p12 证书文件失败") && privateKey.contains("Invalid password"))
let server = rendered("SideSign.ServerError", 0, "Invalid server response: missing required key 'profile'\nraw-response")
precondition(server.contains("服务器") && server.contains("profile") && server.contains("raw-response"))
let unknownServer = rendered("SideSign.ServerError", 3, "A new server error (12345)")
precondition(unknownServer.contains("签名服务返回了错误") && unknownServer.contains("12345"))
let certificate = OperationError.certificateExpired(appName: "My 50% App").failureReason!
precondition(certificate.contains("签名证书已过期") && certificate.contains("My 50% App"))
precondition(OperationError.notAuthenticated.failureReason!.contains("尚未登录 Apple ID"))
precondition(OperationError.invalidResponse(reason: "HTTP 500").failureReason!.contains("服务器返回了无效数据：HTTP 500"))
precondition(OperationError.missingAppGroup(name: "group.example").failureReason!.contains("共享应用组“group.example”"))
precondition(OperationError.timedOut.failureReason!.contains("操作超时"))
print("Passed persisted login, expired session, missing bundle, unrelated error, and recovery-message checks")
