import AppKit
import SwiftUI

/// Capro's look: almost-black, very dark purple accents, frosted glass, soft springy motion.
enum Theme {
    /// THE one purple used for every accent: selected states, toggles, sliders, icons, buttons.
    static let accent = Color(red: 0.49, green: 0.36, blue: 0.98)       // #7D5CFA
    /// The same purple, see-through — for selected backgrounds.
    static let accentSoft = Color(red: 0.49, green: 0.36, blue: 0.98).opacity(0.22)

    // Older names now all point at the same purple (no multi-colour gradients).
    static let violet = accent
    static let indigo = accent
    static let magenta = accent
    static let lilac = accent
    static let plum = accentSoft
    static let plumDeep = accentSoft
    static let recordRed = Color(red: 1.0, green: 0.27, blue: 0.33)

    // Blacks
    static let ink = Color(red: 0.02, green: 0.012, blue: 0.035)        // window background
    static let glassFill = Color.white.opacity(0.035)
    static let hairline = Color.white.opacity(0.08)

    /// Flat fills (kept as "gradients" with one colour so existing views keep working).
    static let brandGradient = LinearGradient(colors: [accent, accent], startPoint: .top, endPoint: .bottom)
    static let plumGradient = LinearGradient(colors: [accentSoft, accentSoft], startPoint: .top, endPoint: .bottom)

    /// The default spring used everywhere, so all motion feels the same.
    static let spring = Animation.spring(response: 0.32, dampingFraction: 0.86)
}

/// The window background: near-black with a faint hint of the purple wallpaper and two soft glows.
struct BrandBackground: View {
    var body: some View {
        ZStack {
            Theme.ink
            GeometryReader { geo in
                Image("Wallpaper")
                    .resizable()
                    .scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    .opacity(0.16)
            }
            RadialGradient(colors: [Theme.plum.opacity(0.55), .clear],
                           center: .init(x: 0.9, y: 1.1), startRadius: 0, endRadius: 700)
            RadialGradient(colors: [Theme.plum.opacity(0.30), .clear],
                           center: .init(x: 0.05, y: -0.1), startRadius: 0, endRadius: 500)
        }
        .ignoresSafeArea()
    }
}

/// Glass surface: a dark see-through layer with a soft top light and a light edge.
/// Deliberately NO live blur and NO shadow here — those are re-drawn every frame when anything
/// behind or inside changes (live video, hover), which made the app feel heavy.
struct Glass: ViewModifier {
    var cornerRadius: CGFloat = 16
    var highlighted = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(
                shape.fill(
                    highlighted ? Theme.accentSoft : Color(white: 0.085).opacity(0.85)
                )
            )
            .overlay(
                shape.strokeBorder(highlighted ? Theme.accent : Theme.hairline, lineWidth: 1)
            )
    }
}

extension View {
    func glass(cornerRadius: CGFloat = 16, highlighted: Bool = false) -> some View {
        modifier(Glass(cornerRadius: cornerRadius, highlighted: highlighted))
    }
}

/// Buttons gently shrink when pressed.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.965 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// A rounded glass card with a title row and optional accessory (usually a toggle).
struct Card<Accessory: View, Content: View>: View {
    let title: String
    let systemImage: String
    let accessory: Accessory
    let content: Content

    init(_ title: String, systemImage: String,
         @ViewBuilder accessory: () -> Accessory,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                IconBadge(systemName: systemImage, size: 28)
                Text(title).font(.system(size: 13.5, weight: .semibold))
                Spacer()
                accessory
            }
            content
        }
        .padding(15)
        .glass()
    }
}

extension Card where Accessory == EmptyView {
    init(_ title: String, systemImage: String, @ViewBuilder content: () -> Content) {
        self.init(title, systemImage: systemImage, accessory: { EmptyView() }, content: content)
    }
}

/// A big selectable glass tile (Full Screen / Window, camera shapes). Lifts on hover, glows when selected.
struct SelectTile<Icon: View>: View {
    let title: String
    let subtitle: String?
    let isSelected: Bool
    let action: () -> Void
    let icon: Icon

    init(title: String, subtitle: String? = nil, isSelected: Bool, action: @escaping () -> Void,
         @ViewBuilder icon: () -> Icon) {
        self.title = title
        self.subtitle = subtitle
        self.isSelected = isSelected
        self.action = action
        self.icon = icon()
    }

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                icon
                    .frame(height: 30)
                    .foregroundStyle(isSelected ? Theme.lilac : Theme.lilac.opacity(0.6))
                Text(title).font(.system(size: 12, weight: .semibold))
                if let subtitle {
                    Text(subtitle).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .glass(cornerRadius: 12, highlighted: isSelected)
            .scaleEffect(hovering && !isSelected ? 1.02 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.spring, value: isSelected)
        .animation(.easeOut(duration: 0.18), value: hovering)
    }
}

/// Little drawing of each camera frame shape (dark purple glass with a lilac person).
struct CameraShapeGlyph: View {
    let shape: CameraShape
    var body: some View {
        let h: CGFloat = 26
        let w = h * CGFloat(shape.aspect)
        let r = h * CGFloat(shape.cornerFraction)
        RoundedRectangle(cornerRadius: r, style: .continuous)
            .fill(Theme.plumGradient)
            .overlay(RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(Theme.lilac.opacity(0.45), lineWidth: 1))
            .frame(width: w, height: h)
            .overlay(Image(systemName: "person.fill")
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 12))
                .foregroundStyle(Theme.lilac))
    }
}

/// A real SF Symbol on a very dark purple glass square (lilac symbol, soft top shine).
/// `tint` only changes the symbol colour for warnings (e.g. .orange).
struct IconBadge: View {
    let systemName: String
    var tint: Color = Theme.lilac
    var size: CGFloat = 26

    private var symbolColor: Color {
        tint == .orange || tint == .red || tint == .green ? tint : Theme.lilac
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
        Image(systemName: systemName)
            .symbolRenderingMode(.hierarchical)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(symbolColor)
            .frame(width: size, height: size)
            .background(shape.fill(Theme.accentSoft))
    }
}

/// One settings row: icon + label on the left, control on the right.
struct Row<Control: View>: View {
    let label: String
    let icon: String?
    let tint: Color
    let control: Control

    init(_ label: String, icon: String? = nil, tint: Color = Theme.lilac, @ViewBuilder control: () -> Control) {
        self.label = label
        self.icon = icon
        self.tint = tint
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 10) {
            if let icon { IconBadge(systemName: icon, tint: tint, size: 24) }
            Text(label).font(.system(size: 12.5)).foregroundStyle(.primary.opacity(0.85))
            Spacer(minLength: 12)
            control
        }
    }
}

/// Shows a Core Animation layer (live screen / camera video) inside SwiftUI.
/// Rounded corners and mirroring are done on the layer itself (reliable for live video).
struct LayerView: NSViewRepresentable {
    let layer: CALayer
    var cornerRadius: CGFloat = 0
    var mirrored: Bool = false

    func makeNSView(context: Context) -> LayerHostView {
        let view = LayerHostView()
        view.hosted = layer
        return view
    }

    func updateNSView(_ nsView: LayerHostView, context: Context) {
        if nsView.hosted !== layer { nsView.hosted = layer }
        nsView.cornerRadius = cornerRadius
        nsView.mirrored = mirrored
    }
}

final class LayerHostView: NSView {
    var hosted: CALayer? {
        didSet {
            oldValue?.removeFromSuperlayer()
            if let hosted { layer?.addSublayer(hosted) }
            needsLayout = true
        }
    }
    var cornerRadius: CGFloat = 0 { didSet { needsLayout = true } }
    var mirrored = false { didSet { needsLayout = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        if let hosted {
            hosted.bounds = CGRect(origin: .zero, size: bounds.size)
            hosted.position = CGPoint(x: bounds.midX, y: bounds.midY)
            hosted.setAffineTransform(mirrored ? CGAffineTransform(scaleX: -1, y: 1) : .identity)
        }
        CATransaction.commit()
    }
}
