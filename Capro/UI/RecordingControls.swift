import AppKit
import SwiftUI

/// The floating pill at the bottom of the screen while recording: ● 1:23  ❚❚  ■
/// It belongs to Capro, so it is never captured in the recording.
@MainActor
final class RecordingControlsPanel {
    static let shared = RecordingControlsPanel()
    private var panel: NSPanel?

    func show(state: AppState) {
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 290, height: 54),
                                styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.level = .floating
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.hidesOnDeactivate = false
            panel.isMovableByWindowBackground = true
            panel.becomesKeyOnlyIfNeeded = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]   // not .stationary: caused black holes in the recording during desktop swipes
            let host = NSHostingView(rootView: RecordingControlsView().environmentObject(state))
            host.frame = panel.contentRect(forFrameRect: panel.frame)
            panel.contentView = host
            self.panel = panel
        }
        if let screen = NSScreen.main, let panel {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.midX - panel.frame.width / 2, y: f.minY + 28))
        }
        panel?.alphaValue = 0
        panel?.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            panel?.animator().alphaValue = 0.995   // <100%: avoids stale pixels under the pill in the recording
        }
    }

    func hide() {
        panel?.orderOut(nil)
    }
}

/// Small mic icon + 3 bars that light up with your voice while recording (red slash if the mic stopped).
struct MicLight: View {
    let level: Double
    let paused: Bool
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: level < 0 ? "mic.slash.fill" : "mic.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(level < 0 ? Theme.recordRed : .white.opacity(0.85))
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<3) { i in
                    let threshold = [0.02, 0.12, 0.35][i]
                    RoundedRectangle(cornerRadius: 1)
                        .fill(!paused && level >= threshold ? Theme.accent : Color.white.opacity(0.18))
                        .frame(width: 3, height: CGFloat(5 + i * 4))
                }
            }
            .animation(.easeOut(duration: 0.15), value: level)
        }
    }
}

struct RecordingControlsView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 14) {
            // Gentle blink driven by the once-per-second timer (no animation running all the time).
            Circle()
                .fill(state.isPaused ? Color.orange : Theme.recordRed)
                .frame(width: 10, height: 10)
                .opacity(state.isPaused || Int(state.elapsed) % 2 == 0 ? 1 : 0.45)
                .animation(.easeInOut(duration: 0.4), value: Int(state.elapsed))
            Text(state.elapsedText)
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .frame(minWidth: 56, alignment: .leading)
            if let micName = state.recordingMicName {
                MicLight(level: state.micLiveLevel, paused: state.isPaused)
                    .help(state.micLiveLevel < 0
                          ? "\(micName) stopped sending sound"
                          : "Recording from \(micName) — the bars move when it hears you")
            }
            Divider().frame(height: 20)
            Button { state.togglePause() } label: {
                Image(systemName: state.isPaused ? "play.fill" : "pause.fill").font(.system(size: 14, weight: .bold))
            }
            .buttonStyle(.borderless)
            .help(state.isPaused ? "Resume (⌘⇧1)" : "Pause (⌘⇧1)")
            Button { Task { await state.stopRecording() } } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Theme.recordRed, in: Circle())
            }
            .buttonStyle(.plain)
            .help("Stop (⌘⇧2)")
        }
        .padding(.horizontal, 16)
        .frame(width: 290, height: 54)
        .background(LinearGradient(colors: [Color(white: 0.12).opacity(0.92), Color(white: 0.05).opacity(0.95)], startPoint: .top, endPoint: .bottom), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
        .environment(\.colorScheme, .dark)
    }
}
