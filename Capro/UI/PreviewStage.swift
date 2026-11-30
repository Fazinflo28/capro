import AppKit
import SwiftUI

/// The big live preview on the right: exactly what will be recorded, with your camera bubble.
/// "Studio" mode shows it framed on the purple background, like the finished video.
struct PreviewStage: View {
    @EnvironmentObject var state: AppState
    @State private var dragStart: CGPoint?

    private var studio: Bool { state.previewMode == .studio }

    var body: some View {
        GeometryReader { geo in
            let available = geo.size
            let canvas = studio ? Self.fit(16.0 / 9.0, in: available) : Self.fit(state.previewAspect, in: available)
            let inner = studio
                ? Self.fit(state.previewAspect, in: CGSize(width: canvas.width * 0.84, height: canvas.height * 0.84))
                : canvas

            ZStack {
                if studio {
                    Image("Wallpaper")
                        .resizable()
                        .scaledToFill()
                        .frame(width: canvas.width, height: canvas.height)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.08)))
                        .transition(.opacity)
                }
                screen(size: inner)
            }
            .frame(width: canvas.width, height: canvas.height)
            .position(x: available.width / 2, y: available.height / 2)
            .animation(.spring(response: 0.45, dampingFraction: 0.86), value: state.previewMode)
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: state.cameraShape)
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: state.cameraSize)
        }
    }

    // MARK: Screen

    private func screen(size: CGSize) -> some View {
        let radius: CGFloat = studio ? 12 : 10
        return ZStack(alignment: .topLeading) {
            // Shadow drawn by a separate, static shape (cheap) instead of around the live video.
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color.black)
                .shadow(color: .black.opacity(studio ? 0.55 : 0.25), radius: studio ? 26 : 10, y: studio ? 14 : 4)
                .frame(width: size.width, height: size.height)
            LayerView(layer: state.screenPreview.displayLayer, cornerRadius: radius)
            if let message = state.previewMessage {
                placeholder(message)
            }
            if state.cameraEnabled && !state.cameraResting {
                bubble(in: size)
            }
        }
        .frame(width: size.width, height: size.height)
        .background(Color.black, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.10)))
    }

    private func placeholder(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: state.screenGranted ? "rectangle.dashed" : "lock.rectangle.on.rectangle")
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(Theme.violet)
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.ink.opacity(0.85))
    }

    // MARK: Camera bubble

    private func bubble(in size: CGSize) -> some View {
        let rect = state.bubbleInPreview ?? defaultBubbleRect()
        let width = rect.width * size.width
        let height = rect.height * size.height
        let corner = min(width, height) * CGFloat(state.cameraShape.cornerFraction)

        return LayerView(layer: CameraManager.shared.previewLayer, cornerRadius: corner, mirrored: state.cameraMirrored)
            .frame(width: width, height: height)
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(.white.opacity(state.cameraOutline ? 0.9 : 0), lineWidth: 2))
            .background(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(Color.black)
            )
            .offset(x: rect.minX * size.width, y: rect.minY * size.height)
            .gesture(
                DragGesture()
                    .onChanged { value in
                        let start = dragStart ?? CGPoint(x: rect.minX, y: rect.minY)
                        if dragStart == nil { dragStart = start }
                        let x = min(max(0, start.x + value.translation.width / size.width), 1 - rect.width)
                        let y = min(max(0, start.y + value.translation.height / size.height), 1 - rect.height)
                        state.moveBubble(toPreviewOrigin: CGPoint(x: x, y: y))
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .help("Drag to move your camera bubble")
    }

    /// Where the bubble is drawn when it isn't over the recorded area (e.g. on another screen).
    private func defaultBubbleRect() -> CGRect {
        let frame = state.previewSourceFrame
        let h = frame.height > 0 ? state.cameraSize.points / Double(frame.height) : 0.22
        let w = frame.width > 0 ? state.cameraSize.points * state.cameraShape.aspect / Double(frame.width) : 0.14
        return CGRect(x: 0.03, y: 1 - h - 0.05, width: w, height: h)
    }

    static func fit(_ aspect: CGFloat, in size: CGSize) -> CGSize {
        guard aspect > 0, size.width > 0, size.height > 0 else { return .zero }
        return size.width / size.height > aspect
            ? CGSize(width: size.height * aspect, height: size.height)
            : CGSize(width: size.width, height: size.width / aspect)
    }
}
