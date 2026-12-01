import Foundation
import SideSign

extension CombinedRecoveryBackup {
    struct Update: Sendable {
        let url: URL
        let sha256: String?
        let version: String
        let build: String?
    }

    enum DownloadResult: Sendable {
        case saved
        case cached
        case saveFailed(String)
    }

    static func isAvailable(for installedApp: InstalledApp) -> Bool {
        let host = CombinedAppDistribution.hostURL(for: Bundle.Info.activeBundleURL)
        return supportsAutomaticPublication && CombinedAppDistribution.requiresCompanions(at: host)
            && CombinedAppDistribution.isSelfIdentifier(
                installedApp.bundleIdentifier, base: StoreApp.altstoreAppID, running: Bundle.Info.activeBundleIdentifier
            )
    }

    static func downloadUpdate(_ update: Update, bundleIdentifier: String, progress: Progress) async throws -> DownloadResult {
        guard let hash = update.sha256, hash.utf8.count == 64,
              hash.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              let build = update.build, !build.isEmpty,
              update.url.scheme?.lowercased() == "https", let host = update.url.host, !host.isEmpty,
              update.url.user == nil, update.url.password == nil else {
            throw NSError(domain: "CombinedRecoveryPackage", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("The update source is missing a valid download address, build number or checksum. Check for updates again.", comment: "")])
        }
        let files = FileManager.default
        let directory = files.uniqueTemporaryURL()
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }

        let status = DownloadTransferStatusStore.shared
        let transferID = status.begin(for: bundleIdentifier, phase: .checkingSavedPackage)
        defer { status.remove(for: bundleIdentifier, id: transferID) }
        let destination = directory.appendingPathComponent("LiveContainer-triple-local.zip")
        let zip: URL
        if let saved = try await waitForReusablePackage(
            sha256: hash, destination: destination, bundleIdentifier: bundleIdentifier, transferID: transferID
        ) {
            zip = saved
        } else {
            status.setPhase(.connecting, for: bundleIdentifier, id: transferID)
            let downloaded = try await transfer(update.url, bundleIdentifier: bundleIdentifier, progress: progress, id: transferID)
            defer { try? files.removeItem(at: downloaded) }
            try files.moveItem(at: downloaded, to: destination)
            zip = destination
        }

        try Task.checkCancellation()
        status.processing(for: bundleIdentifier, id: transferID)
        progress.completedUnitCount = 75
        try retainVerifiedDownload(zip, sha256: hash)
        let revision = try captureDownloadedUpdate(zip, directory: directory, version: update.version, build: build)
        try Task.checkCancellation()
        status.setPhase(.savingPackage, for: bundleIdentifier, id: transferID)
        progress.completedUnitCount = 90
        do {
            return try await publishAutomatically(build: build, revision: revision) ? .saved : .cached
        } catch {
            return .saveFailed(error.localizedDescription)
        }
    }

    private static func captureDownloadedUpdate(_ zip: URL, directory: URL, version: String, build: String) throws -> String {
        let content = directory.appendingPathComponent("recovery-content", isDirectory: true)
        let ipa = try preparePackage(zip, destination: content)
        let bundle = try FileManager.default.unzipAppBundle(at: ipa, toDirectory: content)
        try CombinedAppDistribution.validatePackage(at: bundle)
        let info = try CombinedAppDistribution.info(at: bundle)
        guard let identifier = info["CFBundleIdentifier"] as? String,
              CombinedAppDistribution.isSelfIdentifier(identifier, base: StoreApp.altstoreAppID, running: Bundle.Info.activeBundleIdentifier),
              info["CFBundleShortVersionString"] as? String == version,
              info["CFBundleVersion"] as? String == build,
              let revision = info["LCRecoveryPackageRevision"] as? String, !revision.isEmpty else {
            throw NSError(domain: "CombinedRecoveryPackage", code: 6,
                          userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("The recovery package does not match the app version in the update source.", comment: "")])
        }
        try capturePackage(zip, bundle: bundle)
        return revision
    }

    private static func transfer(_ url: URL, bundleIdentifier: String, progress: Progress, id: UUID) async throws -> URL {
        let cancellation = Progress.discreteProgress(totalUnitCount: 1)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let task = DownloadProgressDelegate.makeTask(
                    from: url, progress: progress, appID: bundleIdentifier, transferID: id
                ) { result in
                    continuation.resume(with: result)
                }
                cancellation.cancellationHandler = { task.cancel() }
                task.resume()
                if cancellation.isCancelled { task.cancel() }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    static func waitForReusablePackage(
        sha256: String, destination: URL, bundleIdentifier: String, transferID: UUID,
        checkOperationCancellation: @Sendable () throws -> Void = {}
    ) async throws -> URL? {
        let status = DownloadTransferStatusStore.shared
        for attempt in 0..<120 {
            try checkOperationCancellation()
            try Task.checkCancellation()
            do {
                let saved = try await reusablePackage(sha256: sha256, destination: destination)
                try checkOperationCancellation()
                try Task.checkCancellation()
                if saved != nil { status.setPhase(.usingSavedPackage, for: bundleIdentifier, id: transferID) }
                return saved
            } catch {
                guard isWaitingForSharedPackage(error), attempt < 119 else { throw error }
                status.setPhase(.waitingForSharedPackage, for: bundleIdentifier, id: transferID)
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        throw CancellationError()
    }
}
