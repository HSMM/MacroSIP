import Foundation

/// Intensity of press-scale feedback for interactive controls.
public enum MotionPressEmphasis: Sendable, Equatable {
    case standard
    case key
    case prominent
}

/// Named timing slots shared across SwiftUI and AppKit transitions.
public enum MotionKind: Sendable, Equatable {
    case press
    case quick
    case standard
    case panelEnter
    case panelExit
    case pulseCycle
    case ringCycle
}

/// Pure motion policy resolving durations, press feedback, and continuous indicators
/// for normal operation, macOS Reduce Motion, and deterministic snapshot capture.
public struct MotionPolicy: Sendable, Equatable {
    public let reduceMotion: Bool
    public let isSnapshot: Bool

    public init(reduceMotion: Bool = false, isSnapshot: Bool = false) {
        self.reduceMotion = reduceMotion
        self.isSnapshot = isSnapshot
    }

    /// Continuous animations (breathing status, ringing halo, recording dot) stop
    /// when Reduce Motion is enabled or during snapshot capture.
    public var allowsContinuousAnimation: Bool { !reduceMotion && !isSnapshot }

    /// Spatial transforms (slides, scale transitions) flatten to opacity crossfades
    /// when Reduce Motion is enabled or during snapshot capture.
    public var allowsTransformTransitions: Bool { !reduceMotion && !isSnapshot }

    /// AppKit panel entrance/exit animations are disabled under Reduce Motion or snapshots.
    public var allowsWindowAnimation: Bool { !reduceMotion && !isSnapshot }

    /// Scale factor applied while a control is pressed.
    public func pressScale(pressed: Bool, emphasis: MotionPressEmphasis = .standard) -> Double {
        guard pressed, !reduceMotion, !isSnapshot else { return 1.0 }
        switch emphasis {
        case .standard: return 0.97
        case .key: return 0.955
        case .prominent: return 0.96
        }
    }

    /// Opacity applied while a control is pressed (retained under Reduce Motion for tactile clarity).
    public func pressOpacity(pressed: Bool) -> Double {
        guard pressed else { return 1.0 }
        return reduceMotion ? 0.88 : 0.86
    }

    /// Duration in seconds for a named motion slot.
    public func duration(for kind: MotionKind) -> Double {
        if isSnapshot { return 0 }
        if reduceMotion {
            switch kind {
            case .press: return 0.08
            case .quick: return 0.10
            case .standard: return 0.14
            case .panelEnter, .panelExit, .pulseCycle, .ringCycle: return 0
            }
        }
        switch kind {
        case .press: return 0.14
        case .quick: return 0.16
        case .standard: return 0.24
        case .panelEnter: return 0.22
        case .panelExit: return 0.16
        case .pulseCycle: return 1.6
        case .ringCycle: return 1.8
        }
    }

    /// Smooth cosine breathing opacity for a normalized phase (`0...1` per cycle).
    /// Returns `1.0` when inactive or when continuous animations are disabled.
    public func breathingOpacity(phase: Double, active: Bool, minOpacity: Double = 0.42) -> Double {
        guard active, allowsContinuousAnimation else { return 1.0 }
        let floor = min(max(minOpacity, 0), 1)
        let wave = 0.5 + 0.5 * cos(phase * 2.0 * .pi)
        return floor + (1.0 - floor) * wave
    }

    /// Expanding, fading ring parameters for an incoming-call halo at normalized phase (`0...1`).
    public func ringHalo(phase: Double, active: Bool) -> (scale: Double, opacity: Double) {
        guard active, allowsContinuousAnimation else { return (1.0, 0.0) }
        let t = phase - Foundation.floor(phase)
        let eased = 1.0 - pow(1.0 - t, 2.0)
        return (scale: 1.0 + 0.34 * eased, opacity: 0.42 * (1.0 - t))
    }
}
