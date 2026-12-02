import Foundation

public enum NativeFixture {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var next: UInt32 = 0
    nonisolated(unsafe) private static var ended: [UInt32] = []
    nonisolated(unsafe) private static var cancelled: [UInt32] = []

    public static func start() -> UInt32 { lock.withLock { next += 1; return next } }
    public static func end(_ session: UInt32) { lock.withLock { ended.append(session) } }
    public static func cancel(_ session: UInt32) { lock.withLock { cancelled.append(session) } }
    public static var cancellations: [UInt32] { lock.withLock { cancelled } }
    public static var completions: [UInt32] { lock.withLock { ended } }
}

public func cancel_provision_c(_ library: String, _ directory: String, _ identifier: [UInt8], _ session: UInt32) -> Int32 {
    precondition(library == "/fixture/libs" && directory == "/fixture/provisioning" && identifier == [1, 2, 3])
    NativeFixture.cancel(session)
    return 0
}
public func cancel_provision_uc(_ library: String, _ directory: String, _ identifier: [UInt8], _ session: UInt32) -> Int32 {
    cancel_provision_c(library, directory, identifier, session)
}
