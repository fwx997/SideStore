import Foundation

/// A metadata response can end a cooldown early. It cannot establish a successful renewal.
enum AnisetteAvailability {
    private final class Direct: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func checkFailures() async {
        let manager = AnisetteServersManager.shared
        let source = UserDefaults.standard.menuAnisetteList
        guard !UserDefaults.standard.disableAnisetteRotation,
              source.isEmpty || source == AnisetteServersManager.defaultSource,
              !(await manager.isOfflineMode) else { return }
        let active = await manager.getActiveServerURLs()
        let start = Date().timeIntervalSince1970
        guard let route = AnisetteRotation.shared.probeTarget(active, now: start),
              let metadata = endpoint(route) else { return }
        let client = makeClient()
        defer { client.invalidateAndCancel() }
        for _ in 0..<2 {
            guard !Task.isCancelled, !UserDefaults.standard.disableAnisetteRotation,
                  (try? await available(metadata, via: client)) == true else { return }
        }
        AnisetteRotation.shared.recovered(route, since: start)
    }

    private static func endpoint(_ route: AnisetteRotation.Route) -> URL? {
        guard let url = URL(string: route.address), url.scheme == "https",
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.port == nil, url.path.isEmpty || url.path == "/",
              let host = url.host, host.contains("."), !host.hasSuffix(".local"),
              host.last?.isLetter == true else { return nil }
        return url.appendingPathComponent("v3/client_info")
    }

    private static func makeClient() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 3
        let client = URLSession(configuration: config, delegate: Direct(), delegateQueue: nil)
        return client
    }

    static func next(_ routes: inout [AnisetteRotation.Route], preferFirst: Bool) async throws -> AnisetteRotation.Route? {
        guard let first = routes.first else { return nil }
        let manager = AnisetteServersManager.shared
        let source = UserDefaults.standard.menuAnisetteList
        let rotation = AnisetteRotation.shared
        guard first.rotating, !rotation.recentlyReady(first),
              source.isEmpty || source == AnisetteServersManager.defaultSource,
              !(await manager.isOfflineMode) else { return routes.removeFirst() }

        let client = makeClient()
        defer { client.invalidateAndCancel() }
        let check: @Sendable (AnisetteRotation.Route) async -> Bool = { route in
            guard let url = endpoint(route) else { return true } // Only the normal fetch handles custom addresses.
            return (try? await available(url, via: client)) == true
        }
        if preferFirst {
            let preferred = routes.removeFirst()
            if await check(preferred) { return preferred }
            try Task.checkCancellation()
            rotation.failed(preferred)
        }
        let (winner, rejected) = try await AnisetteRotation.firstReady(routes, check: check)
        for route in routes where rejected.contains(route.address) { rotation.failed(route) }
        routes.removeAll { rejected.contains($0.address) || $0.address == winner?.address }
        return winner
    }

    static func refreshedRoutes(excluding attempted: Set<String>, signingIn: Bool,
                                initial: AnisetteRotation.Route?) async throws -> [AnisetteRotation.Route] {
        try Task.checkCancellation()
        let manager = AnisetteServersManager.shared
        let source = UserDefaults.standard.menuAnisetteList
        guard !UserDefaults.standard.disableAnisetteRotation,
              source.isEmpty || source == AnisetteServersManager.defaultSource,
              !(await manager.isOfflineMode) else { return [] }
        let rotation = AnisetteRotation.shared
        if let initial, !rotation.current(initial) { throw CancellationError() }
        await manager.syncOnFailureIfNeeded()
        try Task.checkCancellation()
        if let initial, !rotation.current(initial) { throw CancellationError() }
        let urls = await manager.getActiveServerURLs().filter { !attempted.contains($0) }
        return rotation.candidates(urls.compactMap(URL.init(string:)), signingIn: signingIn)
    }

    private static func available(_ url: URL, via client: URLSession) async throws -> Bool {
        let (bytes, response) = try await client.bytes(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.expectedContentLength <= 8192 else { return false }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 8192 else { return false }
            data.append(byte)
        }
        return AnisetteRotation.validMetadata(data)
    }
}