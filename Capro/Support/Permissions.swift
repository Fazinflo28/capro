import AppKit
@preconcurrency import AVFoundation
import ApplicationServices
import CoreGraphics

enum PermissionState {
    case granted, denied, notAsked
}

/// Checks and asks for the three Mac permissions Capro uses.
enum Permissions {
    // MARK: Screen Recording (required)
    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the macOS prompt the first time. After that macOS only lets you change it in System Settings.
    static func requestScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
    }

    // MARK: Microphone (optional)
    static var microphone: PermissionState {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .notDetermined: return .notAsked
        default: return .denied
        }
    }

    static func requestMicrophone() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    // MARK: Camera (optional)
    static var camera: PermissionState {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .granted
        case .notDetermined: return .notAsked
        default: return .denied
        }
    }

    static func requestCamera() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }

    // MARK: Accessibility (recommended, helps click logging)
    static var accessibility: Bool { AXIsProcessTrusted() }

    static func requestAccessibility() {
        // "AXTrustedCheckOptionPrompt" = kAXTrustedCheckOptionPrompt (asks macOS to show its prompt)
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    // MARK: Opening System Settings
    enum Pane: String {
        case screenRecording = "Privacy_ScreenCapture"
        case microphone = "Privacy_Microphone"
        case camera = "Privacy_Camera"
        case accessibility = "Privacy_Accessibility"
    }

    static func openSettings(_ pane: Pane) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane.rawValue)") {
            NSWorkspace.shared.open(url)
        }
    }

    static let screenRecordingHelp =
        "Capro needs Screen Recording permission. Open System Settings → Privacy & Security → Screen & System Audio Recording, turn ON Capro, then QUIT Capro (⌘Q) and run it again from Xcode."
    static let microphoneHelp =
        "Microphone access is off. Open System Settings → Privacy & Security → Microphone and turn ON Capro — or untick \"Record microphone\" to record without sound."
    static let cameraHelp =
        "Camera access is off. Open System Settings → Privacy & Security → Camera and turn ON Capro — or switch the camera off."
    static let accessibilityHelp =
        "Accessibility is off. Clicks may not be logged while other apps are in front. Open System Settings → Privacy & Security → Accessibility and turn ON Capro."
}
