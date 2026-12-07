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
}

/// Reusable 15 pt circular progress ring matching the composer's stroke, cap, and threshold tints.
struct ContextRingGlyph: View {
    var percent: Int

    var body: some View {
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
        let traits = UITraitCollection(traitsFrom: [
            UITraitCollection(userInterfaceStyle: isDark ? .dark : .light),
            UITraitCollection(accessibilityContrast: highContrast ? .high : .normal),
        ])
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
}

/// Stock toolbar button for the Duo's vertical side strip and horizontal top navigation bar.
/// Uses `Label<Text, Image>` with `ContextRingImage` so SwiftUI lowers it to a native
/// `UIBarButtonItem` (zero `customView`) in its own trailing `ToolbarItem` alongside More's
/// `ToolbarItem`, and anchors the context popover directly to the bar item (adapting to a
/// fitted sheet on compact layouts). On the vertical strip a ring held through a mid-transition
/// usage gap draws `heldPercent`, the chat's last known percent, so its image, spoken label and
/// large content title never read 0 percent while the chat has no live percent.
struct DuoContextToolbarButton: View {
    var chat: ChatSession
    var heldPercent: Int? = nil
    @Binding var isPresented: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    /// The one percent the button draws: the live percent, else the held percent, else 0. The
    /// image, the spoken label and the large content title all take this value.
    nonisolated static func drawnPercent(live: Int?, held: Int?) -> Int {
        live ?? held ?? 0
    }

    var body: some View {
        // The strip only declares this item with a percent to draw (live, or held); 0 is a fallback.
        let percent = Self.drawnPercent(live: chat.usage?.computedContextPercent, held: heldPercent)
        let spoken = ContextRingStyle.accessibilityLabel(for: percent)
        let shortTitle = ContextRingStyle.largeContentTitle(for: percent)
        let ringImage = ContextRingImage.image(
            percent: percent,
            scheme: colorScheme,
            highContrast: colorSchemeContrast == .increased
        )
        Button {
            isPresented = true
        } label: {
            Label {
                Text(shortTitle)
            } icon: {
                Image(uiImage: ringImage)
                    .renderingMode(.original)
            }
        }
        .accessibilityLabel(spoken)
        .accessibilityShowsLargeContentViewer {
            Label(shortTitle, systemImage: "circle.dashed")
        }
        .accessibilityIdentifier("chat.context")
        .popover(isPresented: $isPresented, attachmentAnchor: .rect(.bounds)) {
            ContextBreakdownSheet(chat: chat, asPopover: true)
                .withAppModel()
                .modelConfirmationCover()
        }
    }
}

/// Context ring button placed inside the trailing glass capsule beside More in custom iPhone
/// top bars (`MorphTopBar` and `ChatHeader`). Provides a 44 x 44 pt tap target, ring-only display
/// with VoiceOver percentage and Large Content Viewer, and an anchored popover that adapts to a
/// fitted bottom sheet on compact screens.
struct BarContextRingButton: View {
    var chat: ChatSession
    var percent: Int
    @Binding var isPresented: Bool
    var uncappedDynamicTypeSize: DynamicTypeSize? = nil
    var useMorphPress: Bool = false

    var body: some View {
        let spoken = ContextRingStyle.accessibilityLabel(for: percent)
        let shortTitle = ContextRingStyle.largeContentTitle(for: percent)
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
            ContextRingGlyph(percent: percent)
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
