import AppKit
import UniformTypeIdentifiers
import SwiftUI

/// The settings panel next to the icon rail; shows the selected tab.
struct EditorPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        switch model.tab {
        case .background: BackgroundPanel(model: model)
        case .cursor: CursorPanel(model: model)
        case .camera: CameraPanel(model: model)
        case .zoom: ZoomPanel(model: model)
        case .audio: AudioPanel(model: model)
        case .color: ColorPanel(model: model)
        case .transcript: TranscriptPanel(model: model)
        }
    }
}

// MARK: - Shared controls

struct PanelHeader: View {
    let title: String
    let icon: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).symbolRenderingMode(.hierarchical).foregroundStyle(Theme.lilac)
            Text(title).font(.system(size: 13, weight: .semibold))
            Spacer()
        }
        .padding(.top, 4)
    }
}

/// Label, slider and a Reset button (like Canvid).
struct SliderRow: View {
    let title: String
    let icon: String
    var subtitle: String? = nil
    @Binding var value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double
    var format: (Double) -> String = { "\(Int(($0 * 100).rounded()))%" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: icon).symbolRenderingMode(.hierarchical).foregroundStyle(Theme.lilac.opacity(0.85))
                    .font(.system(size: 11.5))
                Text(title).font(.system(size: 12, weight: .medium))
                Spacer()
                Text(format(value)).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
            }
            if let subtitle {
                Text(subtitle).font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Slider(value: $value, in: range).tint(Theme.violet).controlSize(.small)
                Button("Reset") { withAnimation(Theme.spring) { value = defaultValue } }
                    .buttonStyle(ChipStyle(selected: false))
                    .disabled(abs(value - defaultValue) < 0.0001)
            }
        }
    }
}

struct ToggleRow: View {
    let title: String
    let icon: String
    @Binding var isOn: Bool
    var body: some View {
        HStack(spacing: 8) {
            IconBadge(systemName: icon, size: 22)
            Text(title).font(.system(size: 12, weight: .medium))
            Spacer()
            Toggle("", isOn: $isOn).toggleStyle(.switch).labelsHidden().controlSize(.small).tint(Theme.violet)
        }
    }
}

/// Small glass pill button (segment chips, Reset…).
struct ChipStyle: ButtonStyle {
    var selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, 7).padding(.vertical, 5)
            .foregroundStyle(selected ? Color.white : Color.white.opacity(0.75))
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? AnyShapeStyle(Theme.plumGradient) : AnyShapeStyle(Color.white.opacity(0.06)))
            )
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(selected ? Theme.lilac.opacity(0.45) : Theme.hairline))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// A row of chips that behaves like a segmented control.
struct ChipPicker<T: Hashable>: View {
    let options: [T]
    @Binding var selection: T
    let label: (T) -> String
    var body: some View {
        HStack(spacing: 5) {
            ForEach(options, id: \.self) { option in
                Button {
                    withAnimation(Theme.spring) { selection = option }
                } label: {
                    Text(label(option)).frame(maxWidth: .infinity)
                }
                .buttonStyle(ChipStyle(selected: selection == option))
            }
        }
    }
}

private struct PanelSection<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(12)
            .background(Color.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.hairline))
    }
}

// MARK: - Background

struct BackgroundPanel: View {
    @ObservedObject var model: EditorModel
    @State private var wallpaperSet = 0     // 0 = Capro, 1 = macOS
    private let defaults = RenderSettings()
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Background", icon: "photo.on.rectangle.angled")
            if model.isVerticalOutput {
                VerticalLayoutSection(model: model)
            }
            PanelSection {
                ChipPicker(options: BackgroundKind.allCases, selection: $model.state.settings.backgroundKind) { $0.label }

                switch model.settings.backgroundKind {
                case .wallpaper:
                    ChipPicker(options: [0, 1], selection: $wallpaperSet) { $0 == 0 ? "Capro" : "macOS" }
                    let list = wallpaperSet == 0 ? WallpaperLibrary.capro : model.macWallpapers
                    if list.isEmpty {
                        Text("No macOS wallpapers found on this Mac.").font(.caption).foregroundStyle(.secondary)
                    }
                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(list) { wp in
                            WallpaperThumb(wallpaper: wp, selected: model.settings.wallpaperID == wp.id) {
                                withAnimation(Theme.spring) { model.state.settings.wallpaperID = wp.id }
                            }
                        }
                    }
                case .image:
                    Button {
                        chooseImage()
                    } label: {
                        Label(model.settings.imagePath.map { ($0 as NSString).lastPathComponent } ?? "Choose Image…",
                              systemImage: "photo.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(ChipStyle(selected: false))
                case .gradient:
                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(WallpaperLibrary.gradients) { g in
                            Button {
                                withAnimation(Theme.spring) { model.state.settings.gradientIndex = g.id }
                            } label: {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(LinearGradient(colors: g.colors.map { Color(nsColor: $0) },
                                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                                    .aspectRatio(1.4, contentMode: .fit)
                                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(model.settings.gradientIndex == g.id ? Theme.lilac : Theme.hairline,
                                                      lineWidth: model.settings.gradientIndex == g.id ? 2 : 1))
                            }
                            .buttonStyle(PressableStyle())
                            .help(g.name)
                        }
                    }
                case .color:
                    HStack {
                        Text("Colour").font(.system(size: 12))
                        Spacer()
                        ColorPicker("", selection: Binding(
                            get: { Color(nsColor: NSColor(hex: model.settings.colorHex)) },
                            set: { model.state.settings.colorHex = NSColor($0).hexString }
                        ))
                        .labelsHidden()
                    }
                    HStack(spacing: 6) {
                        ForEach(["#050309", "#0B0716", "#1A0B33", "#2B1257", "#111827", "#F5F3FF"], id: \.self) { hex in
                            Button { model.state.settings.colorHex = hex } label: {
                                Circle().fill(Color(nsColor: NSColor(hex: hex))).frame(width: 22, height: 22)
                                    .overlay(Circle().strokeBorder(model.settings.colorHex == hex ? Theme.lilac : Theme.hairline,
                                                                   lineWidth: 1.5))
                            }
                            .buttonStyle(PressableStyle())
                        }
                    }
                }

                SliderRow(title: "Background blur", icon: "drop.halffull",
                          value: $model.state.settings.backgroundBlur, range: 0...1, defaultValue: defaults.backgroundBlur)
            }

            PanelHeader(title: "Shape", icon: "square.on.square")
            PanelSection {
                SliderRow(title: "Padding", icon: "square.dashed",
                          value: $model.state.settings.padding, range: 0...0.2, defaultValue: defaults.padding,
                          format: { "\(Int(($0 / 0.2 * 100).rounded()))%" })
                SliderRow(title: "Rounded corners", icon: "app",
                          value: $model.state.settings.cornerRadius, range: 0...0.08, defaultValue: defaults.cornerRadius,
                          format: { "\(Int(($0 / 0.08 * 100).rounded()))%" })
                SliderRow(title: "Shadows", icon: "circle.lefthalf.filled",
                          value: $model.state.settings.shadow, range: 0...1, defaultValue: defaults.shadow)
            }

            PanelHeader(title: "Position", icon: "arrow.up.and.down.and.arrow.left.and.right")
            PanelSection {
                SliderRow(title: "Left ↔ Right", icon: "arrow.left.and.right",
                          subtitle: "Slide the screen into the empty space on the sides",
                          value: $model.state.settings.screenOffsetX, range: -1...1, defaultValue: 0,
                          format: { $0 == 0 ? "Center" : ($0 < 0 ? "\(Int((-$0 * 100).rounded()))% left" : "\(Int(($0 * 100).rounded()))% right") })
                SliderRow(title: "Up ↕ Down", icon: "arrow.up.and.down",
                          value: $model.state.settings.screenOffsetY, range: -1...1, defaultValue: 0,
                          format: { $0 == 0 ? "Center" : ($0 < 0 ? "\(Int((-$0 * 100).rounded()))% up" : "\(Int(($0 * 100).rounded()))% down") })
                Text("Tip: lower the Padding to make the screen bigger, then slide it.")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
        }
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            model.state.settings.imagePath = url.path
        }
    }
}

struct WallpaperThumb: View {
    let wallpaper: Wallpaper
    let selected: Bool
    let action: () -> Void
    @State private var image: NSImage?
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Color.white.opacity(0.05)
                .aspectRatio(1.4, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(nsImage: image).resizable().scaledToFill()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(selected ? Theme.lilac : Theme.hairline, lineWidth: selected ? 2 : 1))
            .scaleEffect(hovering ? 1.05 : 1)
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .help(wallpaper.name)
        .task(id: wallpaper.id) {
            let wp = wallpaper
            image = await Task.detached(priority: .utility) { WallpaperLibrary.thumbnail(for: wp) }.value
        }
    }
}

// MARK: - Cursor

struct CursorPanel: View {
    @ObservedObject var model: EditorModel
    @State private var showCustomize = true
    private let defaults = RenderSettings()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Cursor", icon: "cursorarrow.rays")
            PanelSection {
                ToggleRow(title: "Show cursor", icon: "cursorarrow", isOn: $model.state.settings.showCursor)
                SliderRow(title: "Cursor size", icon: "arrow.up.left.and.arrow.down.right",
                          value: $model.state.settings.cursorScale, range: 0.8...3, defaultValue: defaults.cursorScale,
                          format: { String(format: "%.1f×", $0) })
            }

            PanelSection {
                Text("Cursor style").font(.system(size: 12, weight: .medium))
                HStack(spacing: 6) {
                    ForEach(CursorStyle.allCases) { style in
                        Button {
                            withAnimation(Theme.spring) { model.state.settings.cursorStyle = style }
                        } label: {
                            VStack(spacing: 6) {
                                CursorStyleGlyph(style: style).frame(height: 24)
                                Text(style.label).font(.system(size: 11, weight: .medium))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .glass(cornerRadius: 10, highlighted: model.settings.cursorStyle == style)
                        }
                        .buttonStyle(PressableStyle())
                    }
                }
                Text("Click effect").font(.system(size: 12, weight: .medium))
                ChipPicker(options: ClickEffect.allCases, selection: $model.state.settings.clickEffect) { $0.label }
                ToggleRow(title: "Tilt cursor with movement", icon: "cursorarrow.motionlines", isOn: $model.state.settings.cursorTilt)
            }

            PanelSection {
                ToggleRow(title: "Cursor movement smoothing", icon: "scribble.variable", isOn: $model.state.settings.cursorSmoothingOn)
                if model.settings.cursorSmoothingOn {
                    Text("Movement style").font(.system(size: 12, weight: .medium))
                    HStack(spacing: 5) {
                        ForEach(CursorMotion.presets) { preset in
                            Button {
                                withAnimation(Theme.spring) {
                                    var st = model.settings
                                    st.cursorMotion = preset
                                    st.cursorTension = preset.tension
                                    st.cursorFriction = preset.friction
                                    model.settings = st
                                }
                            } label: { Text(preset.label).frame(maxWidth: .infinity) }
                            .buttonStyle(ChipStyle(selected: model.settings.cursorMotion == preset))
                        }
                    }
                    Button {
                        withAnimation(Theme.spring) { showCustomize.toggle() }
                    } label: {
                        HStack {
                            Text("Customize").font(.system(size: 12, weight: .medium))
                            Image(systemName: showCustomize ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .bold))
                            Spacer()
                            if model.settings.cursorMotion == .custom {
                                Text("Custom").font(.system(size: 10.5)).foregroundStyle(Theme.accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if showCustomize {
                        SpringCurveView(tension: model.settings.cursorTension, friction: model.settings.cursorFriction)
                            .frame(height: 64)
                        SliderRow(title: "Tension", icon: "bolt",
                                  subtitle: "Higher tension = snappier movement",
                                  value: customBinding(\.cursorTension), range: 20...400,
                                  defaultValue: model.settings.cursorMotion == .custom ? CursorMotion.gentle.tension : model.settings.cursorMotion.tension,
                                  format: { "\(Int($0))" })
                        SliderRow(title: "Friction", icon: "tortoise",
                                  subtitle: "Higher friction = slower, softer movement",
                                  value: customBinding(\.cursorFriction), range: 5...150,
                                  defaultValue: model.settings.cursorMotion == .custom ? CursorMotion.gentle.friction : model.settings.cursorMotion.friction,
                                  format: { "\(Int($0))" })
                    }
                }
            }

            PanelSection {
                ToggleRow(title: "Hide when idle", icon: "eye.slash", isOn: $model.state.settings.hideIdleCursor)
                if model.settings.hideIdleCursor {
                    SliderRow(title: "Hide after", icon: "timer",
                              value: $model.state.settings.idleSeconds, range: 1...8, defaultValue: defaults.idleSeconds,
                              format: { String(format: "%.0f s", $0) })
                }
            }
        }
    }

    /// Moving Tension/Friction by hand switches the style to "Custom".
    private func customBinding(_ key: WritableKeyPath<RenderSettings, Double>) -> Binding<Double> {
        Binding(
            get: { model.settings[keyPath: key] },
            set: { newValue in
                var st = model.settings
                st[keyPath: key] = newValue
                st.cursorMotion = .custom
                model.settings = st
            }
        )
    }
}

/// The little graph of how the cursor eases into place (like Canvid's Customize view).
struct SpringCurveView: View {
    let tension: Double
    let friction: Double

    var body: some View {
        let values = TensionSpring.curve(tension: tension, friction: friction)
        let top = max(1.15, (values.max() ?? 1) * 1.05)
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let points = values.enumerated().map { i, v in
                CGPoint(x: w * CGFloat(i) / CGFloat(values.count - 1), y: h - h * v / top)
            }
            ZStack {
                Path { p in
                    p.move(to: CGPoint(x: 0, y: h))
                    points.forEach { p.addLine(to: $0) }
                    p.addLine(to: CGPoint(x: w, y: h))
                    p.closeSubpath()
                }
                .fill(Theme.accentSoft)
                Path { p in
                    p.addLines(points)
                }
                .stroke(Theme.accent, lineWidth: 1.5)
                Path { p in
                    let y = h - h / top
                    p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: w, y: y))
                }
                .stroke(Theme.hairline, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline))
        .animation(Theme.spring, value: tension)
        .animation(Theme.spring, value: friction)
    }
}

struct CursorStyleGlyph: View {
    let style: CursorStyle
    var body: some View {
        switch style {
        case .mac:
            Image(systemName: "cursorarrow").font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
        case .windows:
            Image(systemName: "cursorarrow").font(.system(size: 20, weight: .regular)).foregroundStyle(Color(white: 0.85))
        case .touch:
            Circle().fill(Color(white: 0.5).opacity(0.7)).frame(width: 18, height: 18)
                .overlay(Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1.5))
        }
    }
}

// MARK: - Camera

struct CameraPanel: View {
    @ObservedObject var model: EditorModel
    private let defaults = RenderSettings()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Camera", icon: "web.camera")
            if !model.hasCamera {
                PanelSection {
                    Label("This recording has no camera video. Turn on the camera before recording to get a camera bubble.",
                          systemImage: "video.slash")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            } else {
                PanelSection {
                    ToggleRow(title: "Show camera", icon: "person.crop.circle", isOn: $model.state.settings.showCamera)
                    Text("Shape").font(.system(size: 12, weight: .medium))
                    let current = BubbleShape.matching(aspect: model.settings.cameraAspect,
                                                       roundness: model.settings.cameraRoundness)
                    HStack(spacing: 5) {
                        ForEach(BubbleShape.allCases) { shape in
                            Button {
                                withAnimation(Theme.spring) { model.setBubbleShape(shape) }
                            } label: {
                                VStack(spacing: 5) {
                                    BubbleGlyph(aspect: shape.aspect.value, roundness: shape.roundness, height: 22)
                                        .frame(height: 26)
                                    Text(shape.label).font(.system(size: 10, weight: .semibold)).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .glass(cornerRadius: 10, highlighted: current == shape)
                            }
                            .buttonStyle(PressableStyle())
                            .help(shape.label)
                        }
                    }
                    if current == nil {
                        Text("Custom roundness — pick a shape to reset it.")
                            .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    }
                }

                PanelSection {
                    Text("Camera position").font(.system(size: 12, weight: .medium))
                    PositionGrid(selection: $model.state.settings.cameraPosition,
                                 aspect: model.previewAspect)
                    ToggleRow(title: "Mirror camera", icon: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                              isOn: $model.state.settings.cameraMirror)
                    ToggleRow(title: "Outline", icon: "circle.dashed",
                              isOn: $model.state.settings.cameraOutline)
                    ToggleRow(title: "Shadow", icon: "shadow",
                              isOn: $model.state.settings.cameraShadow)
                }

                PanelSection {
                    SliderRow(title: "Camera sync", icon: "waveform.and.person.filled",
                              subtitle: "If your lips move after the sound (USB cameras like DJI are often a little late), drag right until they match. Remembered for this camera.",
                              value: $model.state.settings.cameraDelay, range: -0.3...1.0, defaultValue: 0,
                              format: { v in
                                  let ms = Int((v * 1000).rounded())
                                  return ms == 0 ? "In sync" : (ms > 0 ? "\(ms) ms late" : "\(-ms) ms early")
                              })
                }

                PanelSection {
                    SliderRow(title: "Roundness", icon: "circle.dashed",
                              value: $model.state.settings.cameraRoundness, range: 0...1, defaultValue: defaults.cameraRoundness)
                    SliderRow(title: "Offset", icon: "arrow.down.right.and.arrow.up.left",
                              subtitle: "The distance between the camera and the edge",
                              value: $model.state.settings.cameraOffset, range: 0...0.1, defaultValue: defaults.cameraOffset,
                              format: { "\(Int(($0 / 0.1 * 100).rounded()))%" })
                    SliderRow(title: "Size", icon: "person.crop.square",
                              subtitle: "The size of the camera when it's not zoomed in",
                              value: $model.state.settings.cameraSize, range: 0.12...0.6, defaultValue: defaults.cameraSize,
                              format: { String(format: "%.1f%%", $0 * 100) })
                }

                PanelSection {
                    Text("Camera during zoom").font(.system(size: 12, weight: .medium))
                    Text("Choose what the camera does during zoom.").font(.system(size: 10.5)).foregroundStyle(.secondary)
                    ChipPicker(options: CameraZoomBehavior.allCases, selection: $model.state.settings.cameraDuringZoom) { $0.label }
                }
            }
        }
    }
}

/// 3×3 grid to place the camera (like Canvid's Camera Position).
struct PositionGrid: View {
    @Binding var selection: Int
    let aspect: CGFloat

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.03))
                Path { p in
                    for i in 1..<3 {
                        p.move(to: CGPoint(x: w * CGFloat(i) / 3, y: 0)); p.addLine(to: CGPoint(x: w * CGFloat(i) / 3, y: h))
                        p.move(to: CGPoint(x: 0, y: h * CGFloat(i) / 3)); p.addLine(to: CGPoint(x: w, y: h * CGFloat(i) / 3))
                    }
                }
                .stroke(Theme.hairline, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                ForEach(0..<9, id: \.self) { cell in
                    let col = CGFloat(cell % 3), row = CGFloat(cell / 3)
                    Rectangle().fill(Color.clear).contentShape(Rectangle())
                        .frame(width: w / 3, height: h / 3)
                        .offset(x: col * w / 3, y: row * h / 3)
                        .onTapGesture { withAnimation(Theme.spring) { selection = cell } }
                }
                let col = CGFloat(selection % 3), row = CGFloat(selection / 3)
                let size = min(w, h) / 3 * 0.62
                RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                    .fill(Theme.plumGradient)
                    .overlay(RoundedRectangle(cornerRadius: size * 0.25, style: .continuous).strokeBorder(Theme.lilac.opacity(0.6)))
                    .overlay(Image(systemName: "person.fill").font(.system(size: size * 0.4)).foregroundStyle(Theme.lilac))
                    .frame(width: size, height: size)
                    .offset(x: col * w / 3 + (w / 3 - size) / 2, y: row * h / 3 + (h / 3 - size) / 2)
                    .allowsHitTesting(false)
            }
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline))
        }
        .aspectRatio(max(aspect, 0.8), contentMode: .fit)
    }
}

// MARK: - Zoom

struct ZoomPanel: View {
    @ObservedObject var model: EditorModel
    private let defaults = RenderSettings()

    var body: some View {
        if let zoom = model.selectedZoom {
            selectedZoom(zoom)
        } else {
            overview
        }
    }

    private func selectedZoom(_ zoom: ZoomBlock) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                withAnimation(Theme.spring) { model.selectedZoomID = nil }
            } label: {
                Label("Close Zoom Settings", systemImage: "chevron.left")
            }
            .buttonStyle(ChipStyle(selected: false))

            PanelSection {
                Text("Zoom mode").font(.system(size: 12, weight: .medium))
                HStack(spacing: 6) {
                    Button { model.updateZoom(zoom.id) { $0.followCursor = true } } label: {
                        Label("Auto", systemImage: "cursorarrow")
                    }
                    .buttonStyle(ChipStyle(selected: zoom.followCursor))
                    Button { model.updateZoom(zoom.id) { $0.followCursor = false } } label: {
                        Label("Manual", systemImage: "scope")
                    }
                    .buttonStyle(ChipStyle(selected: !zoom.followCursor))
                }
                Text(zoom.followCursor
                     ? "The zoomed view gently follows your cursor so it stays visible."
                     : "The zoom stays on the point you pick below.")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
                if !zoom.followCursor {
                    ZoomTargetPad(x: zoom.centerX, y: zoom.centerY, aspect: model.sourceAspect) { x, y in
                        model.updateZoom(zoom.id) { $0.centerX = x; $0.centerY = y }
                    }
                }
            }

            PanelSection {
                SliderRow(title: "Zoom level", icon: "plus.magnifyingglass",
                          subtitle: "How close to zoom during this zoom",
                          value: Binding(get: { zoom.scale }, set: { v in model.updateZoom(zoom.id) { $0.scale = v } }),
                          range: 1.2...4, defaultValue: model.settings.defaultZoom,
                          format: { String(format: "%.1f×", $0) })
                HStack {
                    Label(String(format: "%.2fs long", zoom.duration), systemImage: "clock")
                    Spacer()
                    Label(EditorView.time(zoom.start), systemImage: "arrow.right.to.line")
                }
                .font(.system(size: 10.5)).foregroundStyle(.secondary)
            }

            VStack(spacing: 8) {
                Button { model.state.settings.defaultZoom = zoom.scale } label: {
                    Label("Set as default", systemImage: "star").frame(maxWidth: .infinity)
                }
                .buttonStyle(ChipStyle(selected: false))
                Button { model.applyZoomLevelToAll(zoom.scale) } label: {
                    Label("Apply to all zooms", systemImage: "square.stack.3d.up").frame(maxWidth: .infinity)
                }
                .buttonStyle(ChipStyle(selected: false))
                Button(role: .destructive) { model.deleteZoom(zoom.id) } label: {
                    Label("Delete Zoom", systemImage: "trash").frame(maxWidth: .infinity)
                        .foregroundStyle(Theme.recordRed)
                }
                .buttonStyle(ChipStyle(selected: false))
            }
        }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Zoom", icon: "plus.magnifyingglass")
            PanelSection {
                ToggleRow(title: "Auto zoom on clicks", icon: "cursorarrow.click.2", isOn: $model.state.settings.autoZoom)
                Button { model.regenerateAutoZooms() } label: {
                    Label("Re-detect zooms from clicks", systemImage: "wand.and.rays").frame(maxWidth: .infinity)
                }
                .buttonStyle(ChipStyle(selected: false))
                .disabled(!model.settings.autoZoom)
                Button { model.addZoom() } label: {
                    Label("Add zoom at playhead", systemImage: "plus").frame(maxWidth: .infinity)
                }
                .buttonStyle(ChipStyle(selected: true))
            }
            PanelSection {
                SliderRow(title: "Stay zoomed", icon: "timer",
                          subtitle: "How long the zoom stays after a click. Clicks closer together than this become one longer zoom; further apart, they zoom separately.",
                          value: Binding(get: { model.settings.zoomHold }, set: { model.setZoomHold($0) }),
                          range: 0.5...5, defaultValue: 1.5,
                          format: { String(format: "%.1f s", $0) })
            }
            PanelSection {
                SliderRow(title: "Default zoom level", icon: "plus.magnifyingglass",
                          value: $model.state.settings.defaultZoom, range: 1.2...4, defaultValue: defaults.defaultZoom,
                          format: { String(format: "%.1f×", $0) })
                SliderRow(title: "Zoom speed", icon: "hare",
                          subtitle: "Slow and floaty … quick and snappy",
                          value: $model.state.settings.zoomSpeed, range: 0...1, defaultValue: defaults.zoomSpeed)
            }
            if !model.state.zooms.isEmpty {
                PanelSection {
                    Text("Zooms (\(model.state.zooms.count))").font(.system(size: 12, weight: .medium))
                    ForEach(model.state.zooms) { z in
                        Button {
                            model.selectedZoomID = z.id
                            model.seek(toSource: z.start)
                        } label: {
                            HStack {
                                Image(systemName: z.isAuto ? "wand.and.stars" : "hand.point.up.left").foregroundStyle(Theme.lilac)
                                Text(EditorView.time(z.start))
                                Spacer()
                                Text(String(format: "%.1f×  ·  %.1fs", z.scale, z.duration)).foregroundStyle(.secondary)
                            }
                            .font(.system(size: 11.5))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

/// Drag the dot to choose where a Manual zoom points.
struct ZoomTargetPad: View {
    let x: Double
    let y: Double
    let aspect: CGFloat
    let onChange: (Double, Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.04))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline))
                Circle()
                    .fill(Theme.violet)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                    .frame(width: 16, height: 16)
                    .offset(x: CGFloat(x) * w - 8, y: CGFloat(y) * h - 8)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                onChange(min(max(Double(v.location.x / w), 0), 1), min(max(Double(v.location.y / h), 0), 1))
            })
        }
        .aspectRatio(aspect, contentMode: .fit)
    }
}

// MARK: - Audio

struct AudioPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Audio", icon: "speaker.wave.2")
            if model.audioKinds.isEmpty {
                PanelSection {
                    Label("This recording has no sound.", systemImage: "speaker.slash")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            if model.audioKinds.contains("mic") {
                PanelSection {
                    ToggleRow(title: "Enhance voice (podcast sound)", icon: "waveform.badge.plus",
                              isOn: $model.state.settings.audioEnhance)
                    Text("Reduces room echo, reverb and background noise, evens out loud and quiet parts, and adds warmth and clarity — crisp, like a podcast mic. Your original audio is kept.")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    SliderRow(title: "Voice volume boost", icon: "speaker.wave.3.fill",
                              subtitle: "Makes your voice louder without distorting",
                              value: $model.state.settings.audioBoostDB, range: 0...12, defaultValue: 0,
                              format: { String(format: "+%.0f dB", $0.rounded()) })
                    if let p = model.enhanceProgress {
                        HStack(spacing: 8) {
                            Text("Processing").font(.system(size: 10.5)).foregroundStyle(.secondary)
                            ProgressView(value: p).tint(Theme.violet)
                            Text("\(Int(p * 100))%").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
                            Button("Cancel") { model.cancelEnhancing() }.buttonStyle(ChipStyle(selected: false))
                        }
                    }
                }
                PanelSection {
                    ToggleRow(title: "Mute microphone", icon: model.settings.micMuted ? "mic.slash.fill" : "mic.fill",
                              isOn: $model.state.settings.micMuted)
                    if !model.settings.micMuted {
                        SliderRow(title: "Microphone volume", icon: "mic.fill",
                                  value: $model.state.settings.micVolume, range: 0...2, defaultValue: 1)
                    }
                }
            }
            if model.audioKinds.contains("system") {
                PanelSection {
                    ToggleRow(title: "Mute Mac sound", icon: model.settings.systemMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                              isOn: $model.state.settings.systemMuted)
                    if !model.settings.systemMuted {
                        SliderRow(title: "Mac sound volume", icon: "speaker.wave.2.fill",
                                  value: $model.state.settings.systemVolume, range: 0...2, defaultValue: 0.8)
                    }
                }
            }
            if !model.audioKinds.isEmpty {
                Text("Muting also applies to the exported video. Your original recording is never changed.")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
        }
    }
}

/// Little drawing of a camera bubble shape (dark purple glass with a lilac person).
struct BubbleGlyph: View {
    let aspect: Double
    let roundness: Double
    var height: CGFloat = 22

    var body: some View {
        let w = height * CGFloat(aspect), h = height
        let r = CGFloat(roundness) * min(w, h) / 2
        RoundedRectangle(cornerRadius: r, style: .continuous)
            .fill(Theme.plumGradient)
            .overlay(RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(Theme.lilac.opacity(0.55), lineWidth: 1))
            .frame(width: w, height: h)
            .overlay(Image(systemName: "person.fill").font(.system(size: h * 0.42)).foregroundStyle(Theme.lilac))
    }
}


// MARK: - Color

struct ColorPanel: View {
    @ObservedObject var model: EditorModel
    @State private var target: Target = .screen

    enum Target: String, CaseIterable, Identifiable {
        case screen = "Screen", camera = "Camera"
        var id: String { rawValue }
    }

    private var grade: Binding<ColorGrade> {
        target == .screen ? $model.state.settings.screenGrade : $model.state.settings.cameraGrade
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Color", icon: "camera.filters")
            if model.hasCamera {
                Picker("", selection: $target) {
                    ForEach(Target.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            PanelSection {
                HStack {
                    Text("Looks").font(.system(size: 12, weight: .semibold))
                    Spacer()
                    if !grade.wrappedValue.isNeutral {
                        Button("Reset all") { withAnimation(Theme.spring) { grade.wrappedValue = ColorGrade() } }
                            .buttonStyle(ChipStyle(selected: false))
                    }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    ForEach(ColorLook.allCases) { look in
                        LookTile(look: look, selected: grade.wrappedValue.look == look) {
                            withAnimation(Theme.spring) { grade.wrappedValue.look = look }
                        }
                    }
                }
                if grade.wrappedValue.look != .natural {
                    SliderRow(title: "Intensity", icon: "dial.medium", value: grade.amount, range: 0...1, defaultValue: 1)
                }
            }
            PanelSection {
                Text("Light").font(.system(size: 12, weight: .semibold))
                signed("Exposure", "plusminus.circle", grade.adjust.exposure)
                signed("Contrast", "circle.lefthalf.filled", grade.adjust.contrast)
                signed("Highlights", "sun.max", grade.adjust.highlights)
                signed("Shadows", "moon", grade.adjust.shadows)
            }
            PanelSection {
                Text("Color").font(.system(size: 12, weight: .semibold))
                signed("Temperature", "thermometer.medium", grade.adjust.temperature, hint: "Left = cooler (blue), right = warmer (orange)")
                signed("Tint", "drop.halffull", grade.adjust.tint, hint: "Left = greener, right = more magenta")
                signed("Saturation", "drop.fill", grade.adjust.saturation)
                signed("Vibrance", "sparkles", grade.adjust.vibrance, hint: "Boosts dull colors but keeps skin natural")
            }
            Text("A look sets the style; the sliders fine-tune on top. Changes show in the preview and in every export.")
                .font(.system(size: 10.5)).foregroundStyle(.secondary)
        }
    }

    private func signed(_ title: String, _ icon: String, _ value: Binding<Double>, hint: String? = nil) -> some View {
        SliderRow(title: title, icon: icon, subtitle: hint, value: value, range: -1...1, defaultValue: 0,
                  format: { String(format: "%+.0f", $0 * 100) })
    }
}

/// A look button with a tiny preview of how it changes skin, sky, purple and gray.
private struct LookTile: View {
    let look: ColorLook
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                HStack(spacing: 0) {
                    ForEach(Array(ColorCube.previewColors(look).enumerated()), id: \.offset) { _, color in
                        Rectangle().fill(color)
                    }
                }
                .frame(height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                Text(look.label).font(.system(size: 10.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? Theme.accentSoft : Color.white.opacity(0.03)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(selected ? Theme.accent : Theme.hairline, lineWidth: selected ? 1.5 : 1))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Transcript

struct TranscriptPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Transcript", icon: "text.quote")
            if let p = model.transcriptProgress {
                PanelSection {
                    Text("Making the transcript…").font(.system(size: 12, weight: .medium))
                    HStack(spacing: 8) {
                        ProgressView(value: p).tint(Theme.violet)
                        Text("\(Int(p * 100))%").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    Button("Cancel") { model.cancelTranscript() }.buttonStyle(ChipStyle(selected: false))
                }
            } else if let transcript = model.transcript, !transcript.words.isEmpty {
                let removedIDs = model.removedWordIDs()
                PanelSection {
                    HStack {
                        Label("\(transcript.words.count) words", systemImage: "text.word.spacing")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.lilac)
                        Spacer()
                        let removed = removedIDs.count
                        if removed > 0 {
                            Text("\(removed) deleted").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    Text("Click words to select them, then delete them from the video. Deleted words are crossed out — select them and click Restore to bring them back.")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        let selectedRemoved = model.selectedWordIDs.contains { removedIDs.contains($0) }
                        let selectedKept = model.selectedWordIDs.contains { !removedIDs.contains($0) }
                        Button { model.deleteSelectedWords() } label: { Label("Delete", systemImage: "scissors") }
                            .buttonStyle(ChipStyle(selected: selectedKept)).disabled(!selectedKept)
                        Button { model.restoreSelectedWords() } label: { Label("Restore", systemImage: "arrow.uturn.backward") }
                            .buttonStyle(ChipStyle(selected: false)).disabled(!selectedRemoved)
                        Spacer()
                        Button("Clear") { model.selectedWordIDs = [] }
                            .buttonStyle(ChipStyle(selected: false)).disabled(model.selectedWordIDs.isEmpty)
                    }
                    Button { model.selectFillerWords() } label: { Label("Select “um” and “uh”", systemImage: "wand.and.stars") }
                        .buttonStyle(ChipStyle(selected: false))
                }
                PanelSection {
                    // Paragraphs of 120 words, drawn only when scrolled into view: a 2-hour transcript
                    // (15–20k words) laid out as one block froze the panel.
                    let paragraphs = stride(from: 0, to: transcript.words.count, by: 120).map { start in
                        Array(transcript.words[start..<min(start + 120, transcript.words.count)])
                    }
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(paragraphs.indices, id: \.self) { index in
                            WordFlow(spacing: 3, lineSpacing: 5) {
                                ForEach(paragraphs[index]) { word in
                                    WordChip(word: word, selected: model.selectedWordIDs.contains(word.id),
                                             removed: removedIDs.contains(word.id))
                                        .onTapGesture { model.toggleSelection(word) }
                                        .simultaneousGesture(TapGesture(count: 2).onEnded { model.seek(toSource: word.start) })
                                        .help(String(format: "%.1f s — double-click to jump here", word.start))
                                }
                            }
                        }
                    }
                }
                Button { model.makeTranscript() } label: { Label("Make transcript again", systemImage: "arrow.clockwise") }
                    .buttonStyle(ChipStyle(selected: false))
            } else {
                PanelSection {
                    Text(model.audioKinds.isEmpty
                         ? "This recording has no sound, so there is nothing to transcribe."
                         : "The transcript is made automatically when you open a recording. If it did not work (see the message below), try again:")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    if !model.audioKinds.isEmpty {
                        Button { model.makeTranscript() } label: {
                            Label("Try again", systemImage: "arrow.clockwise")
                                .font(.system(size: 12, weight: .semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(ChipStyle(selected: true))
                    }
                    Text("Uses Apple's speech recognition on this Mac. macOS asks for permission the first time.")
                        .font(.system(size: 10)).foregroundStyle(.tertiary)
                }
            }
            if let message = model.transcriptMessage {
                Label(message, systemImage: "info.circle").font(.system(size: 11)).foregroundStyle(.orange)
            }
        }
    }
}

private struct WordChip: View {
    let word: TranscriptWord
    let selected: Bool
    let removed: Bool

    var body: some View {
        Text(word.text)
            .font(.system(size: 12))
            .strikethrough(removed, color: Theme.lilac)
            .foregroundStyle(removed ? Color.secondary.opacity(0.6) : Color.primary)
            .padding(.horizontal, 4).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(selected ? Theme.accent.opacity(0.45) : Color.clear))
            .contentShape(Rectangle())
    }
}

/// Lays words out left-to-right and wraps them onto new lines, like text.
struct WordFlow: Layout {
    var spacing: CGFloat = 4
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // SwiftUI sometimes asks with no width or an infinite one: then use the panel's normal width.
        var width: CGFloat = 250
        if let w = proposal.width, w.isFinite, w > 40 { width = w }
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { x = 0; y += lineHeight + lineSpacing; lineHeight = 0 }
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: width, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX { x = bounds.minX; y += lineHeight + lineSpacing; lineHeight = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}


// MARK: - Vertical layout (9:16)

/// Split screen / Centered / Follow cursor, with sizes and camera shapes. Only shown for vertical videos.
struct VerticalLayoutSection: View {
    @ObservedObject var model: EditorModel

    private var layout: VerticalLayout { model.settings.verticalLayout }

    var body: some View {
        PanelSection {
            Text("Vertical layout").font(.system(size: 12, weight: .semibold))
            HStack(spacing: 6) {
                ForEach(VerticalLayout.allCases) { option in
                    Button {
                        withAnimation(Theme.spring) { model.state.settings.verticalLayout = option }
                    } label: {
                        VStack(spacing: 5) {
                            LayoutGlyph(layout: option, selected: layout == option)
                            Text(option.label).font(.system(size: 10, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(layout == option ? Theme.accentSoft : Color.white.opacity(0.03)))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(layout == option ? Theme.accent : Theme.hairline, lineWidth: layout == option ? 1.5 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            Text(layout.subtitle).font(.system(size: 10.5)).foregroundStyle(.secondary)

            switch layout {
            case .split:
                if model.hasCamera {
                    ToggleRow(title: "Camera on top", icon: "arrow.up.arrow.down",
                              isOn: $model.state.settings.splitCameraOnTop)
                }
                SliderRow(title: "Screen area", icon: "rectangle.split.1x2", subtitle: "How much of the height the screen gets",
                          value: $model.state.settings.splitRatio, range: 0.3...0.7, defaultValue: 0.5)
                if model.hasCamera {
                    ToggleRow(title: "Camera fills the bottom", icon: "rectangle.bottomhalf.filled",
                              isOn: $model.state.settings.splitCameraFill)
                    if !model.settings.splitCameraFill {
                        cameraShapes
                        SliderRow(title: "Camera size", icon: "person.crop.square",
                                  value: $model.state.settings.splitCameraSize, range: 0.3...1, defaultValue: 0.85)
                    }
                    SliderRow(title: "Camera roundness", icon: "circle.dashed",
                              value: $model.state.settings.cameraRoundness, range: 0...1, defaultValue: 0.3)
                }
            case .center:
                SliderRow(title: "Screen size", icon: "arrow.left.and.right",
                          value: $model.state.settings.verticalScreenSize, range: 0.5...1, defaultValue: 1)
                SliderRow(title: "Screen position", icon: "arrow.up.and.down", subtitle: "Move the screen up or down",
                          value: $model.state.settings.screenOffsetY, range: -1...1, defaultValue: 0,
                          format: { $0 == 0 ? "Middle" : ($0 < 0 ? "Up \(Int(-$0 * 100))%" : "Down \(Int($0 * 100))%") })
                if model.hasCamera {
                    cameraShapes
                    SliderRow(title: "Camera size", icon: "person.crop.square",
                              value: $model.state.settings.cameraSize, range: 0.15...0.9, defaultValue: 0.45)
                    Text("Place the camera with Camera → Camera position.")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
            case .free:
                freeformControls
            case .follow:
                Text("The screen is cropped to fill the vertical frame and pans with your cursor.")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Freeform

    private struct FreeArrangement: Identifiable {
        let id: String
        let screen: (x: Double, y: Double, scale: Double)
        let camera: (x: Double, y: Double, size: Double)
        let shape: BubbleShape
    }

    private let arrangements: [FreeArrangement] = [
        FreeArrangement(id: "Screen top · You bottom", screen: (0.5, 0.27, 1.0), camera: (0.5, 0.72, 0.9), shape: .wide),
        FreeArrangement(id: "You top · Screen bottom", screen: (0.5, 0.73, 1.0), camera: (0.5, 0.28, 0.9), shape: .wide),
        FreeArrangement(id: "Big screen + bubble", screen: (0.5, 0.45, 1.6), camera: (0.5, 0.82, 0.36), shape: .circle),
        FreeArrangement(id: "Big you + small screen", screen: (0.5, 0.2, 0.85), camera: (0.5, 0.62, 1.0), shape: .tall),
    ]

    @ViewBuilder
    private var freeformControls: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
            ForEach(arrangements) { a in
                Button(a.id) {
                    withAnimation(Theme.spring) {
                        var st = model.state.settings
                        st.freeScreenX = a.screen.x; st.freeScreenY = a.screen.y; st.freeScreenScale = a.screen.scale
                        st.freeCameraX = a.camera.x; st.freeCameraY = a.camera.y; st.freeCameraSize = a.camera.size
                        st.cameraAspect = a.shape.aspect; st.cameraRoundness = a.shape.roundness
                        model.state.settings = st
                    }
                }
                .buttonStyle(ChipStyle(selected: false))
            }
        }
        Text("Screen recording").font(.system(size: 11.5, weight: .semibold)).padding(.top, 4)
        SliderRow(title: "Size", icon: "arrow.up.left.and.arrow.down.right",
                  subtitle: "Above 100% the screen is bigger than the frame (edges are cropped)",
                  value: $model.state.settings.freeScreenScale, range: 0.4...2.5, defaultValue: 1)
        SliderRow(title: "Left ↔ Right", icon: "arrow.left.and.right",
                  value: $model.state.settings.freeScreenX, range: -0.25...1.25, defaultValue: 0.5,
                  format: { Self.positionText($0, low: "Left", high: "Right") })
        SliderRow(title: "Up ↕ Down", icon: "arrow.up.and.down",
                  value: $model.state.settings.freeScreenY, range: -0.1...1.1, defaultValue: 0.3,
                  format: { Self.positionText($0, low: "Up", high: "Down") })
        if model.hasCamera {
            Text("Camera").font(.system(size: 11.5, weight: .semibold)).padding(.top, 4)
            cameraShapes
            SliderRow(title: "Size", icon: "person.crop.square",
                      value: $model.state.settings.freeCameraSize, range: 0.2...1.2, defaultValue: 0.8)
            SliderRow(title: "Left ↔ Right", icon: "arrow.left.and.right",
                      value: $model.state.settings.freeCameraX, range: 0...1, defaultValue: 0.5,
                      format: { Self.positionText($0, low: "Left", high: "Right") })
            SliderRow(title: "Up ↕ Down", icon: "arrow.up.and.down",
                      value: $model.state.settings.freeCameraY, range: 0...1, defaultValue: 0.75,
                      format: { Self.positionText($0, low: "Up", high: "Down") })
            SliderRow(title: "Roundness", icon: "circle.dashed",
                      value: $model.state.settings.cameraRoundness, range: 0...1, defaultValue: 0.3)
            ToggleRow(title: "Camera behind the screen", icon: "square.3.layers.3d.down.backward",
                      isOn: $model.state.settings.freeCameraBehind)
        }
    }

    /// 0.5 → "Middle"; lower → "Left 20%"; higher → "Right 20%".
    static func positionText(_ v: Double, low: String, high: String) -> String {
        let d = Int(((v - 0.5) * 200).rounded())
        return d == 0 ? "Middle" : (d < 0 ? "\(low) \(-d)%" : "\(high) \(d)%")
    }

    /// Wide / Square / Circle / Tall — the same shapes as the Camera tab.
    private var cameraShapes: some View {
        HStack(spacing: 6) {
            ForEach([BubbleShape.wide, .square, .circle, .tall]) { shape in
                let selected = BubbleShape.matching(aspect: model.settings.cameraAspect,
                                                    roundness: model.settings.cameraRoundness) == shape
                Button {
                    withAnimation(Theme.spring) {
                        model.state.settings.cameraAspect = shape.aspect
                        model.state.settings.cameraRoundness = shape.roundness
                    }
                } label: {
                    VStack(spacing: 4) {
                        BubbleGlyph(aspect: shape.aspect.value, roundness: shape.roundness, height: 18)
                            .frame(height: 22)
                        Text(shape.label).font(.system(size: 10))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(selected ? Theme.accentSoft : Color.white.opacity(0.03)))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(selected ? Theme.accent : Theme.hairline))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Tiny drawing of each vertical layout.
private struct LayoutGlyph: View {
    let layout: VerticalLayout
    let selected: Bool

    var body: some View {
        let tint = selected ? Theme.accent : Color.white.opacity(0.45)
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
            switch layout {
            case .split:
                VStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 1.5).fill(tint).frame(width: 20, height: 12)
                    Spacer().frame(height: 3)
                    RoundedRectangle(cornerRadius: 2).fill(tint.opacity(0.6)).frame(width: 20, height: 16)
                        .overlay(Image(systemName: "person.fill").font(.system(size: 8)).foregroundStyle(.black.opacity(0.6)))
                }
            case .center:
                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 1.5).fill(tint).frame(width: 20, height: 12)
                    Circle().fill(tint.opacity(0.7)).frame(width: 9, height: 9).offset(x: 2, y: 14)
                }
            case .free:
                ZStack {
                    RoundedRectangle(cornerRadius: 1.5).fill(tint).frame(width: 18, height: 11).offset(x: -3, y: -9)
                    RoundedRectangle(cornerRadius: 3).fill(tint.opacity(0.65)).frame(width: 13, height: 13).offset(x: 4, y: 8)
                    Image(systemName: "arrow.up.and.down.and.arrow.left.and.right").font(.system(size: 7))
                        .foregroundStyle(.white.opacity(0.7)).offset(x: 6, y: -16)
                }
            case .follow:
                RoundedRectangle(cornerRadius: 2).fill(tint).frame(width: 22, height: 40)
                    .overlay(Image(systemName: "cursorarrow").font(.system(size: 9)).foregroundStyle(.black.opacity(0.6)))
            }
        }
        .frame(width: 28, height: 48)
    }
}
