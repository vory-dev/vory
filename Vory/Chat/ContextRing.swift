import CoreGraphics
import Foundation
import SwiftUI
import VoryCore
#if os(iOS)
import UIKit
#endif

/// Decides where the chat's context usage ring lives from device and posture alone.
/// Pure and platform-independent so unit tests and macOS builds share it cleanly.
enum ContextRingPlacement: Equatable, Sendable {
    /// Vertical side strip (closed Duo and sideways Duo): grouped with More in one stock capsule.
    case strip
    /// Horizontal top bar (open Duo upright stock bar and all non-Duo iPhones): grouped with More in one capsule.
    case topBar
    /// Message bar inside the composer (iPad full screen or Split View, and Mac).
    case messageBar

    struct Posture: Equatable, Sendable {
        var isMac: Bool
        var isPhone: Bool
        var isDuo: Bool
        var barsVertical: Bool
    }

    nonisolated static func forPosture(_ posture: Posture) -> ContextRingPlacement {
        if posture.isMac { return .messageBar }
        if posture.isDuo {
            return posture.barsVertical ? .strip : .topBar
        }
        return posture.isPhone ? .topBar : .messageBar
    }

    @MainActor static var current: ContextRingPlacement {
        #if os(macOS)
        return forPosture(Posture(isMac: true, isPhone: false, isDuo: false, barsVertical: false))
        #else
        return forPosture(Posture(
            isMac: false,
            isPhone: UIDevice.current.userInterfaceIdiom == .phone,
            isDuo: DuoState.shared.isDuo,
            barsVertical: AppModel.shared.tabBarVertical
        ))
        #endif
    }
}

/// Shared visual sizing, threshold tinting, and accessibility copy for the context usage ring
/// across the message bar, horizontal top bars, and the Duo vertical side strip.
enum ContextRingStyle {
    enum Level: Equatable, Sendable {
        case quiet
        case warning
        case critical
    }

    nonisolated static let diameter: CGFloat = 15
    nonisolated static let lineWidth: CGFloat = 2.5
    nonisolated static let warningThreshold = 80
    nonisolated static let criticalThreshold = 95
    nonisolated static let barButtonSide: CGFloat = 44

    nonisolated static func level(for percent: Int) -> Level {
        if percent >= criticalThreshold { return .critical }
        if percent >= warningThreshold { return .warning }
        return .quiet
    }

    nonisolated static func clampedPercent(_ percent: Int) -> Int {
        min(100, max(0, percent))
    }

    nonisolated static func fillFraction(for percent: Int) -> CGFloat {
        CGFloat(clampedPercent(percent)) / 100
    }

    nonisolated static func ringTint(for percent: Int) -> Color {
        switch level(for: percent) {
        case .critical: return .red
        case .warning: return .orange
        case .quiet: return Color.primary.opacity(0.55)
        }
    }

    #if os(iOS)
    /// Resolves a stock system color with UIKit's high-contrast traits so warning and critical
    /// text clears WCAG AA (4.5:1) on light and dark card fills even when Increase Contrast is off.
    @MainActor private static func accessibleSystemColor(_ base: UIColor) -> Color {
        let light = base.resolvedColor(with: UITraitCollection(mutations: { traits in
            traits.userInterfaceStyle = .light
            traits.accessibilityContrast = .high
        }))
        let dark = base.resolvedColor(with: UITraitCollection(mutations: { traits in
            traits.userInterfaceStyle = .dark
            traits.accessibilityContrast = .high
        }))
        return Color(uiColor: UIColor(dynamicProvider: { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        }))
    }

    @MainActor private static let accessibleOrange: Color = accessibleSystemColor(.systemOrange)
    @MainActor private static let accessibleRed: Color = accessibleSystemColor(.systemRed)
    #endif

    @MainActor static var warningTint: Color {
        #if os(iOS)
        accessibleOrange
        #else
        .orange
        #endif
    }

    @MainActor static var criticalTint: Color {
        #if os(iOS)
        accessibleRed
        #else
        .red
        #endif
    }

    @MainActor static func labelTint(for percent: Int) -> Color {
        switch level(for: percent) {
        case .critical: return criticalTint
        case .warning: return warningTint
        case .quiet: return .primary
        }
    }

    nonisolated static func accessibilityLabel(for percent: Int) -> String {
        "Context \(percent) percent used"
    }

    nonisolated static func largeContentTitle(for percent: Int) -> String {
        "Context \(percent)%"
    }

    /// The spoken label for a fill: an estimated figure says "about", and an unknown fill says so plainly.
    nonisolated static func accessibilityLabel(for fill: ContextFill) -> String {
        switch fill {
        case .known(let percent, _, _, let estimated):
            return estimated ? "Context about \(percent) percent used" : accessibilityLabel(for: percent)
        case .unknown:
            return "Context usage unknown"
        }
    }

    /// The Large Content Viewer title for a fill: the bare percent when known (estimated or not), else just "Context".
    nonisolated static func largeContentTitle(for fill: ContextFill) -> String {
        fill.percent.map { largeContentTitle(for: $0) } ?? "Context"
    }

    /// The text the composer draws beside its ring: the percent, or the token counts when asked for them. None when
    /// the fill is unknown, so no text is built.
    nonisolated static func visibleText(fill: ContextFill, asTokens: Bool) -> String? {
        guard case .known(let percent, let used, let maximum, _) = fill else { return nil }
        return asTokens ? ComposerView.tokensLabel(used: used, maximum: maximum) : "\(percent)%"
    }

    /// The unknown ring's alpha: the known ring's quiet stroke, so it clears the same contrast check.
    nonisolated static func unknownAlpha(highContrast: Bool) -> CGFloat {
        highContrast ? 0.85 : 0.55
    }
}

/// Reusable 15 pt circular progress ring matching the composer's stroke, cap, and threshold tints. With no percent
/// it draws the unknown ring: the dashed circle symbol at the same size, in the quiet stroke's contrast.
struct ContextRingGlyph: View {
    var percent: Int?
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        Group {
            if let percent {
                let fill = ContextRingStyle.fillFraction(for: percent)
                let tint = ContextRingStyle.ringTint(for: percent)
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(0.12), lineWidth: ContextRingStyle.lineWidth)
                    Circle()
                        .trim(from: 0, to: fill)
                        .stroke(tint, style: StrokeStyle(lineWidth: ContextRingStyle.lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            } else {
                // Sized explicitly: the bars cap Dynamic Type well above large, and an unsized symbol grows with it.
                Image(systemName: "circle.dashed")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(Color.primary.opacity(ContextRingStyle.unknownAlpha(highContrast: colorSchemeContrast == .increased)))
            }
        }
        .frame(width: ContextRingStyle.diameter, height: ContextRingStyle.diameter)
        .transaction { $0.animation = nil }
    }
}

#if os(iOS)
/// Renders the 15 pt context ring into a cached `.alwaysOriginal` `UIImage` so stock `UIBarButtonItem`
/// slots on the Duo vertical strip and horizontal navigation bar draw the ring natively without a
/// hosted `customView`.
@MainActor enum ContextRingImage {
    nonisolated static let canvasSize = CGSize(width: 20, height: 20)
    private static var cache: [String: UIImage] = [:]

    static func image(percent: Int, scheme: ColorScheme, highContrast: Bool = false) -> UIImage {
        let clamped = ContextRingStyle.clampedPercent(percent)
        let isDark = scheme == .dark
        let key = "\(clamped)|\(isDark ? 1 : 0)|\(highContrast ? 1 : 0)"
        if let cached = cache[key] { return cached }
        let rendered = render(percent: clamped, isDark: isDark, highContrast: highContrast)
        cache[key] = rendered
        return rendered
    }

    static func render(percent: Int, isDark: Bool, highContrast: Bool = false) -> UIImage {
        let clamped = ContextRingStyle.clampedPercent(percent)
        let traits = UITraitCollection(mutations: { mutable in
            mutable.userInterfaceStyle = isDark ? .dark : .light
            mutable.accessibilityContrast = highContrast ? .high : .normal
        })
        let trackAlpha: CGFloat = highContrast ? 0.24 : 0.12
        let quietAlpha: CGFloat = highContrast ? 0.85 : 0.55
        let trackColor = UIColor.label.resolvedColor(with: traits).withAlphaComponent(trackAlpha)
        let strokeColor: UIColor = {
            switch ContextRingStyle.level(for: clamped) {
            case .critical: return UIColor.systemRed.resolvedColor(with: traits)
            case .warning: return UIColor.systemOrange.resolvedColor(with: traits)
            case .quiet: return UIColor.label.resolvedColor(with: traits).withAlphaComponent(quietAlpha)
            }
        }()

        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)
        let img = renderer.image { _ in
            let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
            let radius = ContextRingStyle.diameter / 2

            let track = UIBezierPath(
                arcCenter: center,
                radius: radius,
                startAngle: 0,
                endAngle: .pi * 2,
                clockwise: true
            )
            track.lineWidth = ContextRingStyle.lineWidth
            trackColor.setStroke()
            track.stroke()

            let fill = ContextRingStyle.fillFraction(for: clamped)
            if fill > 0 {
                let startAngle = -CGFloat.pi / 2
                let endAngle = startAngle + (CGFloat.pi * 2 * fill)
                let arc = UIBezierPath(
                    arcCenter: center,
                    radius: radius,
                    startAngle: startAngle,
                    endAngle: endAngle,
                    clockwise: true
                )
                arc.lineWidth = ContextRingStyle.lineWidth
                arc.lineCapStyle = .round
                strokeColor.setStroke()
                arc.stroke()
            }
        }
        return img.withRenderingMode(.alwaysOriginal)
    }

    /// The image for a fill: the ring at its percent, or the unknown ring.
    static func image(fill: ContextFill, scheme: ColorScheme, highContrast: Bool = false) -> UIImage {
        if let percent = fill.percent { return image(percent: percent, scheme: scheme, highContrast: highContrast) }
        return unknownImage(scheme: scheme, highContrast: highContrast)
    }

    /// The unknown ring for bar items, cached by scheme and contrast like the known ring.
    static func unknownImage(scheme: ColorScheme, highContrast: Bool = false) -> UIImage {
        let isDark = scheme == .dark
        let key = "unknown|\(isDark ? 1 : 0)|\(highContrast ? 1 : 0)"
        if let cached = cache[key] { return cached }
        let rendered = renderUnknown(isDark: isDark, highContrast: highContrast)
        cache[key] = rendered
        return rendered
    }

    /// The dashed circle symbol, fitted to the ring's diameter in the same canvas, in the label color at the quiet
    /// stroke's alpha. Drawn as an original image: a bar item would tint a template image its own way.
    static func renderUnknown(isDark: Bool, highContrast: Bool = false) -> UIImage {
        let traits = UITraitCollection(mutations: { mutable in
            mutable.userInterfaceStyle = isDark ? .dark : .light
            mutable.accessibilityContrast = highContrast ? .high : .normal
        })
        let color = UIColor.label.resolvedColor(with: traits)
            .withAlphaComponent(ContextRingStyle.unknownAlpha(highContrast: highContrast))
        let configuration = UIImage.SymbolConfiguration(pointSize: ContextRingStyle.diameter, weight: .regular)
        let symbol = UIImage(systemName: "circle.dashed", withConfiguration: configuration)?
            .withTintColor(color, renderingMode: .alwaysOriginal)

        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)
        let img = renderer.image { _ in
            guard let symbol, symbol.size.width > 0, symbol.size.height > 0 else { return }
            let side = ContextRingStyle.diameter
            let scale = min(side / symbol.size.width, side / symbol.size.height)
            let size = CGSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
            let origin = CGPoint(x: (canvasSize.width - size.width) / 2, y: (canvasSize.height - size.height) / 2)
            symbol.draw(in: CGRect(origin: origin, size: size))
        }
        return img.withRenderingMode(.alwaysOriginal)
    }
}

/// Stock toolbar button for the Duo's vertical side strip and horizontal top navigation bar.
/// Uses `Label<Text, Image>` with `ContextRingImage` so SwiftUI lowers it to a native
/// `UIBarButtonItem` (zero `customView`) in its own trailing `ToolbarItem` alongside More's
/// `ToolbarItem`, and anchors the context popover directly to the bar item (adapting to a
/// fitted sheet on compact layouts).
///
/// Upright, the item is declared from a push's first frame beside More. On the vertical strip the caller declares it
/// only once the push settles (`ringItemDeclared` in `ConversationView`). Before the chat resolves (`chat` nil) it
/// draws the unknown ring, disabled, and neither its action nor its popover does anything. The caller passes
/// `heldPercent` only while unsettled on the vertical strip, where the item isn't declared, so in practice it is nil
/// and the button draws the live fill, else unknown.
struct DuoContextToolbarButton: View {
    var chat: ChatSession?
    var heldPercent: Int? = nil
    @Binding var isPresented: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    /// The one fill the button draws: the live fill when known, else the held percent, else unknown. The image, the
    /// spoken label and the large content title all take this value.
    nonisolated static func drawnFill(live: ContextFill, held: Int?) -> ContextFill {
        if live.percent != nil { return live }
        if let held { return .known(percent: held, used: 0, maximum: 0, estimated: false) }
        return .unknown
    }

    var body: some View {
        let fill = Self.drawnFill(live: chat?.contextFill ?? .unknown, held: heldPercent)
        let spoken = ContextRingStyle.accessibilityLabel(for: fill)
        let shortTitle = ContextRingStyle.largeContentTitle(for: fill)
        let ringImage = ContextRingImage.image(
            fill: fill,
            scheme: colorScheme,
            highContrast: colorSchemeContrast == .increased
        )
        Button {
            guard chat != nil else { return }
            isPresented = true
        } label: {
            Label {
                Text(shortTitle)
            } icon: {
                Image(uiImage: ringImage)
                    .renderingMode(.original)
            }
        }
        .disabled(chat == nil)
        .accessibilityLabel(spoken)
        .accessibilityShowsLargeContentViewer {
            Label(shortTitle, systemImage: "circle.dashed")
        }
        .accessibilityIdentifier("chat.context")
        .popover(isPresented: $isPresented, attachmentAnchor: .rect(.bounds)) {
            if let chat {
                ContextBreakdownSheet(chat: chat, asPopover: true)
                    .withAppModel()
                    .modelConfirmationCover()
            }
        }
    }
}

/// Context ring button placed inside the trailing glass capsule beside More in custom iPhone
/// top bars (`MorphTopBar` and `ChatHeader`). Provides a 44 x 44 pt tap target, ring-only display
/// with VoiceOver percentage and Large Content Viewer, and an anchored popover that adapts to a
/// fitted bottom sheet on compact screens. An unknown fill draws the unknown ring and still opens the panel.
struct BarContextRingButton: View {
    var chat: ChatSession
    var fill: ContextFill
    @Binding var isPresented: Bool
    var uncappedDynamicTypeSize: DynamicTypeSize? = nil
    var useMorphPress: Bool = false

    var body: some View {
        let spoken = ContextRingStyle.accessibilityLabel(for: fill)
        let shortTitle = ContextRingStyle.largeContentTitle(for: fill)
        styledButton
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { isPresented = true }
            .accessibilityShowsLargeContentViewer {
                Label(shortTitle, systemImage: "circle.dashed")
            }
            .accessibilityIdentifier("chat.context")
            .popover(isPresented: $isPresented, attachmentAnchor: .rect(.bounds)) {
                popoverBody
                    .withAppModel()
                    .modelConfirmationCover()
            }
    }

    @ViewBuilder private var styledButton: some View {
        let base = Button {
            isPresented = true
        } label: {
            ContextRingGlyph(percent: fill.percent)
                .frame(width: ContextRingStyle.barButtonSide, height: ContextRingStyle.barButtonSide)
                .contentShape(.rect)
        }
        if useMorphPress {
            base.buttonStyle(MorphPressStyle(kind: .circle))
        } else {
            base.buttonStyle(.plain)
        }
    }

    @ViewBuilder private var popoverBody: some View {
        if let uncappedDynamicTypeSize {
            ContextBreakdownSheet(chat: chat, asPopover: true)
                .environment(\.dynamicTypeSize, uncappedDynamicTypeSize)
        } else {
            ContextBreakdownSheet(chat: chat, asPopover: true)
        }
    }
}
#endif
