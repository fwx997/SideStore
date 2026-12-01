public enum AnisetteError: Error, Equatable, Sendable {
    case adiError(code: Int32, description: String)
    case readFailure
}

public struct AnisetteRequestHeaders: Sendable {
    public init() {}
}
