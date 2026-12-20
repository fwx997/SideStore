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
              let url = URL(string: route.address), url.scheme == "https",
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.port == nil, url.path.isEmpty || url.path == "/",
              let host = url.host, host.contains("."), !host.hasSuffix(".local"),
              host.last?.isLetter == true else { return }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 8
        let client = URLSession(configuration: config, delegate: Direct(), delegateQueue: nil)
        defer { client.invalidateAndCancel() }
        let metadata = url.appendingPathComponent("v3/client_info")
        for _ in 0..<2 {
            guard !Task.isCancelled, !UserDefaults.standard.disableAnisetteRotation,
                  (try? await available(metadata, via: client)) == true else { return }
        }
        AnisetteRotation.shared.recovered(route, since: start)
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