import AlcoveCore
import AppKit

enum PortalChromeMaterialPath: Equatable {
    case styled
    case accessibilityOpaque
}

struct PortalAccessibilityOptions: Equatable {
    let reduceTransparency: Bool
    let increaseContrast: Bool
    let reduceMotion: Bool

    @MainActor
    static func current() -> PortalAccessibilityOptions {
        let workspace = NSWorkspace.shared
        return PortalAccessibilityOptions(
            reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast,
            reduceMotion: workspace.accessibilityDisplayShouldReduceMotion
        )
    }
}

enum PortalChromeMaterialResolver {
    static func resolve(accessibility: PortalAccessibilityOptions) -> PortalChromeMaterialPath {
        accessibility.reduceTransparency ? .accessibilityOpaque : .styled
    }
}

@MainActor
final class PortalChromeMaterialView: NSView {
    typealias AccessibilityProvider = @MainActor () -> PortalAccessibilityOptions

    private let chromeContentView: NSView
    private let accessibilityProvider: AccessibilityProvider
    private let notificationCenter: NotificationCenter
    private var backgroundStyle: PortalBackgroundStyle
    private var portalTint: PortalTint
    private(set) var surfaceStyle: PortalSurfaceStyle
    private var surfaceCornerRadius: CGFloat
    private var observation: PortalMaterialObservation?
    private var observationGeneration: UInt64 = 0
    private var materialConstraints: [NSLayoutConstraint] = []
    private var onAppearanceStateChanged: (() -> Void)?

    private(set) var materialPath: PortalChromeMaterialPath
    private(set) var materialView: NSView?
    private(set) var accessibility: PortalAccessibilityOptions
    private(set) var rebuildCount = 0

    init(
        contentView: NSView,
        backgroundStyle: PortalBackgroundStyle = .highTransparency,
        portalTint: PortalTint = .default,
        surfaceStyle: PortalSurfaceStyle = .liquidGlass,
        cornerRadius: CGFloat = 24,
        accessibilityProvider: @escaping AccessibilityProvider = {
            PortalAccessibilityOptions.current()
        },
        notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        chromeContentView = contentView
        self.accessibilityProvider = accessibilityProvider
        self.notificationCenter = notificationCenter
        self.backgroundStyle = backgroundStyle
        self.portalTint = portalTint
        self.surfaceStyle = surfaceStyle
        surfaceCornerRadius = cornerRadius
        accessibility = accessibilityProvider()
        materialPath = PortalChromeMaterialResolver.resolve(accessibility: accessibility)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true
        rebuildMaterial()
        startObserving()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func setAppearanceStateHandler(_ handler: @escaping () -> Void) {
        onAppearanceStateChanged = handler
    }

    var currentOpacity: CGFloat {
        staticSurfaceAlpha
    }

    var currentWireframeColor: NSColor {
        let color = portalTint.wireframeColor(forDarkAppearance: isDarkAppearance)
        return NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1)
    }

    var isWireframeActive: Bool {
        materialPath == .styled && surfaceStyle == .outline
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyContrastStyle()
        applySurfaceStyle()
        (materialView as? PortalOpaqueChromeView)?.needsDisplay = true
        onAppearanceStateChanged?()
    }

    func rebuildMaterial() {
        accessibility = accessibilityProvider()
        materialPath = PortalChromeMaterialResolver.resolve(accessibility: accessibility)
        chromeContentView.removeFromSuperview()
        NSLayoutConstraint.deactivate(materialConstraints)
        materialConstraints = []
        materialView?.removeFromSuperview()

        let material = makeMaterialView()
        material.translatesAutoresizingMaskIntoConstraints = false
        addSubview(material, positioned: .below, relativeTo: nil)
        materialConstraints = [
            material.topAnchor.constraint(equalTo: topAnchor),
            material.leadingAnchor.constraint(equalTo: leadingAnchor),
            material.trailingAnchor.constraint(equalTo: trailingAnchor),
            material.bottomAnchor.constraint(equalTo: bottomAnchor),
        ]
        NSLayoutConstraint.activate(materialConstraints)
        materialView = material
        rebuildCount += 1
        applyContrastStyle()
        applySurfaceStyle()
        onAppearanceStateChanged?()
    }

    func updateBackgroundStyle(_ backgroundStyle: PortalBackgroundStyle) {
        self.backgroundStyle = backgroundStyle
        applyContrastStyle()
        applySurfaceStyle()
        onAppearanceStateChanged?()
    }

    func updatePortalTint(_ portalTint: PortalTint) {
        guard self.portalTint != portalTint else { return }
        self.portalTint = portalTint
        applyContrastStyle()
        applySurfaceStyle()
        onAppearanceStateChanged?()
    }

    func updateSurfaceStyle(_ surfaceStyle: PortalSurfaceStyle) {
        guard self.surfaceStyle != surfaceStyle else { return }
        self.surfaceStyle = surfaceStyle
        applyContrastStyle()
        applySurfaceStyle()
        onAppearanceStateChanged?()
    }

    func updateCornerRadius(_ cornerRadius: CGFloat) {
        guard surfaceCornerRadius != cornerRadius else { return }
        surfaceCornerRadius = cornerRadius
        layer?.cornerRadius = cornerRadius
        materialView?.layer?.cornerRadius = cornerRadius
        applySurfaceStyle()
    }

    func startObserving() {
        guard observation == nil else { return }
        observationGeneration += 1
        let generation = observationGeneration
        let token = notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            _ = Task { @MainActor [weak self] in
                guard let self,
                      self.observation != nil,
                      self.observationGeneration == generation else {
                    return
                }
                self.rebuildMaterial()
            }
        }
        observation = PortalMaterialObservation(center: notificationCenter, token: token)
    }

    func stopObserving() {
        observationGeneration += 1
        observation = nil
    }

    private func makeMaterialView() -> NSView {
        switch materialPath {
        case .styled:
            let surface = PortalStaticSurfaceView()
            surface.layer?.cornerRadius = cornerRadius
            surface.layer?.masksToBounds = true
            installChromeContent(in: surface)
            return surface
        case .accessibilityOpaque:
            let opaque = PortalOpaqueChromeView()
            opaque.layer?.cornerRadius = cornerRadius
            opaque.layer?.masksToBounds = true
            installChromeContent(in: opaque)
            return opaque
        }
    }

    private func installChromeContent(in container: NSView) {
        chromeContentView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(chromeContentView)
        NSLayoutConstraint.activate([
            chromeContentView.topAnchor.constraint(equalTo: container.topAnchor),
            chromeContentView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            chromeContentView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            chromeContentView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }

    private func applyContrastStyle() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.clear.cgColor
            if accessibility.increaseContrast {
                layer?.borderWidth = 2
                layer?.borderColor = NSColor.separatorColor.cgColor
            } else if isWireframeActive {
                layer?.borderWidth = 1
                let alpha = min(1, 0.32 + staticSurfaceAlpha * 0.55)
                layer?.borderColor = currentWireframeColor.withAlphaComponent(alpha).cgColor
            } else if materialPath == .styled && surfaceStyle == .liquidGlass {
                layer?.borderWidth = 0.5
                layer?.borderColor = isDarkAppearance
                    ? NSColor.white.withAlphaComponent(0.18).cgColor
                    : NSColor.black.withAlphaComponent(0.10).cgColor
            } else {
                layer?.borderWidth = 1
                layer?.borderColor = isDarkAppearance
                    ? NSColor.white.withAlphaComponent(0.12).cgColor
                    : NSColor.black.withAlphaComponent(0.09).cgColor
            }
        }
    }

    private func applySurfaceStyle() {
        guard materialPath == .styled,
              let material = materialView as? PortalStaticSurfaceView else { return }
        material.configure(
            color: surfaceBaseColor.withAlphaComponent(staticSurfaceAlpha),
            style: surfaceStyle,
            isDark: isDarkAppearance,
            cornerRadius: surfaceCornerRadius
        )
    }

    private var surfaceBaseColor: NSColor {
        let color = portalTint.resolvedColor(forDarkAppearance: isDarkAppearance)
        return NSColor(
            srgbRed: color.red,
            green: color.green,
            blue: color.blue,
            alpha: 1
        )
    }

    private var staticSurfaceAlpha: CGFloat {
        switch backgroundStyle {
        case .highestTransparency: 0.32
        case .maximumTransparency: 0.48
        case .highTransparency: 0.64
        case .standard: 0.82
        case .lowTransparency, .minimumTransparency: 1.00
        }
    }

    private var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private var cornerRadius: CGFloat {
        surfaceCornerRadius
    }
}

@MainActor
private final class PortalStaticSurfaceView: NSView {
    private var surfaceStyle: PortalSurfaceStyle = .liquidGlass
    private var surfaceColor: NSColor = .clear
    private var isDark = false
    private var surfaceCornerRadius: CGFloat = 24

    private static let darkDotTexture = makeDotTexture(color: NSColor(white: 1, alpha: 0.085))
    private static let lightDotTexture = makeDotTexture(
        color: NSColor(srgbRed: 0.094, green: 0.094, blue: 0.11, alpha: 0.085)
    )

    private static func makeDotTexture(color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            NSColor.clear.setFill()
            rect.fill()
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: 7.9, y: 7.9, width: 2.2, height: 2.2)).fill()
            return true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func configure(
        color: NSColor,
        style: PortalSurfaceStyle,
        isDark: Bool,
        cornerRadius: CGFloat
    ) {
        surfaceColor = color
        surfaceStyle = style
        self.isDark = isDark
        surfaceCornerRadius = cornerRadius
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        switch surfaceStyle {
        case .outline:
            NSColor.clear.setFill()
            dirtyRect.fill(using: .copy)
        case .dots:
            surfaceColor.setFill()
            dirtyRect.fill(using: .copy)
            drawTopSheen(fraction: 0.32, peakAlpha: 0.04)
            let pattern = isDark ? Self.darkDotTexture : Self.lightDotTexture
            NSColor(patternImage: pattern).setFill()
            dirtyRect.fill(using: .sourceOver)
        case .frosted:
            surfaceColor.setFill()
            dirtyRect.fill(using: .copy)
            drawSoftVerticalGradient()
        case .liquidGlass:
            let glassAlpha = surfaceColor.alphaComponent * (isDark ? 0.62 : 0.58)
            surfaceColor.withAlphaComponent(glassAlpha).setFill()
            dirtyRect.fill(using: .copy)
            drawTopSheen(fraction: 0.45, peakAlpha: isDark ? 0.14 : 0.48)
            drawBottomSheen(fraction: 0.22, peakAlpha: isDark ? 0.06 : 0.18)
            drawSpecularInnerRim()
        }
    }

    private func drawTopSheen(fraction: CGFloat, peakAlpha: CGFloat) {
        guard bounds.height > 0 else { return }
        let sheenHeight = bounds.height * fraction
        let sheenRect = NSRect(
            x: bounds.minX,
            y: bounds.maxY - sheenHeight,
            width: bounds.width,
            height: sheenHeight
        )
        let start = NSColor(white: 1, alpha: peakAlpha)
        let end = NSColor(white: 1, alpha: 0)
        NSGradient(starting: start, ending: end)?.draw(in: sheenRect, angle: -90)
    }

    private func drawBottomSheen(fraction: CGFloat, peakAlpha: CGFloat) {
        guard bounds.height > 0 else { return }
        let sheenHeight = bounds.height * fraction
        let sheenRect = NSRect(
            x: bounds.minX,
            y: bounds.minY,
            width: bounds.width,
            height: sheenHeight
        )
        let start = NSColor(white: 1, alpha: peakAlpha)
        let end = NSColor(white: 1, alpha: 0)
        NSGradient(starting: start, ending: end)?.draw(in: sheenRect, angle: 90)
    }

    private func drawSoftVerticalGradient() {
        let start = NSColor(white: 1, alpha: isDark ? 0.05 : 0.22)
        let mid = NSColor(white: 1, alpha: 0)
        let end = NSColor(white: 0, alpha: isDark ? 0.06 : 0.03)
        NSGradient(colorsAndLocations: (start, 0.0), (mid, 0.50), (end, 1.0))?
            .draw(in: bounds, angle: -90)
    }

    private func drawSpecularInnerRim() {
        guard let context = NSGraphicsContext.current?.cgContext,
              bounds.width > 3,
              bounds.height > 3 else {
            return
        }
        let lineWidth: CGFloat = 1.25
        let insetRect = bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        let maxRadius = min(insetRect.width, insetRect.height) / 2
        let radius = max(0, min(surfaceCornerRadius - lineWidth / 2, maxRadius))
        let path = CGPath(roundedRect: insetRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.saveGState()
        context.addPath(path)
        context.setLineWidth(lineWidth)
        context.replacePathWithStrokedPath()
        context.clip()

        let colors: [CGColor]
        let locations: [CGFloat] = [0.0, 0.42, 1.0]
        if isDark {
            colors = [
                NSColor(white: 1, alpha: 0.42).cgColor,
                NSColor(white: 1, alpha: 0.10).cgColor,
                NSColor(white: 1, alpha: 0.12).cgColor,
            ]
        } else {
            colors = [
                NSColor(white: 1, alpha: 0.88).cgColor,
                NSColor(white: 1, alpha: 0.30).cgColor,
                NSColor(white: 1, alpha: 0.22).cgColor,
            ]
        }
        if let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: colors as CFArray,
            locations: locations
        ) {
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: bounds.midX, y: bounds.maxY),
                end: CGPoint(x: bounds.midX, y: bounds.minY),
                options: []
            )
        }
        context.restoreGState()
    }
}

@MainActor
private final class PortalOpaqueChromeView: NSView {
    override var isOpaque: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }
}

private final class PortalMaterialObservation {
    private let center: NotificationCenter
    private let token: any NSObjectProtocol

    init(center: NotificationCenter, token: any NSObjectProtocol) {
        self.center = center
        self.token = token
    }

    deinit {
        center.removeObserver(token)
    }
}
