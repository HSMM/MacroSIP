import Testing
@testable import MacroSIPCore

@Suite("MotionPolicy")
struct MotionTests {
    @Test("normal mode enables transitions, press scales, and continuous pulses")
    func normalPolicy() {
        let p = MotionPolicy(reduceMotion: false, isSnapshot: false)
        #expect(p.allowsContinuousAnimation)
        #expect(p.allowsTransformTransitions)
        #expect(p.allowsWindowAnimation)

        #expect(p.pressScale(pressed: false) == 1.0)
        #expect(p.pressScale(pressed: true, emphasis: .standard) < 1.0)
        #expect(p.pressScale(pressed: true, emphasis: .key) < p.pressScale(pressed: true, emphasis: .standard))
        #expect(p.pressScale(pressed: true, emphasis: .prominent) < 1.0)
        #expect(p.pressOpacity(pressed: false) == 1.0)
        #expect(p.pressOpacity(pressed: true) < 1.0)

        for kind: MotionKind in [.press, .quick, .standard, .panelEnter, .panelExit, .pulseCycle, .ringCycle] {
            #expect(p.duration(for: kind) > 0)
        }
    }

    @Test("reduceMotion flattens scales, disables continuous pulses and window motion")
    func reduceMotionPolicy() {
        let p = MotionPolicy(reduceMotion: true, isSnapshot: false)
        #expect(!p.allowsContinuousAnimation)
        #expect(!p.allowsTransformTransitions)
        #expect(!p.allowsWindowAnimation)

        // Press scale is flattened to 1.0, while subtle opacity feedback remains.
        #expect(p.pressScale(pressed: true, emphasis: .standard) == 1.0)
        #expect(p.pressScale(pressed: true, emphasis: .key) == 1.0)
        #expect(p.pressScale(pressed: true, emphasis: .prominent) == 1.0)
        #expect(p.pressOpacity(pressed: true) < 1.0)

        // Crossfade timings stay crisp and shorter than normal; continuous/window slots become 0.
        let normal = MotionPolicy()
        #expect(p.duration(for: .press) > 0 && p.duration(for: .press) < normal.duration(for: .press))
        #expect(p.duration(for: .quick) > 0 && p.duration(for: .quick) < normal.duration(for: .quick))
        #expect(p.duration(for: .standard) > 0 && p.duration(for: .standard) < normal.duration(for: .standard))
        #expect(p.duration(for: .panelEnter) == 0)
        #expect(p.duration(for: .panelExit) == 0)
        #expect(p.duration(for: .pulseCycle) == 0)
        #expect(p.duration(for: .ringCycle) == 0)
    }

    @Test("snapshot mode disables all animations and continuous indicators")
    func snapshotPolicy() {
        let p = MotionPolicy(reduceMotion: false, isSnapshot: true)
        #expect(!p.allowsContinuousAnimation)
        #expect(!p.allowsTransformTransitions)
        #expect(!p.allowsWindowAnimation)
        #expect(p.pressScale(pressed: true, emphasis: .key) == 1.0)
        for kind: MotionKind in [.press, .quick, .standard, .panelEnter, .panelExit, .pulseCycle, .ringCycle] {
            #expect(p.duration(for: kind) == 0)
        }
        #expect(p.breathingOpacity(phase: 0.5, active: true) == 1.0)
        let halo = p.ringHalo(phase: 0.5, active: true)
        #expect(halo.scale == 1.0 && halo.opacity == 0.0)
    }
}
