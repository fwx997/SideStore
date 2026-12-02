public enum AnisetteError: Error, Equatable, Sendable {
    case adiError(code: Int32, description: String)
    case readFailure
    case httpError(statusCode: Int, message: String)
}

public struct AnisetteRequestHeaders: Sendable {
    public var clientInfo: String?
    public var userAgent: String?
    public var localUserID: String?
    public var deviceID: String?
    public var locale: String?
    public var timeZone: String?
    public var serialNumber: String?
    public var routingInfo: String?
    public init() {}
    public func with(_ body: (inout AnisetteRequestHeaders) -> Void) -> AnisetteRequestHeaders {
        var headers = self
        body(&headers)
        return headers
    }
}
