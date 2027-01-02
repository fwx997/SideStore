//
//  AnisetteProvider.swift
//  SideStore
//
//  Created by Magesh K on 8/9/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation
import SideSign

// Screen the generated sign-in data before selecting a route. Only Apple's normal
// init response can validate the account. Never replay a password or a 2FA code.
enum SignInPreflight {
    static func validate(_ data: ALTAnisetteData) throws {
        let fields = [data.machineID, data.oneTimePassword, data.localUserID, data.routingInfo,
                      data.deviceID, data.serialNumber, data.clientInfo, data.clientTime, data.locale, data.timeZone]
        let invalid = fields.contains { value in
            value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                value.rangeOfCharacter(from: .controlCharacters) != nil
        }
        guard !invalid, data.serialNumber.trimmingCharacters(in: .whitespaces) != "0" else {
            throw DeveloperPortalError.invalidAnisetteData(cause: "Invalid sign-in metadata")
        }
    }
}

enum AnisetteProvider {
    static func fetch(handler: AnisetteServerHandler? = nil) async throws -> ALTAnisetteData {
        if UserDefaults.standard.useOnDeviceAnisette {
            await AuthenticationProgress.report(.preparingLocalData)
            debugLog("[AnisetteProvider] Fetching anisette via On-Device Anisette (ODA)...")
            let local = try await OnDeviceAnisetteManager.shared.fetchAnisetteData()
            if AnisetteSignIn.current != nil { try SignInPreflight.validate(local) }
            return local
        } else {
            debugLog("[AnisetteProvider] Fetching anisette via remote server...")
            return try await fetchRemote(handler: handler)
        }
    }

    static func fetchRemote(handler: AnisetteServerHandler? = nil, ignoreStoredBlob: Bool = false) async throws -> ALTAnisetteData {
        let serverUrlStrings = await AnisetteServersManager.shared.getActiveServerURLs()
        let servers = serverUrlStrings.compactMap { URL(string: $0) }
        let rotation = AnisetteRotation.shared
        let interactive = AnisetteSignIn.current != nil
        var routes = rotation.candidates(servers, signingIn: interactive)
        let initialRoute = routes.first
        if routes.count > 1 { Task(priority: .utility) { await AnisetteAvailability.checkFailures() } }
        let provider = SideSign.AnisetteDataManager.shared
        let (identifier, headers, registration) = await AnisetteConfigManager.shared.prepareRegistration(
            local: false, ignoreStored: ignoreStoredBlob
        )
        // The upstream cache keys on server and UUID alone, even after a profile change.
        if interactive || ignoreStoredBlob { provider.clearCache() }
        defer { if interactive { provider.clearCache() } }

        var lastError: Error?
        var refreshedDirectory = false
        var routeNumber = 0
        while true {
            guard let route = try await AnisetteAvailability.next(&routes, preferFirst: lastError == nil) else {
                guard !refreshedDirectory else { break }
                refreshedDirectory = true
                routes = try await AnisetteAvailability.refreshedRoutes(
                    excluding: Set(serverUrlStrings), signingIn: interactive, initial: initialRoute
                )
                continue
            }
            try Task.checkCancellation()
            guard rotation.current(route) else { throw CancellationError() }
            guard let server = URL(string: route.address) else { continue }
            routeNumber += 1
            await AuthenticationProgress.report(.preparingRemoteData(routeNumber))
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
                if interactive { try SignInPreflight.validate(data) }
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
        throw lastError ?? (servers.isEmpty ? AnisetteError.noServersConfigured : AnisetteError.allServersFailed)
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