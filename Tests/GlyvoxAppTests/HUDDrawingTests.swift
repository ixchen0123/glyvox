import Observation
import Synchronization
import XCTest
import GlyvoxCore

/// The recording window moves for the whole length of a dictation, so a frame is built
/// once and drawn once (AD-309). `scripts/measure-hud.py` measures the cost.
@MainActor
final class HUDDrawingTests: XCTestCase {
    /// Observed animation state invalidated the view that had just advanced it, which built
    /// every frame twice.
    func testAdvancingTheAnimationNeverInvalidatesTheViewThatReadsIt() {
        let animation = SpatialHUDAnimation()
        let invalidated = Mutex(false)
        withObservationTracking {
            _ = animation.motion.phase
            _ = animation.disco.frame
        } onChange: { invalidated.withLock { $0 = true } }
        for frame in 0..<10 {
            animation.motion.advance(to: Double(frame) / 60, target: 0.8, recording: true)
            animation.disco.advance(to: Double(frame) / 60, target: 0.8, intensity: 0.5)
        }
        XCTAssertGreaterThan(animation.motion.phase, 0)
        XCTAssertFalse(invalidated.withLock { $0 })
    }

    /// A view may be evaluated again for the same moment, by a new level or a layout pass.
    func testBuildingTheSameFrameAgainDoesNotMoveItFurther() {
        var motion = SpatialHUDMotion()
        var disco = HUDDiscoMotion()
        for time in [0, 0.016, 0.032] {
            motion.advance(to: time, target: 0.8, recording: true)
            disco.advance(to: time, target: 0.8, intensity: 0.5)
        }
        let (phase, energy, frame) = (motion.phase, motion.energy, disco.frame)
        motion.advance(to: 0.032, target: 0.8, recording: true)
        disco.advance(to: 0.032, target: 0.8, intensity: 0.5)
        XCTAssertEqual(motion.phase, phase)
        XCTAssertEqual(motion.energy, energy)
        XCTAssertEqual(disco.frame, frame)
    }

    func testBarsMoveInAStraightLineBetweenTwoLevels() {
        let count = DictationPipeline.levelHistoryLength
        let from = WaveformBarValues(heights: (0..<count).map { CGFloat($0) }, shades: Array(repeating: 0.72, count: count))
        let to = WaveformBarValues(heights: Array(repeating: 16, count: count), shades: Array(repeating: 1, count: count))
        var step = to - from
        step.scale(by: 0.25)
        let quarter = from + step
        for bar in 0..<count {
            XCTAssertEqual(quarter.heights[bar], Double(bar) + (16 - Double(bar)) / 4, accuracy: 1e-9)
            XCTAssertEqual(quarter.shades[bar], 0.79, accuracy: 1e-9)
        }
        XCTAssertEqual(WaveformBarValues.zero.magnitudeSquared, 0)
        XCTAssertLessThanOrEqual(count, WaveformBarValues.capacity, "Every bar needs a place in the animated values")
    }
}
