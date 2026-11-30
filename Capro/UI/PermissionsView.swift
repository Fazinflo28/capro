import SwiftUI

/// Shown only when a permission is missing. Each row explains how to turn it on.
struct PermissionsView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Card("Permissions needed", systemImage: "lock.shield.fill") {
            if !state.screenGranted {
                PermissionRow(title: "Screen Recording", icon: "rectangle.inset.filled.and.person.filled", note: "Required",
                              help: Permissions.screenRecordingHelp, buttonTitle: "Turn On…") {
                    Permissions.requestScreenRecording()
                    Permissions.openSettings(.screenRecording)
                }
            }
            if state.micEnabled && state.micPermission != .granted {
                PermissionRow(title: "Microphone", icon: "mic.fill", note: "For your voice",
                              help: Permissions.microphoneHelp,
                              buttonTitle: state.micPermission == .notAsked ? "Allow…" : "Turn On…") {
                    if state.micPermission == .notAsked {
                        Task { _ = await Permissions.requestMicrophone(); state.refreshPermissions() }
                    } else {
                        Permissions.openSettings(.microphone)
                    }
                }
            }
            if state.cameraEnabled && state.cameraPermission != .granted {
                PermissionRow(title: "Camera", icon: "video.fill", note: "For the camera bubble",
                              help: Permissions.cameraHelp,
                              buttonTitle: state.cameraPermission == .notAsked ? "Allow…" : "Turn On…") {
                    if state.cameraPermission == .notAsked {
                        Task { _ = await Permissions.requestCamera(); state.refreshPermissions() }
                    } else {
                        Permissions.openSettings(.camera)
                    }
                }
            }
            if !state.accessibilityGranted {
                PermissionRow(title: "Accessibility", icon: "accessibility", note: "Recommended — reliable click tracking for auto-zoom",
                              help: Permissions.accessibilityHelp, buttonTitle: "Turn On…") {
                    Permissions.requestAccessibility()
                    Permissions.openSettings(.accessibility)
                }
            }
            HStack {
                Button("Check Again") {
                    state.refreshPermissions()
                    Task { await state.refreshSources() }
                }
                .controlSize(.small)
                Text("After turning on Screen Recording, quit Capro (⌘Q) and run it again.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct PermissionRow: View {
    let title: String
    let icon: String
    let note: String
    let help: String
    let buttonTitle: String
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            IconBadge(systemName: icon, tint: .orange, size: 24)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                Text(help).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(buttonTitle, action: action).controlSize(.small)
        }
    }
}
