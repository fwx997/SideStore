//
//  AnisetteProvider.swift
//  SideStore
//
//  Created by Magesh K on 8/9/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation
import SideSign

enum AnisetteProvider {
    static func fetch(handler: AnisetteServerHandler? = nil) async throws -> ALTAnisetteData {
        if UserDefaults.standard.useOnDeviceAnisette {
            debugLog("[AnisetteProvider] Fetching anisette via On-Device Anisette (ODA)...")
            return try await OnDeviceAnisetteManager.shared.fetchAnisetteData()
        } else {
            debugLog("[AnisetteProvider] Fetching anisette via remote server...")
            return try await fetchRemote(handler: handler)
        }
    }

    static func fetchRemote(handler: AnisetteServerHandler? = nil, ignoreStoredBlob: Bool = false) async throws -> ALTAnisetteData {
        let serverUrlStrings = await AnisetteServersManager.shared.getActiveServerURLs()
        let servers = serverUrlStrings.compactMap { URL(string: $0) }
        guard !servers.isEmpty else {
            throw AnisetteError.noServersConfigured
        }

        let rotation = AnisetteRotation.shared
        let interactive = AnisetteSignIn.current != nil
        var routes = rotation.candidates(servers, signingIn: interactive)
        if routes.count > 1 { Task(priority: .utility) { await AnisetteAvailability.checkFailures() } }
        let provider = SideSign.AnisetteDataManager.shared
        let (identifier, headers, registration) = await AnisetteConfigManager.shared.prepareRegistration(
            local: false, ignoreStored: ignoreStoredBlob
        )
        // The upstream cache keys on server and UUID alone, even after a profile change.
        if interactive || ignoreStoredBlob { provider.clearCache() }
        defer { if interactive { provider.clearCache() } }

        var lastError: Error?
        while let route = try await AnisetteAvailability.next(&routes, preferFirst: lastError == nil) {
            try Task.checkCancellation()
            guard rotation.current(route) else { throw CancellationError() }
            guard let server = URL(string: route.address) else { continue }
            do {
                let (data, blob) = try await provider.fetchAnisetteDataWithFailover(
                    servers: [server],
                    identifier: identifier,
                    existingAdiBlob: registration.blob,
                    headers: headers,
                    onError: { error in
                        try await handleServerError(error, handler: handler)
                    }
                )
                try Task.checkCancellation()
                guard rotation.current(route) else { throw CancellationError() }
                rotation.fetched(route)
                AnisetteReceipt.current?.route = route
                if let blob { await registration.accept(blob) }
                return data
            } catch {
                try Task.checkCancellation()
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
                lastError = error
                rotation.failed(route)
            }
        }
        try Task.checkCancellation()
        throw lastError ?? AnisetteError.allServersFailed
    }

    private static func handleServerError(_ error: Error, handler: AnisetteServerHandler?) async throws -> Bool {
        guard let anisetteError = error as? SideSign.AnisetteError,
              case .outdatedV1Server(let serverURL, _) = anisetteError else { return false }
        if UserDefaults.standard.defaultServerURL == serverURL.absoluteString { return true }
        guard let handler else { return false }
        let shouldContinue = try await handler.warnOutdatedAnisetteServer()
        if shouldContinue { UserDefaults.standard.defaultServerURL = serverURL.absoluteString }
        return shouldContinue
    }
}