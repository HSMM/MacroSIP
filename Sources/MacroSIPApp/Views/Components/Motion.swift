import SwiftUI
import MacroSIPCore

/// Shared SwiftUI motion curves, transitions, button press styles, and subtle status indicators.
/// All animations respect macOS Reduce Motion and flatten cleanly during `--snapshot` captures.
enum Motion {
    static var isSnapshot: Bool { LaunchOptions.current.snapshotPrefix != nil }

    static func policy(reduceMotion: Bool) -> MotionPolicy {
        MotionPolicy(reduceMotion: reduceMotion, isSnapshot: isSnapshot)
    }

    /// Interruptible spring for tactile press feedback.
    static func press(_ reduceMotion: Bool) -> Animation? {
        let p = policy(reduceMotion: reduceMotion)
        let d = p.duration(for: .press)
        guard d > 0 else { return nil }
        return reduceMotion ? .easeOut(duration: d) : .spring(duration: d, bounce: 0.12)
    }

    /// Crisp transition for state labels, tab crossfades, focus rings, and toggles.
    static func quick(_ reduceMotion: Bool) -> Animation? {
        let p = policy(reduceMotion: reduceMotion)
        let d = p.duration(for: .quick)
        guard d > 0 else { return nil }
        return .easeInOut(duration: d)
    }

    /// Smooth interruptible curve for panels, disclosures, banners, and call state layout changes.
    static func standard(_ reduceMotion: Bool) -> Animation? {
        let p = policy(reduceMotion: reduceMotion)
        let d = p.duration(for: .standard)
        guard d > 0 else { return nil }
        return reduceMotion ? .easeInOut(duration: d) : .spring(duration: d, bounce: 0.08)
    }

    /// Banner entrance/exit: subtle slide + fade normally, pure opacity crossfade under Reduce Motion.
    static func bannerTransition(edge: Edge, reduceMotion: Bool) -> AnyTransition {
        let p = policy(reduceMotion: reduceMotion)
        guard p.allowsTransformTransitions else { return .opacity }
        return .move(edge: edge).combined(with: .opacity)
    }

    /// Drawer/panel (e.g. Quick Keys side or bottom dock) transition.
    static func drawerTransition(edge: Edge, reduceMotion: Bool) -> AnyTransition {
        let p = policy(reduceMotion: reduceMotion)
        guard p.allowsTransformTransitions else { return .opacity }
        return .move(edge: edge).combined(with: .opacity)
    }

    /// Inline content swap (e.g. Dialpad <-> Call Panel, call modes).
    static func panelTransition(_ reduceMotion: Bool) -> AnyTransition {
        let p = policy(reduceMotion: reduceMotion)
        guard p.allowsTransformTransitions else { return .opacity }
        return .opacity.combined(with: .scale(scale: 0.985))
    }

    /// Subtle popover/dropdown appearance (e.g. directory suggestions).
    static func popoverTransition(_ reduceMotion: Bool) -> AnyTransition {
        let p = policy(reduceMotion: reduceMotion)
        guard p.allowsTransformTransitions else { return .opacity }
        return .opacity.combined(with: .scale(scale: 0.98, anchor: .top))
    }
}

/// Native-feeling press feedback for custom plain buttons: subtle scale and opacity dip,
/// flattening scale to 1.0 when Reduce Motion is active.
struct PressableButtonStyle: ButtonStyle {
    var emphasis: MotionPressEmphasis = .standard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let policy = Motion.policy(reduceMotion: reduceMotion)
        let scale = policy.pressScale(pressed: configuration.isPressed, emphasis: emphasis)
        let opacity = policy.pressOpacity(pressed: configuration.isPressed)
        configuration.label
            .scaleEffect(scale)
            .opacity(opacity)
            .animation(Motion.press(reduceMotion), value: configuration.isPressed)
    }
}

/// Gentle breathing opacity for waiting/connecting/reconnecting/recording states.
/// Completely static (opacity 1.0, zero timer work) when inactive, under Reduce Motion, or in `--snapshot`.
struct BreathingPulseModifier: ViewModifier {
    let active: Bool
    var minOpacity: Double = 0.42
    var period: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let policy = Motion.policy(reduceMotion: reduceMotion)
        let cycle = period ?? policy.duration(for: .pulseCycle)
        if active && policy.allowsContinuousAnimation && cycle > 0 {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { ctx in
                let phase = ctx.date.timeIntervalSinceReferenceDate / cycle
                content.opacity(policy.breathingOpacity(phase: phase, active: true, minOpacity: minOpacity))
            }
        } else {
            content
        }
    }
}

/// Soft expanding concentric ring behind an avatar while dialing or ringing.
/// Hidden when inactive, under Reduce Motion, or in `--snapshot`.
struct RingPulseModifier: ViewModifier {
    let active: Bool
    var color: Color = Theme.green
    var lineWidth: CGFloat = 2
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let policy = Motion.policy(reduceMotion: reduceMotion)
        let cycle = policy.duration(for: .ringCycle)
        content.background {
            if active && policy.allowsContinuousAnimation && cycle > 0 {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { ctx in
                    let phase = ctx.date.timeIntervalSinceReferenceDate / cycle
                    let halo = policy.ringHalo(phase: phase, active: true)
                    Circle()
                        .stroke(color.opacity(halo.opacity), lineWidth: lineWidth)
                        .scaleEffect(halo.scale)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
    }
}

extension View {
    /// Applies a subtle continuous breathing opacity while `active` is true (respecting Reduce Motion and snapshot mode).
    func breathingPulse(active: Bool, minOpacity: Double = 0.42, period: Double? = nil) -> some View {
        modifier(BreathingPulseModifier(active: active, minOpacity: minOpacity, period: period))
    }

    /// Adds a subtle expanding halo behind a circular element (e.g. incoming or ringing avatar).
    func ringPulse(active: Bool, color: Color = Theme.green, lineWidth: CGFloat = 2) -> some View {
        modifier(RingPulseModifier(active: active, color: color, lineWidth: lineWidth))
    }
}
