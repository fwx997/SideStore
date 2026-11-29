//
//  DownloadAppOperation.swift
//  AltStore
//
//  Created by Riley Testut on 6/10/19.
//  Copyright © 2019 Riley Testut. All rights reserved.
//

import Foundation
import CryptoKit
import UniformTypeIdentifiers
import SideSign

final class DownloadAppOperation: BasePipelineOperation<InstallAppOperationContext, ALTApplication>, @unchecked Sendable {
    private(set) var app: AppProtocol

    private let appName: String
    private let bundleIdentifier: String
    private var sourceURL: URL?
    private let destinationURL: URL

    private let session = URLSession(configuration: .default)
    private let temporaryDirectory = FileManager.default.uniqueTemporaryURL()
    private var activeDownloadTask: URLSessionDownloadTask?
    private var localTransferID: UUID?

    override func cancel() {
        super.cancel()
        self.activeDownloadTask?.cancel()
    }

    init(app: AppProtocol, destinationURL: URL, context: InstallAppOperationContext) throws {
        self.app = app

        self.appName = app.name
        self.bundleIdentifier = context.bundleIdentifier
        self.sourceURL = app.url
        self.destinationURL = destinationURL

        try super.init(context: context)
    }

    override func execute(parentProgress: Progress?) async throws -> ALTApplication {
        let startTime = CFAbsoluteTimeGetCurrent()
        debugLog("[DownloadAppOperation] execute() started")
        defer {
            if let localTransferID { DownloadTransferStatusStore.shared.remove(for: bundleIdentifier, id: localTransferID) }
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            debugLog("[DownloadAppOperation] execute() took: \(String(format: "%.3fs", elapsed))")
        }
        try await super.executePreconditionCheck(parentProgress: parentProgress)
        
        defer {
            if FileManager.default.fileExists(atPath: self.temporaryDirectory.path) {
                do {
                    try FileManager.default.removeItem(at: self.temporaryDirectory)
                } catch {
                    debugLog("[DownloadAppOperation] Failed to remove DownloadAppOperation temporary directory: \(self.temporaryDirectory). \(error)")
                }
            }
        }
        
        if self.isCancelled { throw OperationError.cancelled }
        if let error = self.context.error { throw error }
        

        if let host = try prepareStoreSource() { return host }

        debugLog("[DownloadAppOperation] Downloading App: \(self.bundleIdentifier)")

        do {
            var appVersion: AppVersion?

            if let version = app as? AppVersion {
                appVersion = version
            } else if let storeApp = app as? StoreApp {
                guard let latestVersion = storeApp.latestAvailableVersion else {
                    throw OperationError.missingUpdate(appName: self.appName)
                }

                // Attempt to download latest _available_ version, and fall back to older versions if necessary.
                appVersion = latestVersion
            }

            if let appVersion {
                try self.verify(appVersion)
                
                // set release Track for install/update
                if let track = appVersion.releaseTrack {
                    self.context.releaseTrack = track
                }
            }

            return try await self.download(appVersion ?? app)
            
        } catch let error as VerificationError where error.code == .iOSVersionNotSupported {
            let handler = self.context.handler.unsupportedVersionHandler
            guard let storeApp = app.storeApp,
                  let latestSupportedVersion = storeApp.latestSupportedVersion,
                  case let version = latestSupportedVersion.version,
                  version != storeApp.installedApp?.version
            else {
                throw error
            }

            if let installedApp = storeApp.installedApp {
                // guard !installedApp.matches(latestSupportedVersion) else { return self.finish(.failure(error)) }
                guard installedApp.hasUpdate else {
                    throw error
                }
            }

            let localizedVersion = latestSupportedVersion.localizedVersion
            let shouldDownload = try await handler.resolveUnsupportediOSVersion(
                errorDescription: error.localizedDescription,
                appName: self.appName,
                compatibleVersion: localizedVersion
            )

            if shouldDownload {
                return try await self.download(latestSupportedVersion)
            } else {
                throw OperationError.cancelled
            }
        }
    }

    private func prepareStoreSource() throws -> ALTApplication? {
        guard context.targetsRunningStore else { return nil }
        let hostURL = CombinedAppDistribution.hostURL(for: Bundle.Info.activeBundleURL)
        let isCombined = CombinedAppDistribution.requiresCompanions(at: hostURL)
        if context.shouldUseRunningStoreBundle {
            guard let host = ALTApplication(fileURL: hostURL) else {
                throw OperationError.missingAppBundle(reason: "The installed host bundle could not be read for self signing.")
            }
            if isCombined { try CombinedAppDistribution.validatePackage(at: hostURL) }
            debugLog("[DownloadAppOperation] Self signing the complete running host at \(hostURL.path)")
            return host
        }
        // Store updates use the selected catalog's complete ZIP URL. A fixed host URL
        // would silently bypass the user's custom update address.
        return nil
    }

    private func verify(_ version: AppVersion) throws {
        if let minOSVersion = version.minOSVersion, !ProcessInfo.processInfo.isOperatingSystemAtLeast(minOSVersion) {
            throw VerificationError.iOSVersionNotSupported(app: version, requiredOSVersion: minOSVersion)
        } else if let maxOSVersion = version.maxOSVersion, ProcessInfo.processInfo.operatingSystemVersion > maxOSVersion {
            throw VerificationError.iOSVersionNotSupported(app: version, requiredOSVersion: maxOSVersion)
        }
    }
    
    private func download(@Managed _ app: AppProtocol) async throws -> ALTApplication {
        guard let sourceURL = self.sourceURL else {
            throw OperationError.invalidParameters("Missing download URL for '\(self.appName)'.")
        }
        if let appVersion = app as? AppVersion {
            // All downloads go through this path, and `app` is
            // always an AppVersion if downloading from a source,
            // so context.appVersion != nil means downloading from source.
            self.context.appVersion = appVersion
        }
        
        let appBundle = try await downloadIPA(from: sourceURL)

        if context.targetsRunningStore,
           CombinedAppDistribution.requiresCompanions(at: CombinedAppDistribution.hostURL(for: Bundle.Info.activeBundleURL)) {
            try CombinedAppDistribution.validatePackage(at: appBundle.fileURL)
            guard CombinedAppDistribution.isSelfIdentifier(
                appBundle.bundleIdentifier, base: StoreApp.altstoreAppID, running: Bundle.Info.activeBundleIdentifier
            ) else {
                throw VerificationError.mismatchedBundleIdentifiers(sourceBundleID: context.bundleIdentifier, appBundle: appBundle)
            }
            try verifyCombinedVersion(appBundle, expected: app as? AppVersion)
        }
        
        if self.context.bundleIdentifier == StoreApp.dolphinAppID, self.context.bundleIdentifier != appBundle.bundleIdentifier {
            // Manually update the app's bundle identifier to match the one specified in the source.
            // This allows people who previously installed the app to still update and refresh normally.
            try? appBundle.updateInfoPlist(with: [kCFBundleIdentifierKey as String: StoreApp.dolphinAppID])
        }
        
        let dependencies = try await self.downloadDependencies(for: appBundle)
        if !dependencies.isEmpty {
            self.debugLog("[DownloadAppOperation] Downloaded \(dependencies.count) dependencies for \(appBundle.name): \(dependencies.map(\.lastPathComponent))")
        }
        if context.targetsRunningStore,
           CombinedAppDistribution.requiresCompanions(at: CombinedAppDistribution.hostURL(for: Bundle.Info.activeBundleURL)) {
            try CombinedAppDistribution.validatePackage(at: appBundle.fileURL)
        }
        
        debugLog("[DownloadAppOperation] Moving extracted bundle from \(appBundle.fileURL.path) to destination \(self.destinationURL.path)")
        try FileManager.default.moveItem(at: appBundle.fileURL, to: self.destinationURL, shouldReplace: true)
        debugLog("[DownloadAppOperation] Moving bundle to destination succeeded")
        
        guard let movedAppBundle = ALTApplication(fileURL: self.destinationURL) else {
            throw OperationError.missingAppBundle(reason: "Could not load moved app bundle at '\(self.destinationURL.lastPathComponent)'")
        }
        self.setProgress(100)
        return movedAppBundle
    }

    private func verifyCombinedVersion(_ bundle: ALTApplication, expected: AppVersion?) throws {
        guard let expected else { return }
        guard bundle.version == expected.version else {
            throw VerificationError.mismatchedVersion(version: bundle.version, expectedVersion: expected.version, app: bundle)
        }
        if let build = expected.buildVersion, bundle.buildVersion != build {
            throw VerificationError.mismatchedBuildVersion(bundle.buildVersion, expectedVersion: build, app: bundle)
        }
    }
    
    func downloadIPA(from sourceURL: URL) async throws -> ALTApplication {
        let fileURL = try await acquireInstallationFile(from: sourceURL)
        
        defer {
            if !sourceURL.isFileURL && fileURL.standardizedFileURL != context.recoveryPackageURL?.standardizedFileURL {
                try? FileManager.default.removeItem(at: fileURL)
            }
        }
        
        guard let resourceValues = try? fileURL.resourceValues(forKeys: [.isDirectoryKey]) else {
            throw OperationError.missingAppBundle(reason: "File does not exist at '\(fileURL.lastPathComponent)'")
        }
        
        try FileManager.default.createDirectory(at: self.temporaryDirectory, withIntermediateDirectories: true, attributes: nil)
        
        let appBundleURL: URL
        
        if resourceValues.isDirectory == true {
            // Directory, so assuming this is .app bundle.
            guard ALTApplication(fileURL: fileURL) != nil else {
                throw OperationError.missingAppBundle(reason: "Directory at '\(fileURL.lastPathComponent)' is not a valid bundle directory")
            }
            
            appBundleURL = self.temporaryDirectory.appendingPathComponent(fileURL.lastPathComponent)
            try FileManager.default.copyItem(at: fileURL, to: appBundleURL)
        } else {
            let installationFile = try prepareInstallationFile(fileURL)
            appBundleURL = try FileManager.default.unzipAppBundle(at: installationFile, toDirectory: self.temporaryDirectory)
            
            // Use context's temporaryDirectory to ensure .ipa isn't deleted before we're done installing.
            let ipaURL = self.context.temporaryDirectory.appendingPathComponent("App.ipa")
            try FileManager.default.copyItem(at: installationFile, to: ipaURL)
            
            self.context.ipaURL = ipaURL
        }
        
        guard let appBundle = ALTApplication(fileURL: appBundleURL) else {
            throw OperationError.missingAppBundle(reason: "Could not load unzipped app bundle at '\(appBundleURL.lastPathComponent)'")
        }

        return appBundle
    }

    private func acquireInstallationFile(from sourceURL: URL) async throws -> URL {
        if sourceURL.isFileURL { self.setProgress(75); return sourceURL }
        if let saved = try await reusableUpdatePackage() { self.setProgress(75); return saved }
        if isCancelled { throw OperationError.cancelled }
        return try await downloadFile(from: sourceURL)
    }

    private func reusableUpdatePackage() async throws -> URL? {
        guard context.targetsRunningStore, !context.shouldUseRunningStoreBundle,
              CombinedAppDistribution.requiresCompanions(at: CombinedAppDistribution.hostURL(for: Bundle.Info.activeBundleURL)),
              let sha256 = context.appVersion?.sha256 else { return nil }
        let destination = context.temporaryDirectory.appendingPathComponent("LiveContainer-triple-local.zip")
        let id = DownloadTransferStatusStore.shared.begin(for: bundleIdentifier, phase: .checkingSavedPackage)
        localTransferID = id
        for attempt in 0..<120 {
            if isCancelled { throw OperationError.cancelled }
            try Task.checkCancellation()
            do {
                let saved = try await CombinedRecoveryBackup.reusablePackage(sha256: sha256, destination: destination)
                if isCancelled { throw OperationError.cancelled }
                if saved != nil { DownloadTransferStatusStore.shared.setPhase(.usingSavedPackage, for: bundleIdentifier, id: id) }
                else { DownloadTransferStatusStore.shared.remove(for: bundleIdentifier, id: id) }
                return saved
            } catch {
                guard CombinedRecoveryBackup.isWaitingForSharedPackage(error), attempt < 119 else { throw error }
                DownloadTransferStatusStore.shared.setPhase(.waitingForSharedPackage, for: bundleIdentifier, id: id)
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        throw OperationError.cancelled
    }

    private func prepareInstallationFile(_ file: URL) throws -> URL {
        guard context.targetsRunningStore,
              CombinedAppDistribution.requiresCompanions(at: CombinedAppDistribution.hostURL(for: Bundle.Info.activeBundleURL)) else { return file }
        let zip = context.temporaryDirectory.appendingPathComponent("LiveContainer-triple-local.zip")
        if file.standardizedFileURL != zip.standardizedFileURL { try FileManager.default.copyItem(at: file, to: zip) }
        if let expected = context.appVersion?.sha256 {
            let data = try Data(contentsOf: zip, options: .mappedIfSafe)
            let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard actual == expected.lowercased() else {
                throw NSError(domain: "CombinedRecoveryPackage", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "完整更新 ZIP 与更新源校验信息不一致，请重新检查更新。"])
            }
            // Retain the complete hash-checked ZIP even if extraction or later steps fail.
            try CombinedRecoveryBackup.retainDownload(zip, sha256: expected)
        }
        let destination = context.temporaryDirectory.appendingPathComponent("recovery-content", isDirectory: true)
        let ipa = try CombinedRecoveryBackup.preparePackage(zip, destination: destination)
        context.recoveryPackageURL = zip
        return ipa
    }
    
    func downloadFile(from downloadURL: URL) async throws -> URL {
        debugLog("[DownloadAppOperation] download started: \(downloadURL)")
        let transferID = DownloadTransferStatusStore.shared.begin(for: bundleIdentifier)
        let fileURL: URL = try await withCheckedThrowingContinuation { continuation in
            let delegate = DownloadProgressDelegate(progress: self.progress, appID: bundleIdentifier, transferID: transferID) { result in
                if case .failure = result { DownloadTransferStatusStore.shared.remove(for: self.bundleIdentifier, id: transferID) }
                continuation.resume(with: result)
            }
            let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
            let task = session.downloadTask(with: downloadURL)
            delegate.task = task
            self.activeDownloadTask = task
            task.resume()
        }
        DownloadTransferStatusStore.shared.processing(for: bundleIdentifier, id: transferID)
        self.setProgress(75)
        return fileURL
    }
    
    
    private func downloadDependencies(for appBundle: ALTApplication) async throws -> Set<URL> {
        guard FileManager.default.fileExists(atPath: appBundle.bundle.altstorePlistURL.path) else {
            return []
        }
        
        let data = try Data(contentsOf: appBundle.bundle.altstorePlistURL)
        let altstorePlist = try PropertyListDecoder().decode(AltStorePlist.self, from: data)
                    
        var dependencyURLs = Set<URL>()
        
        for dependency in altstorePlist.dependencies {
            let fileURL = try await self.download(dependency, for: appBundle)
            dependencyURLs.insert(fileURL)
        }
        
        return dependencyURLs
    }
    
    private func download(_ dependency: Dependency, for appBundle: ALTApplication) async throws -> URL {
        do {
            let (fileURL, _) = try await self.session.download(from: dependency.downloadURL)
            defer { try? FileManager.default.removeItem(at: fileURL) }
            
            let path = dependency.path ?? dependency.preferredFilename
            let destinationURL = appBundle.fileURL.appendingPathComponent(path)
            
            let directoryURL = destinationURL.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: directoryURL.path) {
                try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            }
            
            try FileManager.default.copyItem(at: fileURL, to: destinationURL, shouldReplace: true)
            return destinationURL
        } catch let error as NSError {
            let localizedFailure = String(format: NSLocalizedString("The dependency '%@' could not be downloaded.", comment: ""), dependency.preferredFilename)
            throw error.withLocalizedFailure(localizedFailure)
        }
    }
}


extension DownloadAppOperation {
    struct AltStorePlist: Decodable {
        private enum CodingKeys: String, CodingKey {
            case dependencies = "ALTDependencies"
        }

        var dependencies: [Dependency]
    }
    
    struct Dependency: Decodable {
        var downloadURL: URL
        var path: String?
        
        var preferredFilename: String {
            let preferredFilename = self.path.map { ($0 as NSString).lastPathComponent } ?? self.downloadURL.lastPathComponent
            return preferredFilename
        }
        
        init(from decoder: Decoder) throws {
            enum CodingKeys: String, CodingKey {
                case downloadURL
                case path
            }
            
            let container = try decoder.container(keyedBy: CodingKeys.self)
            
            let urlString = try container.decode(String.self, forKey: .downloadURL)
            let path = try container.decodeIfPresent(String.self, forKey: .path)
            
            guard let downloadURL = URL(string: urlString) else {
                throw DecodingError.dataCorruptedError(forKey: .downloadURL, in: container, debugDescription: "downloadURL is not a valid URL.")
            }
            
            self.downloadURL = downloadURL
            self.path = path
        }
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let progress: Progress
    weak var task: URLSessionDownloadTask?
    private var lastLoggedPercent: Int = -1
    private var lastLogTime: CFAbsoluteTime = 0
    private var continuation: ((Result<URL, Error>) -> Void)?
    private var hasResumed = false
    private let lock = NSLock()
    private let appID: String
    private let transferID: UUID
    
    init(progress: Progress, appID: String, transferID: UUID, completion: @escaping (Result<URL, Error>) -> Void) {
        self.progress = progress
        self.appID = appID
        self.transferID = transferID
        self.continuation = completion
        super.init()
    }
    
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        DownloadTransferStatusStore.shared.record(for: appID, id: transferID, received: totalBytesWritten,
                                                 expected: totalBytesExpectedToWrite)
        if totalBytesExpectedToWrite > 0 {
            let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            self.progress.completedUnitCount = Int64(fraction * 75.0)
            let percent = Int(fraction * 100.0)
            let now = CFAbsoluteTimeGetCurrent()
            if percent != self.lastLoggedPercent && (now - self.lastLogTime >= 0.3 || percent == 100) {
                self.lastLoggedPercent = percent
                self.lastLogTime = now
                debugLog("[DownloadAppOperation] Download transfer: \(percent)% (\(ByteCountFormatter.string(fromByteCount: totalBytesWritten, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: totalBytesExpectedToWrite, countStyle: .file)))")
            }
        } else {
            let mbWritten = Double(totalBytesWritten) / (1024.0 * 1024.0)
            let estimatedFraction = min(0.95, mbWritten / 100.0)
            self.progress.completedUnitCount = Int64(estimatedFraction * 75.0)
            let percent = Int(estimatedFraction * 100.0)
            let now = CFAbsoluteTimeGetCurrent()
            if percent != self.lastLoggedPercent && (now - self.lastLogTime >= 0.3 || percent == 100) {
                self.lastLoggedPercent = percent
                self.lastLogTime = now
                debugLog("[DownloadAppOperation] Download transfer: \(percent)% (\(ByteCountFormatter.string(fromByteCount: totalBytesWritten, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: totalBytesExpectedToWrite, countStyle: .file)))")
            }
        }
    }
    
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        defer { session.finishTasksAndInvalidate() }
        if let resp = downloadTask.response as? HTTPURLResponse {
            debugLog("[DownloadAppOperation] downloadFile: completed with status \(resp.statusCode) at \(location.path)")
            if resp.statusCode == 403 {
                finish(with: .failure(URLError(.noPermissionsToReadFile)))
                return
            }
            if resp.statusCode == 404 {
                let error = CocoaError(.fileNoSuchFile, userInfo: [NSURLErrorKey: downloadTask.originalRequest?.url ?? location])
                finish(with: .failure(error))
                return
            }
            guard (200...299).contains(resp.statusCode) else {
                finish(with: .failure(URLError(.badServerResponse)))
                return
            }
        }
        let tempDestination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tmp")
        do {
            try FileManager.default.moveItem(at: location, to: tempDestination)
            finish(with: .success(tempDestination))
        } catch {
            finish(with: .failure(error))
        }
    }
    
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error {
            session.invalidateAndCancel()
            finish(with: .failure(error))
        }
    }
    
    private func finish(with result: Result<URL, Error>) {
        lock.lock()
        defer { lock.unlock() }
        guard !hasResumed else { return }
        hasResumed = true
        continuation?(result)
        continuation = nil
    }
}
