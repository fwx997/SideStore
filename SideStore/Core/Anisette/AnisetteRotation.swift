import Foundation

/// Keep transport health separate from the server that actually renewed a profile.
final class AnisetteRotation: @unchecked Sendable {
    static let shared = AnisetteRotation(defaults: .standard)

    struct Route: Sendable {
        let address: String
        let revision: Int
        let rotating: Bool
    }

    private struct Failure {
        var count: Int
        var until: TimeInterval
    }

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var failures: [String: Failure] = [:]
    private var nextProbe: [String: TimeInterval] = [:]
    private var revision = 0
    private static let selected = "menuAnisetteURL"
    private static let disabled = "disableAnisetteRotation"

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    static func validMetadata(_ data: Data) -> Bool {
        guard data.count <= 8192,
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = fields["client_info"] as? String, info.contains("com.apple.AuthKit/"),
              let agent = fields["user_agent"] as? String else { return false }
        return [info, agent].allSatisfy {
            (1...512).contains($0.utf8.count) && !$0.trimmingCharacters(in: .whitespaces).isEmpty
                && $0.utf8.allSatisfy { (32...126).contains($0) }
        }
    }

    func select(_ address: String) {
        lock.withLock {
            revision &+= 1
            defaults.set(address, forKey: Self.selected)
            failures.removeValue(forKey: address)
        }
    }

    func setRotation(_ enabled: Bool) {
        lock.withLock {
            revision &+= 1
            defaults.set(!enabled, forKey: Self.disabled)
        }
    }

    func candidates(_ urls: [URL], now: TimeInterval = Date().timeIntervalSince1970) -> [Route] {
        lock.withLock {
            var seen = Set<String>()
            let active = urls.map(\.absoluteString).filter { seen.insert($0).inserted }
            guard !active.isEmpty else { return [] }
            let selected = defaults.string(forKey: Self.selected) ?? ""
            let start = active.firstIndex(of: selected) ?? 0
            if defaults.bool(forKey: Self.disabled) {
                return [Route(address: active[start], revision: revision, rotating: false)]
            }
            // A manual pick or a completed renewal sets the starting address, never a metadata response.
            let ordered = Array(active[start...]) + Array(active[..<start])
            let waiting = Set(ordered.filter { (failures[$0]?.until ?? 0) > now })
            let ranked = ordered.filter { !waiting.contains($0) } + ordered.filter { waiting.contains($0) }
            return ranked.map { Route(address: $0, revision: revision, rotating: true) }
        }
    }

    func failed(_ route: Route, now: TimeInterval = Date().timeIntervalSince1970) {
        lock.withLock {
            guard route.rotating, route.revision == revision else { return }
            let count = min(2, (failures[route.address]?.count ?? 0) + 1)
            failures[route.address] = Failure(count: count, until: count == 2 ? now + 600 : 0)
        }
    }

    func fetched(_ route: Route) {
        lock.withLock {
            guard route.revision == revision else { return }
            failures.removeValue(forKey: route.address)
        }
    }

    func renewed(_ route: Route) {
        lock.withLock {
            guard route.revision == revision, route.rotating, !defaults.bool(forKey: Self.disabled) else { return }
            defaults.set(route.address, forKey: Self.selected)
            failures.removeValue(forKey: route.address)
        }
    }

    // Only an already-failing active server can be probed. Never delay a signing request.
    func probeTarget(_ active: [String], now: TimeInterval = Date().timeIntervalSince1970) -> Route? {
        lock.withLock {
            guard !defaults.bool(forKey: Self.disabled) else { return nil }
            guard let address = active.first(where: {
                guard let until = failures[$0]?.until else { return false }
                return until > now && until - now <= 480 && (nextProbe[$0] ?? 0) <= now
            }) else { return nil }
            nextProbe[address] = now + 7200
            return Route(address: address, revision: revision, rotating: true)
        }
    }

    func recovered(_ route: Route, since start: TimeInterval) {
        lock.withLock {
            guard route.revision == revision, let failure = failures[route.address],
                  failure.until <= start + 600 else { return }
            failures.removeValue(forKey: route.address)
        }
    }
}

/// A single coalesced session can serve several apps. Pass its origin to each caller.
final class AnisetteReceipt: @unchecked Sendable {
    @TaskLocal static var current: AnisetteReceipt?
    private let lock = NSLock()
    private var value: AnisetteRotation.Route?
    var route: AnisetteRotation.Route? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

final class RenewalServers: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Set<String>()
    private var routes = [String: AnisetteRotation.Route]()

    func begin(_ identifiers: [String]) {
        lock.withLock {
            pending = Set(identifiers)
            routes.removeAll()
        }
    }

    func issued(_ route: AnisetteRotation.Route?, for identifier: String) {
        lock.withLock {
            guard pending.contains(identifier) else { return }
            routes[identifier] = route
        }
    }

    func finish(_ identifier: String, success: Bool, rotation: AnisetteRotation = .shared) {
        let route = lock.withLock {
            pending.remove(identifier)
            return routes.removeValue(forKey: identifier)
        }
        if success, let route { rotation.renewed(route) }
    }
}