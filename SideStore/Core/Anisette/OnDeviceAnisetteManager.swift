//
//  OnDeviceAnisetteManager.swift
//  SideStore
//
//  Created by Magesh K on 18/08/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation
import AnisetteKit
import SideSign

public actor OnDeviceAnisetteManager {
    public static let shared = OnDeviceAnisetteManager()

    private let provider: AnisetteDataManager
    private var fetchInProgress = false
    private var waitingFetches: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []
    private var rejectedLocalProvisioning: Error?
    private var remoteNeedsProvisioning = true

    private init() {
        let baseDir: URL?
        if let sharedDir = FileManager.default.altstoreSharedDirectory {
            baseDir = sharedDir.appendingPathComponent(AppConstants.Anisette.hiddenBaseDirectoryName, isDirectory: true)
        } else {
            baseDir = FileManager.default.applicationSupportDirectory
                .appendingPathComponent(AppConstants.Anisette.appSupportSubdirectory, isDirectory: true)
                .appendingPathComponent(AppConstants.Anisette.hiddenBaseDirectoryName, isDirectory: true)
        }
        self.provider = AnisetteDataManager(baseDirectory: baseDir)
    }

    public nonisolated var baseAnisetteDirectory: URL? {
        provider.baseAnisetteDirectory
    }

    public nonisolated var librariesDirectory: URL? {
        provider.libsDir
    }

    public nonisolated var provisioningDirectory: URL? {
        provider.provisioningDir
    }

    public func isReady() async -> Bool {
        provider.isReady()
    }

    public func fetchAnisetteData() async throws -> ALTAnisetteData {
        // The native provider writes below the device identifier's provisioning
        // directory. Serialize those writes without reusing one-time passwords.
        try await acquireFetch()
        defer { releaseFetch() }
        try Task.checkCancellation()
        return try await generateAnisetteData()
    }

    private func acquireFetch() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                guard fetchInProgress else {
                    fetchInProgress = true
                    continuation.resume()
                    return
                }
                waitingFetches.append((id, continuation))
            }
        } onCancel: {
            Task { await self.cancelWaitingFetch(id) }
        }
    }

    private func cancelWaitingFetch(_ id: UUID) {
        guard let index = waitingFetches.firstIndex(where: { $0.id == id }) else { return }
        waitingFetches.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    private func releaseFetch() {
        guard !waitingFetches.isEmpty else {
            fetchInProgress = false
            return
        }
        waitingFetches.removeFirst().continuation.resume()
    }

    private func generateAnisetteData() async throws -> ALTAnisetteData {
        if rejectedLocalProvisioning != nil { return try await fetchRemoteAfterRejection() }
        do {
            return try await generateLocalAnisetteData()
        } catch {
            try Task.checkCancellation()
            guard Self.canRecoverRemotely(error) else { throw error }
            rejectedLocalProvisioning = error
            debugLog("[OnDeviceAnisetteManager] Native provisioning was rejected. Trying the configured remote servers.")
            return try await fetchRemoteAfterRejection()
        }
    }

    private func fetchRemoteAfterRejection() async throws -> ALTAnisetteData {
        await AuthenticationProgress.report(.remoteFallback)
        do {
            let result = try await AnisetteProvider.fetchRemote(ignoreStoredBlob: remoteNeedsProvisioning)
            remoteNeedsProvisioning = false
            return result
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            let description = NSLocalizedString("On-device Anisette and the configured remote servers could not prepare Apple sign-in data. On-device error: %@\nRemote error: %@", comment: "")
            throw NSError(domain: "SideStore.AnisetteFallback", code: 1, userInfo: [
                NSLocalizedDescriptionKey: String(format: description, rejectedLocalProvisioning?.localizedDescription ?? "", error.localizedDescription),
                NSUnderlyingErrorKey: error
            ])
        }
    }

    static func canRecoverRemotely(_ error: Error) -> Bool {
        switch error {
        case AnisetteKit.AnisetteError.httpError(let status, let message):
            return status == 401 && message == "Apple PTM/TK endpoint returned HTTP 401"
        case AnisetteKit.AnisetteError.adiError(let code, _):
            return code == -45_061 || code == -45_063
        default:
            return false
        }
    }

    private func generateLocalAnisetteData() async throws -> ALTAnisetteData {
        debugLog("[OnDeviceAnisetteManager] [Fetch] Fetching on-device Anisette headers...")

        let (identifierUUID, headers, registration) = await AnisetteConfigManager.shared.prepareRegistration(local: true)
        let existingAdiPbData = registration.blob
        if let decoded = existingAdiPbData {
            debugLog("[OnDeviceAnisetteManager] [Fetch] Reusing existing adi.pb from Keychain (\(decoded.count) bytes)")
        } else {
            debugLog("[OnDeviceAnisetteManager] [Fetch] No existing adi.pb in Keychain -> local in-memory provisioning will be performed")
        }

        let sourceURLString = UserDefaults.standard.menuAnisetteList.isEmpty ? AnisetteServersManager.defaultSource : UserDefaults.standard.menuAnisetteList
        let sourceURL = URL(string: sourceURLString) ?? AppConstants.Anisette.defaultODAMetadataURL
        let fallbackURL = AppConstants.Anisette.defaultODAMetadataURL

        let mode = AnisetteMode.remoteODA(sourceURL: sourceURL, fallbackURL: fallbackURL)

        let (anisetteData, newAdiPb) = try await Self.fetchWithProvisioningRetry(existingAdiPbData) { blob in
            try await self.provider.fetchAnisetteData(
                mode: mode,
                identifier: identifierUUID,
                existingAdiBlob: blob,
                headers: headers
            )
        }
        try Task.checkCancellation()

        if let freshBlob = newAdiPb {
            await registration.accept(freshBlob)
            debugLog("[OnDeviceAnisetteManager] [Fetch] Fresh local provisioning completed")
        }

        debugLog("[OnDeviceAnisetteManager] [Fetch] SUCCESS: AnisetteData generated successfully.")
        return anisetteData
    }

    static func fetchWithProvisioningRetry<T>(_ blob: Data?, fetch: (Data?) async throws -> T) async throws -> T {
        do {
            return try await fetch(blob)
        } catch AnisetteKit.AnisetteError.adiError(let code, _) where code == -45_061 && blob?.isEmpty == false {
            try Task.checkCancellation()
            debugLog("[OnDeviceAnisetteManager] Stored provisioning was rejected; trying fresh provisioning once.")
            return try await fetch(nil)
        }
    }
}