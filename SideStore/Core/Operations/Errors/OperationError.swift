//
//  OperationError.swift
//  SideStore
//
//  Created by Magesh K on 3/9/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation

public enum OperationError: LocalizedError, CustomNSError, Sendable, Equatable {
    case noInstalledApps
    case noSources
    case notAuthenticated
    case timedOut
    case unableToConnectSideJIT
    case unableToRespondSideJITDevice
    case unknownResult
    case remotePairingRequired

    case cacheClearError(errors: [String])
    case certificateExpired(appName: String)
    case certificateRevoked(appName: String)
    case customCertificateExpired(appName: String, activeTeam: String)
    case customCertificateRevoked(appName: String, activeTeam: String)
    case deviceConnectionFailed(reason: String)
    case forbidden(failureReason: String, file: String = #fileID, line: UInt = #line)
    case invalidApp(reason: String)
    case invalidPairingFile(reason: String)
    case invalidParameters(String)
    case invalidResponse(reason: String)
    case invalidVPN(reason: String)
    case minimuxerNotStarted(reason: String)
    case missingAppBundle(reason: String)
    case missingAppGroup(name: String)
    case missingInfoPlist(reason: String)
    case missingProvisioningProfile(reason: String)
    case missingUpdate(appName: String)
    case noConnection(reason: String)
    case noDevice(reason: String)
    case noVPN(reason: String)
    case notReachable(reason: String)
    case openAppFailed(name: String)
    case pairingNotComplete(reason: String)
    case pledgeInactive(appName: String)
    case SideJITIssue(error: String)
    case unknownUDID(reason: String)
    case deviceUnlockRequired(reason: String)

    static func requiresRecentDeviceUnlock(_ reason: String) -> Bool {
        if reason.localizedCaseInsensitiveContains("The device has not been unlocked recently") {
            return true
        }
        guard reason.contains("com.apple.dt.RemotePairingError") else { return false }
        // The device gateway currently flattens the Remote Pairing response to text.
        let response = reason.replacingOccurrences(of: "\\", with: "")
        return response.range(of: #"\bcode"?\s*[:=]\s*(?:Integer\(\s*)?1016\b"#,
                              options: [.regularExpression, .caseInsensitive]) != nil
    }

    public static var cancelled: CancellationError { CancellationError() }

    public var rawDescription: String {
        switch self {
        case .noInstalledApps:
            return NSLocalizedString("There are no active sideloaded apps to refresh.", comment: "")
        case .noSources:
            return NSLocalizedString("There are no SideStore sources.", comment: "")
        case .notAuthenticated:
            return "You are not signed in."
        case .timedOut:
            return NSLocalizedString("The operation timed out.", comment: "")
        case .unableToConnectSideJIT:
            return NSLocalizedString("Unable to connect to SideJITServer. Please check that you are on the same Wi-Fi of and your Firewall has been set correctly on your server.", comment: "")
        case .unableToRespondSideJITDevice:
            return NSLocalizedString("SideJITServer is unable to connect to your iDevice. Please make sure you have paired your iDevice by running 'SideJITServer -y', or try refreshing SideJITServer from Settings.", comment: "")
        case .unknownResult:
            return NSLocalizedString("The operation returned an unknown result.", comment: "")
        case .remotePairingRequired:
            return "The current local VPN connection cannot use Lockdown pairing on this system. Open Settings > Pairing File Management and import a Remote Pairing file, or create one with Wireless Pairing. Then restart the app and try again. Keep LocalDevVPN connected."
        case .deviceUnlockRequired:
            return "iOS requires a recent device unlock before refreshing apps. Unlock the device, return to SideStore and retry the refresh."

        case .cacheClearError(let errors):
            return String(format: NSLocalizedString("An error occurred while clearing the cache: %@", comment: ""), String(describing: errors.joined(separator: "\n")))
        case .certificateExpired(let appName):
            return String(format: NSLocalizedString("The signing certificate used to install “%@” has expired. Please re-sign or reinstall the app.", comment: ""), String(describing: appName))
        case .certificateRevoked(let appName):
            return String(format: NSLocalizedString("The signing certificate used to install “%@” was revoked on the Apple Developer portal. Please re-sign or reinstall the app.", comment: ""), String(describing: appName))
        case .customCertificateExpired(_, let activeTeam):
            return String(format: NSLocalizedString("Your active custom/third-party signing certificate (Team: %@) has expired.\n\nIf you did not intend to use a custom certificate, please reset it in Settings -> Advanced -> Certificates.", comment: ""), String(describing: activeTeam))
        case .customCertificateRevoked(_, let activeTeam):
            return String(format: NSLocalizedString("Your active custom/third-party signing certificate (Team: %@) was revoked on the Developer Portal.\n\nIf you did not intend to use a custom certificate, please reset it in Settings -> Advanced -> Certificates.", comment: ""), String(describing: activeTeam))
        case .deviceConnectionFailed:
            return "Could not transfer files to the device. Check the local VPN connection and pairing file, then try again. Technical details are available in the error log."
        case .forbidden(let reason, _, _):
            return reason
        case .invalidApp(let reason):
            return String(format: NSLocalizedString("The app is in an invalid format: %@", comment: ""), String(describing: reason))
        case .invalidPairingFile(let reason):
            return String(format: NSLocalizedString("The current pairing file is invalid. Reason: %@\n\nPlease make sure to input a valid pairing file! If the issue persists, replace your pairing with iloader or idevice_pair.", comment: ""), String(describing: reason))
        case .invalidParameters(let msg):
            return String(format: NSLocalizedString("Invalid parameters: \n%@", comment: ""), String(describing: msg))
        case .invalidResponse(let reason):
            return String(format: NSLocalizedString("Invalid server response: %@", comment: ""), String(describing: reason))
        case .invalidVPN(let reason):
            return String(format: NSLocalizedString("VPN Connection Error:\n%@\n\nPlease make sure LocalDevVPN is connected and running properly.", comment: ""), String(describing: reason))
        case .minimuxerNotStarted(let reason):
            return String(format: NSLocalizedString("Minimuxer has not been started yet: %@\n\nPlease complete pairing or start minimuxer before performing operations.", comment: ""), String(describing: reason))
        case .missingAppBundle(let reason):
            return String(format: NSLocalizedString("The app bundle could not be found: %@", comment: ""), String(describing: reason))
        case .missingAppGroup(let name):
            return String(format: NSLocalizedString("SideStore's shared app group “%@” could not be accessed.", comment: ""), String(describing: name))
        case .missingInfoPlist(let reason):
            return String(format: NSLocalizedString("The app's Info.plist could not be found: %@", comment: ""), String(describing: reason))
        case .missingProvisioningProfile(let reason):
            return String(format: NSLocalizedString("A provisioning profile for the app could not be found: %@", comment: ""), String(describing: reason))
        case .missingUpdate(let appName):
            return String(format: NSLocalizedString("No supported update could be found for “%@”.", comment: ""), String(describing: appName))
        case .noConnection(let reason):
            return String(format: NSLocalizedString("Network Connection Error:\n%@\n\nPlease connect to Wi-Fi before attempting further operations.", comment: ""), String(describing: reason))
        case .noDevice(let reason):
            return String(format: NSLocalizedString("SideStore is unable to reach the device endpoint:\n%@\n\nPlease check your Connection Configuration in Settings.", comment: ""), String(describing: reason))
        case .noVPN:
            return "VPN is not connected. Open your local VPN app and connect it, then return and retry. You can choose the app in Settings > VPN Auto-Open."
        case .notReachable(let reason):
            return reason.isEmpty ? "Device is not reachable at the specified IP or Endpoint." : reason
        case .openAppFailed(let name):
            return String(format: NSLocalizedString("SideStore was denied permission to launch %@.", comment: ""), String(describing: name))
        case .pairingNotComplete(let reason):
            return String(format: NSLocalizedString("Pairing Required: %@\n\nWithout a valid pairing file, SideStore operations cannot connect to your device. Please pair your device or import a valid pairing file.", comment: ""), String(describing: reason))
        case .pledgeInactive(let appName):
            return String(format: NSLocalizedString("Your pledge is no longer active. Please renew it to continue using %@ normally.", comment: ""), String(describing: appName))
        case .SideJITIssue(let error):
            return String(format: NSLocalizedString("An error occurred while using SideJIT: %@", comment: ""), String(describing: error))
        case .unknownUDID(let reason):
            return String(format: NSLocalizedString("SideStore could not determine this device's UDID: %@\n\nPlease replace your pairing using iloader or idevice_pair.", comment: ""), String(describing: reason))
        }
    }

    public var errorDescription: String? {
        return self.failureReason
    }

    public var failureReason: String? {
        switch self {
        case .missingAppBundle(let reason):
            return String(format: NSLocalizedString("The app bundle could not be found: %@", comment: ""), reason)
        case .invalidApp(let reason):
            return String(format: NSLocalizedString("The app is in an invalid format: %@", comment: ""), reason)
        default:
            return NSLocalizedString(self.rawDescription, comment: "")
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .invalidPairingFile:
            return NSLocalizedString("Import a valid mobiledevicepairing file.", comment: "")
        case .noVPN:
            return NSLocalizedString("Connect your local VPN and retry. Background shortcuts will not open the VPN app automatically.", comment: "")
        case .invalidVPN:
            return NSLocalizedString("Make sure LocalDevVPN is connected and running!", comment: "")
        case .noConnection:
            return NSLocalizedString("Connect to a Wi-Fi network, Bridge or a Wired network connection!", comment: "")
        default:
            return nil
        }
    }
}
