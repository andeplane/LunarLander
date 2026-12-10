// Hand-gesture controls: pinches, taps, the per-mode mappings, the guides and
// the scripted hands the simulator uses.

import Foundation
import XCTest
import simd
@testable import QuietMoonCore

private let dt = 1.0 / 90
private let rightRest = SIMD3<Double>(0.2, 0.9, -0.4)
private let leftRest = SIMD3<Double>(-0.2, 0.9, -0.4)
private let deg = Double.pi / 180

private func openHand(_ position: SIMD3<Double>) -> HandSample {
    HandSample(position: position, pinchDistance: 0.07)
}

private func pinched(_ position: SIMD3<Double>,
                     _ orientation: simd_quatd = simd_quatd(angle: 0, axis: [0, 1, 0])) -> HandSample {
    HandSample(position: position, orientation: orientation, pinchDistance: 0.006)
}

/// Runs lander frames for `seconds` and returns every command.
@discardableResult
private func fly(_ hands: HandControls, left: HandSample?, right: HandSample?, seconds: Double,
                 flying: Bool = true, throttle: Double = 0, steering: HandSteering = .tilt) -> [LanderHandCommand] {
    (0..<max(1, Int((seconds / dt).rounded()))).map { _ in
        hands.lander(HandsFrame(left: left, right: right), dt: dt, flying: flying, throttle: throttle, steering: steering)
    }
}

final class HandGestureTests: XCTestCase {
    func testAxisHasADeadZoneAndClamps() {
        XCTAssertEqual(HandControls.axis(0.01, dead: 0.02, full: 0.1), 0)
        XCTAssertEqual(HandControls.axis(0.06, dead: 0.02, full: 0.1), 0.5, accuracy: 1e-9)
        XCTAssertEqual(HandControls.axis(-0.06, dead: 0.02, full: 0.1), -0.5, accuracy: 1e-9)
        XCTAssertEqual(HandControls.axis(0.5, dead: 0.02, full: 0.1), 1)
        XCTAssertEqual(HandControls.axis(-0.5, dead: 0.02, full: 0.1), -1)
    }

    func testRotationVectorTakesTheShortWay() {
        let turn = rotationVector(simd_quatd(angle: 0.5, axis: [1, 0, 0]))
        XCTAssertEqual(turn.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(turn.y, 0, accuracy: 1e-9)
        // The same rotation written with a negative real part
        let q = simd_quatd(angle: 0.5, axis: [0, 0, 1])
        let flipped = rotationVector(simd_quatd(real: -q.real, imag: -q.imag))
        XCTAssertEqual(flipped.z, 0.5, accuracy: 1e-9)
        XCTAssertEqual(simd_length(rotationVector(simd_quatd(angle: 0, axis: [0, 1, 0]))), 0)
    }

    func testAPinchOnlyGrabsAfterTheHandWasOpen() {
        let hands = HandControls()
        // Still pinching from a menu button: nothing is grabbed
        fly(hands, left: nil, right: pinched(rightRest), seconds: 0.5)
        XCTAssertNil(hands.mainGrab)
        fly(hands, left: nil, right: openHand(rightRest), seconds: 0.05)
        fly(hands, left: nil, right: pinched(rightRest), seconds: 0.05)
        XCTAssertNotNil(hands.mainGrab)
        XCTAssertNil(hands.offGrab)
    }

    func testPinchHasHysteresis() {
        let hands = HandControls()
        fly(hands, left: nil, right: openHand(rightRest), seconds: 0.05)
        // Between the two thresholds nothing starts...
        fly(hands, left: nil, right: HandSample(position: rightRest, pinchDistance: 0.025), seconds: 0.05)
        XCTAssertNil(hands.mainGrab)
        fly(hands, left: nil, right: pinched(rightRest), seconds: 0.05)
        // ...and nothing ends
        fly(hands, left: nil, right: HandSample(position: rightRest, pinchDistance: 0.025), seconds: 0.05)
        XCTAssertNotNil(hands.mainGrab)
        fly(hands, left: nil, right: openHand(rightRest), seconds: 0.05)
        XCTAssertNil(hands.mainGrab)
    }

    func testATapConfirmsOnceInTheBriefing() {
        let hands = HandControls()
        var commands = fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.2, flying: false)
        commands += fly(hands, left: openHand(leftRest), right: pinched(rightRest), seconds: 0.1, flying: false)
        commands += fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 1, flying: false)
        XCTAssertEqual(commands.filter(\.confirm).count, 1)
        XCTAssertEqual(commands.filter(\.pause).count, 0)
        XCTAssertEqual(commands.filter(\.hoverToggle).count, 0)
    }

    func testTwoQuickPinchesPauseAndNothingElse() {
        for flying in [false, true] {
            let hands = HandControls()
            var commands = fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.2, flying: flying)
            for _ in 0..<2 {
                commands += fly(hands, left: pinched(leftRest), right: openHand(rightRest), seconds: 0.1, flying: flying)
                commands += fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.12, flying: flying)
            }
            commands += fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 1, flying: flying)
            XCTAssertEqual(commands.filter(\.pause).count, 1)
            XCTAssertEqual(commands.filter(\.confirm).count, 0)
            XCTAssertEqual(commands.filter(\.hoverToggle).count, 0)
        }
    }

    func testTapsOfDifferentHandsAreNotADoubleTap() {
        let hands = HandControls()
        var commands = fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.2, flying: false)
        commands += fly(hands, left: pinched(leftRest), right: openHand(rightRest), seconds: 0.1, flying: false)
        commands += fly(hands, left: openHand(leftRest), right: pinched(rightRest), seconds: 0.1, flying: false)
        commands += fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 1, flying: false)
        XCTAssertEqual(commands.filter(\.pause).count, 0)
        // One confirm: the second hand's tap must not also skip the next mission's briefing
        XCTAssertEqual(commands.filter(\.confirm).count, 1)
        // The hands are open again, so the next pinch confirms
        commands = fly(hands, left: openHand(leftRest), right: pinched(rightRest), seconds: 0.1, flying: false)
        commands += fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 1, flying: false)
        XCTAssertEqual(commands.filter(\.confirm).count, 1)
    }

    func testAHoldOrADragIsNotATap() {
        let hands = HandControls()
        var commands = fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.2)
        // Held too long
        commands += fly(hands, left: pinched(leftRest), right: openHand(rightRest), seconds: 0.6)
        commands += fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.2)
        // Short but dragged
        commands += fly(hands, left: pinched(leftRest), right: openHand(rightRest), seconds: 0.05)
        commands += fly(hands, left: pinched(leftRest + SIMD3(0, 0.08, 0)), right: openHand(rightRest), seconds: 0.05)
        commands += fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 1)
        XCTAssertEqual(commands.filter(\.hoverToggle).count, 0)
        XCTAssertEqual(commands.filter(\.pause).count, 0)
    }

    func testTheOtherHandsTapTogglesHoverHoldInFlight() {
        let hands = HandControls()
        var commands = fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.2)
        commands += fly(hands, left: pinched(leftRest), right: openHand(rightRest), seconds: 0.1)
        commands += fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 1)
        XCTAssertEqual(commands.filter(\.hoverToggle).count, 1)
        // The main hand's tap does nothing in flight
        commands = fly(hands, left: openHand(leftRest), right: pinched(rightRest), seconds: 0.1)
        commands += fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 1)
        XCTAssertEqual(commands.filter(\.hoverToggle).count, 0)
        XCTAssertEqual(commands.filter(\.confirm).count, 0)
    }

    func testLosingTrackingReleasesAfterAGracePeriod() {
        let hands = HandControls()
        fly(hands, left: nil, right: openHand(rightRest), seconds: 0.05)
        fly(hands, left: nil, right: pinched(rightRest), seconds: 0.1)
        fly(hands, left: nil, right: nil, seconds: 0.1)
        XCTAssertNotNil(hands.mainGrab, "a short dropout keeps the grab")
        fly(hands, left: nil, right: nil, seconds: 0.4)
        XCTAssertNil(hands.mainGrab)
        // Coming back still pinched does not grab again until the hand opens
        fly(hands, left: nil, right: pinched(rightRest), seconds: 0.2)
        XCTAssertNil(hands.mainGrab)
    }

    func testAHandThatComesBackPinchedDoesNotGrab() {
        let hands = HandControls()
        fly(hands, left: nil, right: openHand(rightRest), seconds: 0.1)
        // Out of view for a while with nothing held, back in view already pinched
        fly(hands, left: nil, right: nil, seconds: 0.5)
        fly(hands, left: nil, right: pinched(rightRest), seconds: 0.2)
        XCTAssertNil(hands.mainGrab)
        // A blink shorter than the grace period does not disarm
        fly(hands, left: nil, right: openHand(rightRest), seconds: 0.1)
        fly(hands, left: nil, right: nil, seconds: 0.1)
        fly(hands, left: nil, right: pinched(rightRest), seconds: 0.1)
        XCTAssertNotNil(hands.mainGrab)
    }

    func testResetDropsEverything() {
        let hands = HandControls()
        fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.05)
        fly(hands, left: pinched(leftRest), right: pinched(rightRest), seconds: 0.2)
        XCTAssertNotNil(hands.mainGrab)
        XCTAssertNotNil(hands.offGrab)
        hands.reset()
        XCTAssertNil(hands.mainGrab)
        XCTAssertNil(hands.offGrab)
        XCTAssertTrue(hands.landerGuides(LanderHandCommand()).isEmpty)
    }
}

final class LanderHandTests: XCTestCase {
    /// Some arbitrary way of holding the hand: only the change since the grab counts.
    private let hold = simd_quatd(angle: 0.7, axis: simd_normalize(SIMD3<Double>(0.3, 0.5, 0.8)))

    private func grabbed(steering: HandSteering = .tilt) -> HandControls {
        let hands = HandControls()
        fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.05, steering: steering)
        let first = fly(hands, left: openHand(leftRest), right: pinched(rightRest, hold), seconds: 0.4, steering: steering).last!
        XCTAssertEqual(first.tiltX, 0)
        XCTAssertEqual(first.tiltY, 0)
        XCTAssertEqual(first.yaw, 0)
        XCTAssertNil(first.throttle)
        return hands
    }

    func testTiltingTheHandForwardPitchesForward() {
        let hands = grabbed()
        // Fingers down 15°: a rotation about +x by -15°
        let tilted = simd_quatd(angle: -15 * deg, axis: [1, 0, 0]) * hold
        let command = fly(hands, left: openHand(leftRest), right: pinched(rightRest, tilted), seconds: 1).last!
        XCTAssertEqual(command.tiltY, (15.0 - 3) / (30 - 3), accuracy: 1e-3)
        XCTAssertEqual(command.tiltX, 0, accuracy: 1e-6)
        XCTAssertEqual(command.yaw, 0, accuracy: 1e-6)
    }

    func testRollingTheHandRightRollsRightAndPegsAtFull() {
        let hands = grabbed()
        let rolled = simd_quatd(angle: -40 * deg, axis: [0, 0, 1]) * hold
        let command = fly(hands, left: openHand(leftRest), right: pinched(rightRest, rolled), seconds: 1).last!
        XCTAssertEqual(command.tiltX, 1)
        XCTAssertEqual(command.tiltY, 0, accuracy: 1e-6)
    }

    func testTwistingTheHandLeftYawsLeft() {
        let hands = grabbed()
        let twisted = simd_quatd(angle: 22 * deg, axis: [0, 1, 0]) * hold
        let command = fly(hands, left: openHand(leftRest), right: pinched(rightRest, twisted), seconds: 1).last!
        XCTAssertEqual(command.yaw, (22.0 - 9) / (35 - 9), accuracy: 1e-3)
        XCTAssertEqual(command.tiltX, 0, accuracy: 1e-6)
        XCTAssertEqual(command.tiltY, 0, accuracy: 1e-6)
    }

    func testSmallWobblesStayInTheDeadZoneAndLettingGoLevels() {
        let hands = grabbed()
        let wobble = simd_quatd(angle: 2 * deg, axis: simd_normalize(SIMD3<Double>(1, 0.4, 1))) * hold
        var command = fly(hands, left: openHand(leftRest), right: pinched(rightRest, wobble), seconds: 0.5).last!
        XCTAssertEqual(command.tiltX, 0)
        XCTAssertEqual(command.tiltY, 0)
        XCTAssertEqual(command.yaw, 0)
        let tilted = simd_quatd(angle: -25 * deg, axis: [1, 0, 0]) * hold
        command = fly(hands, left: openHand(leftRest), right: pinched(rightRest, tilted), seconds: 0.5).last!
        XCTAssertGreaterThan(command.tiltY, 0.7)
        command = fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.05).last!
        XCTAssertEqual(command.tiltY, 0)
    }

    func testMoveSteeringWorksLikeAJoystick() {
        let hands = grabbed(steering: .move)
        // Right and forward by half the travel past the dead zone
        let half = 0.012 + (0.08 - 0.012) / 2
        let moved = rightRest + SIMD3(half, 0, -half)
        // Tilting the hand does not steer in this mode
        let tilted = simd_quatd(angle: -20 * deg, axis: [1, 0, 0]) * hold
        let command = fly(hands, left: openHand(leftRest), right: pinched(moved, tilted), seconds: 1, steering: .move).last!
        XCTAssertEqual(command.tiltX, 0.5, accuracy: 1e-3)
        XCTAssertEqual(command.tiltY, 0.5, accuracy: 1e-3)
    }

    func testSwappedHandsSteerWithTheLeft() {
        let hands = HandControls()
        hands.swapHands = true
        fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.05)
        fly(hands, left: pinched(leftRest, hold), right: openHand(rightRest), seconds: 0.4)
        let tilted = simd_quatd(angle: -15 * deg, axis: [1, 0, 0]) * hold
        let command = fly(hands, left: pinched(leftRest, tilted), right: openHand(rightRest), seconds: 1).last!
        XCTAssertGreaterThan(command.tiltY, 0.4)
        XCTAssertNil(command.throttle)
    }

    func testTheLeverHandSetsTheThrottleFromWhereItStood() {
        let hands = HandControls()
        fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.05, throttle: 0.3)
        // Holding still leaves the lever (and a hover hold) alone
        var command = fly(hands, left: pinched(leftRest), right: openHand(rightRest), seconds: 0.5, throttle: 0.3).last!
        XCTAssertNil(command.throttle)
        // 5 cm past the dead zone is a fifth of the travel
        command = fly(hands, left: pinched(leftRest + SIMD3(0, 0.06, 0)), right: openHand(rightRest), seconds: 1, throttle: 0.3).last!
        XCTAssertEqual(command.throttle ?? -1, 0.5, accuracy: 1e-3)
        // The throttle argument follows the lever while it is held; the grab's base must not drift with it
        command = fly(hands, left: pinched(leftRest + SIMD3(0, 0.06, 0)), right: openHand(rightRest), seconds: 0.5, throttle: 0.5).last!
        XCTAssertEqual(command.throttle ?? -1, 0.5, accuracy: 1e-3)
        // Back at the grab point the lever is back where it was
        command = fly(hands, left: pinched(leftRest), right: openHand(rightRest), seconds: 1, throttle: 0.5).last!
        XCTAssertEqual(command.throttle ?? -1, 0.3, accuracy: 1e-3)
        // Letting go leaves the lever alone again
        command = fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.05, throttle: 0.3).last!
        XCTAssertNil(command.throttle)
    }

    func testATapsWobbleLeavesTheLeverAlone() {
        let hands = HandControls()
        var commands = fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.05, throttle: 0.4)
        // A short pinch that drifts 2 cm up: a tap (hover hold), not a throttle change
        commands += fly(hands, left: pinched(leftRest), right: openHand(rightRest), seconds: 0.05, throttle: 0.4)
        commands += fly(hands, left: pinched(leftRest + SIMD3(0, 0.02, 0)), right: openHand(rightRest), seconds: 0.1, throttle: 0.4)
        commands += fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 1, throttle: 0.4)
        XCTAssertTrue(commands.allSatisfy { $0.throttle == nil })
        XCTAssertEqual(commands.filter(\.hoverToggle).count, 1)
        // The same drift held on is the lever, from the moment it can no longer be a tap
        fly(hands, left: pinched(leftRest), right: openHand(rightRest), seconds: 0.05, throttle: 0.4)
        let held = fly(hands, left: pinched(leftRest + SIMD3(0, 0.02, 0)), right: openHand(rightRest), seconds: 1, throttle: 0.4)
        XCTAssertNil(held[5].throttle)
        // Taken from where it stood: the drift during the tap window does not jump the throttle
        XCTAssertEqual(held.last?.throttle ?? -1, 0.4, accuracy: 1e-3)
        XCTAssertTrue(held.allSatisfy { $0.throttle == nil || abs($0.throttle! - 0.4) < 1e-3 })
        // Moving on from there works as usual
        let raised = fly(hands, left: pinched(leftRest + SIMD3(0, 0.07, 0)), right: openHand(rightRest), seconds: 1, throttle: 0.4)
        XCTAssertEqual(raised.last?.throttle ?? -1, 0.4 + 0.05 / 0.25, accuracy: 1e-3)
    }

    func testASlowPinchStillBeginsTheDescentButIsNoTapInFlight() {
        let hands = HandControls()
        var commands = fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.2, flying: false)
        commands += fly(hands, left: openHand(leftRest), right: pinched(rightRest), seconds: 0.7, flying: false)
        commands += fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 1, flying: false)
        XCTAssertEqual(commands.filter(\.confirm).count, 1)
        // In flight the same slow pinch of the lever hand is a grab, not a hover-hold tap
        commands = fly(hands, left: pinched(leftRest), right: openHand(rightRest), seconds: 0.7)
        commands += fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 1)
        XCTAssertEqual(commands.filter(\.hoverToggle).count, 0)
    }

    func testAPinchHeldThroughTheTouchdownDoesNotConfirm() {
        let hands = HandControls()
        fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.05)
        // Taken just before the touchdown, let go just after
        fly(hands, left: pinched(leftRest), right: pinched(rightRest), seconds: 0.1)
        var commands = fly(hands, left: pinched(leftRest), right: pinched(rightRest), seconds: 0.1, flying: false)
        XCTAssertNil(hands.mainGrab)
        commands += fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 1, flying: false)
        XCTAssertEqual(commands.filter(\.confirm).count, 0)
        // A fresh pinch then moves on
        commands = fly(hands, left: openHand(leftRest), right: pinched(rightRest), seconds: 0.1, flying: false)
        commands += fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 1, flying: false)
        XCTAssertEqual(commands.filter(\.confirm).count, 1)
    }

    func testTheLeverStopsAtItsEndsAndComesBackAtOnce() {
        let hands = HandControls()
        fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.05, throttle: 0.3)
        fly(hands, left: pinched(leftRest), right: openHand(rightRest), seconds: 0.1, throttle: 0.3)
        var command = fly(hands, left: pinched(leftRest + SIMD3(0, 0.5, 0)), right: openHand(rightRest), seconds: 1, throttle: 0.3).last!
        XCTAssertEqual(command.throttle ?? -1, 1)
        // 5 cm down from far above the top takes a fifth off straight away
        command = fly(hands, left: pinched(leftRest + SIMD3(0, 0.45, 0)), right: openHand(rightRest), seconds: 1, throttle: 1).last!
        XCTAssertEqual(command.throttle ?? -1, 0.8, accuracy: 1e-3)
        command = fly(hands, left: pinched(leftRest + SIMD3(0, -0.5, 0)), right: openHand(rightRest), seconds: 1, throttle: 0.8).last!
        XCTAssertEqual(command.throttle ?? -1, 0)
    }

    func testGuidesAppearWithTheGrabs() {
        let hands = HandControls()
        fly(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.05, throttle: 0.4)
        XCTAssertTrue(hands.landerGuides(LanderHandCommand()).isEmpty)
        var command = fly(hands, left: openHand(leftRest), right: pinched(rightRest), seconds: 0.2, throttle: 0.4).last!
        let stick = hands.landerGuides(command)
        XCTAssertEqual(stick.count, 4)
        // The attitude plate floats over the hand
        XCTAssertTrue(stick.allSatisfy { $0.center.y > rightRest.y + 0.05 && abs($0.center.x - rightRest.x) < 0.06 })
        command = fly(hands, left: pinched(leftRest), right: pinched(rightRest), seconds: 0.2, throttle: 0.4).last!
        let both = hands.landerGuides(command)
        XCTAssertEqual(both.count, 9)
        // The throttle rail spans the lever's travel, with the grab point at 40 %
        let rail = both[4]
        XCTAssertEqual(rail.size.y, hands.config.throttleTravel, accuracy: 1e-9)
        XCTAssertEqual(rail.center.y, leftRest.y + (0.5 - 0.4) * hands.config.throttleTravel, accuracy: 1e-9)
        XCTAssertGreaterThan(rail.center.x, leftRest.x)
    }

    func testBarsRunFromEndToEnd() {
        let a = SIMD3<Double>(0.1, 0.2, -0.3), b = SIMD3<Double>(0.25, -0.1, -0.5)
        let bar = HandGuideShape.bar(from: a, to: b, thickness: 0.004, color: HandGuideColor.line)
        XCTAssertEqual(bar.size.y, simd_distance(a, b), accuracy: 1e-9)
        let top = bar.center + bar.orientation.act([0, bar.size.y / 2, 0])
        XCTAssertEqual(simd_distance(top, b), 0, accuracy: 1e-9)
        // Straight down is the one direction the shortest-arc rotation cannot do
        let down = HandGuideShape.bar(from: [0, 1, 0], to: [0, 0, 0], thickness: 0.004, color: HandGuideColor.line)
        XCTAssertEqual(down.orientation.act([0, 1, 0]).y, -1, accuracy: 1e-9)
    }
}

final class ExploreAndRoverHandTests: XCTestCase {
    private func explore(_ hands: HandControls, left: HandSample?, right: HandSample?, seconds: Double) -> ExploreHandCommand {
        var command = ExploreHandCommand()
        for _ in 0..<Int((seconds / dt).rounded()) { command = hands.explore(HandsFrame(left: left, right: right), dt: dt) }
        return command
    }

    private func rover(_ hands: HandControls, left: HandSample?, right: HandSample?, seconds: Double) -> RoverHandCommand {
        var command = RoverHandCommand()
        for _ in 0..<Int((seconds / dt).rounded()) { command = hands.rover(HandsFrame(left: left, right: right), dt: dt) }
        return command
    }

    func testPushingTheHandFliesThatWay() {
        let hands = HandControls()
        _ = explore(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.05)
        var command = explore(hands, left: openHand(leftRest), right: pinched(rightRest), seconds: 0.3)
        XCTAssertEqual(simd_length(command.move), 0)
        // Half speed forward
        command = explore(hands, left: openHand(leftRest), right: pinched(rightRest + SIMD3(0, 0, -0.07)), seconds: 1)
        XCTAssertEqual(command.move.z, -0.5, accuracy: 1e-3)
        XCTAssertEqual(command.move.x, 0, accuracy: 1e-6)
        XCTAssertFalse(command.boost)
        // Far up and to the right: full speed, boosted, along the push
        command = explore(hands, left: openHand(leftRest), right: pinched(rightRest + SIMD3(0.2, 0.2, 0)), seconds: 1)
        XCTAssertEqual(simd_length(command.move), 1, accuracy: 1e-6)
        XCTAssertEqual(command.move.x, command.move.y, accuracy: 1e-6)
        XCTAssertTrue(command.boost)
        command = explore(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.05)
        XCTAssertEqual(simd_length(command.move), 0)
    }

    func testTheOtherHandTurns() {
        let hands = HandControls()
        _ = explore(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.05)
        _ = explore(hands, left: pinched(leftRest), right: openHand(rightRest), seconds: 0.3)
        var command = explore(hands, left: pinched(leftRest + SIMD3(0.06, 0.05, 0)), right: openHand(rightRest), seconds: 1)
        XCTAssertEqual(command.turn, 0.5, accuracy: 1e-3)
        XCTAssertEqual(simd_length(command.move), 0)
        XCTAssertEqual(hands.exploreGuides(command).count, 2)
        command = explore(hands, left: pinched(leftRest + SIMD3(-0.3, 0, 0)), right: openHand(rightRest), seconds: 1)
        XCTAssertEqual(command.turn, -1)
    }

    /// Hands 36 cm apart on a wheel turned by `angle` (positive: right hand higher) and pushed forward.
    private func wheel(angle: Double, push: Double) -> (HandSample, HandSample) {
        let middle = SIMD3<Double>(0, 0.9, -0.4 - push)
        let half = SIMD3(0.18 * cos(angle), 0.18 * sin(angle), 0)
        return (pinched(middle - half), pinched(middle + half))
    }

    func testTheWheelSteersAndPushingDrives() {
        let hands = HandControls()
        _ = rover(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.05)
        var (left, right) = wheel(angle: 0, push: 0)
        var command = rover(hands, left: left, right: right, seconds: 0.3)
        XCTAssertEqual(command.steer, 0)
        XCTAssertEqual(command.throttle, 0)
        // Right hand up 19°: half lock to the left
        (left, right) = wheel(angle: 19 * deg, push: 0)
        command = rover(hands, left: left, right: right, seconds: 1)
        XCTAssertEqual(command.steer, (19.0 - 3) / (35 - 3), accuracy: 1e-3)
        XCTAssertEqual(command.throttle, 0)
        // Pushed away: half throttle; turned hard right: full lock
        (left, right) = wheel(angle: -50 * deg, push: 0.0575)
        command = rover(hands, left: left, right: right, seconds: 1)
        XCTAssertEqual(command.steer, -1)
        XCTAssertEqual(command.throttle, 0.5, accuracy: 1e-3)
        XCTAssertFalse(hands.roverGuides(command).isEmpty)
        // Pulled back: reverse
        (left, right) = wheel(angle: 0, push: -0.2)
        command = rover(hands, left: left, right: right, seconds: 1)
        XCTAssertEqual(command.throttle, -1)
        command = rover(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.05)
        XCTAssertEqual(command.steer, 0)
        XCTAssertEqual(command.throttle, 0)
        XCTAssertTrue(hands.roverGuides(command).isEmpty)
    }

    func testTakingTheWheelWithUnevenHandsDoesNotSteer() {
        let hands = HandControls()
        _ = rover(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.05)
        // Right hand 4 cm higher when the wheel is taken
        var (left, right) = wheel(angle: atan2(0.04, 0.36), push: 0)
        var command = rover(hands, left: left, right: right, seconds: 0.5)
        XCTAssertEqual(command.steer, 0)
        // Turning it from there steers by the turn
        (left, right) = wheel(angle: atan2(0.04, 0.36) + 19 * deg, push: 0)
        command = rover(hands, left: left, right: right, seconds: 1)
        XCTAssertEqual(command.steer, (19.0 - 3) / (35 - 3), accuracy: 1e-3)
    }

    func testOneHandTakesOverCentredAndWorksAsAJoystick() {
        let hands = HandControls()
        _ = rover(hands, left: openHand(leftRest), right: openHand(rightRest), seconds: 0.05)
        let level = wheel(angle: 0, push: 0)
        _ = rover(hands, left: level.0, right: level.1, seconds: 0.3)
        let (left, right) = wheel(angle: 25 * deg, push: 0.08)
        var command = rover(hands, left: left, right: right, seconds: 1)
        XCTAssertGreaterThan(command.steer, 0.5)
        XCTAssertGreaterThan(command.throttle, 0.5)
        // The left hand lets go: the right hand starts from neutral where it is
        command = rover(hands, left: openHand(leftRest), right: right, seconds: 0.3)
        XCTAssertEqual(command.steer, 0)
        XCTAssertEqual(command.throttle, 0)
        // Right and forward by half the travel past the dead zone: steer right, drive
        var moved = right
        moved.position += SIMD3(0.0575, 0, -0.0575)
        command = rover(hands, left: openHand(leftRest), right: moved, seconds: 1)
        XCTAssertEqual(command.steer, -0.5, accuracy: 1e-3)
        XCTAssertEqual(command.throttle, 0.5, accuracy: 1e-3)
    }

    func testTheOtherHandsTapSwitchesTheRoverView() {
        let hands = HandControls()
        var toggles = 0, pauses = 0
        func run(left: HandSample, seconds: Double) {
            for _ in 0..<Int((seconds / dt).rounded()) {
                let command = hands.rover(HandsFrame(left: left, right: openHand(rightRest)), dt: dt)
                if command.toggleView { toggles += 1 }
                if command.pause { pauses += 1 }
            }
        }
        run(left: openHand(leftRest), seconds: 0.1)
        run(left: pinched(leftRest), seconds: 0.1)
        run(left: openHand(leftRest), seconds: 1)
        XCTAssertEqual(toggles, 1)
        XCTAssertEqual(pauses, 0)
    }
}

final class ScriptedHandsTests: XCTestCase {
    private let head = SIMD3<Double>(0, 1.1, 0)

    func testScriptedHandsBeginTheDescentAndFlyTheLander() {
        let game = LanderGame(sampler: TerrainHeightSampler())
        let hands = HandControls()
        var script = ScriptedHands()
        let step = 1.0 / 60
        var steered = false
        var flownFor = 0.0
        for _ in 0..<Int(14 / step) {
            let flying = game.phase == .flying
            let frame = script.frame(mode: .lander, dt: step, head: head, flying: flying)
            let engine = game.body.engine
            let command = hands.lander(frame, dt: step, flying: flying,
                                       throttle: engine.hoverHold ? game.body.lastEffectiveThrottle : engine.lever)
            var input = LanderInput()
            input.tiltXAxis = command.tiltX
            input.tiltYAxis = command.tiltY
            input.yawAxis = command.yaw
            input.throttleAbsolute = command.throttle
            input.confirm = command.confirm
            input.hoverToggle = command.hoverToggle
            XCTAssertFalse(command.pause)
            game.update(frameDt: step, input: input)
            if flying {
                flownFor += step
                if abs(command.tiltX) > 0.1 || abs(command.tiltY) > 0.1 { steered = true }
                if flownFor > 6 { break }
            }
        }
        XCTAssertEqual(game.phase, .flying, "the scripted tap begins the descent")
        XCTAssertGreaterThan(flownFor, 6)
        XCTAssertEqual(game.body.engine.lever, 0.5, accuracy: 0.03)
        XCTAssertTrue(steered)
        XCTAssertFalse(hands.landerGuides(LanderHandCommand()).isEmpty)
    }

    func testScriptedHandsFlyAndDrive() {
        var hands = HandControls()
        var script = ScriptedHands()
        var flight = ExploreHandCommand()
        var turned = false
        for _ in 0..<Int(7 / dt) {
            flight = hands.explore(script.frame(mode: .explore, dt: dt, head: head), dt: dt)
            if flight.turn > 0.3 { turned = true }
        }
        XCTAssertLessThan(flight.move.z, -0.7)
        XCTAssertTrue(turned)

        hands = HandControls()
        script = ScriptedHands()
        var left = false, right = false
        var drive = RoverHandCommand()
        for _ in 0..<Int(12 / dt) {
            drive = hands.rover(script.frame(mode: .rover, dt: dt, head: head), dt: dt)
            if drive.steer > 0.3 { left = true }
            if drive.steer < -0.3 { right = true }
        }
        XCTAssertGreaterThan(drive.throttle, 0.8)
        XCTAssertTrue(left && right, "the scripted wheel weaves both ways")
    }
}

final class HandBindingTests: XCTestCase {
    func testEveryModeListsItsGestures() {
        for mode in GameMode.allCases {
            for swap in [false, true] {
                for steering in HandSteering.allCases {
                    let bindings = mode.handBindings(steering: steering, swapHands: swap)
                    XCTAssertEqual(Set(bindings.map(\.gesture)).count, bindings.count, "\(mode) lists a gesture twice")
                    XCTAssertTrue(bindings.allSatisfy { !$0.symbol.isEmpty && !$0.action.isEmpty })
                    XCTAssertEqual(bindings.last?.action, "Pause")
                    XCTAssertEqual(mode.handTips(steering: steering, swapHands: swap).count, 3)
                }
            }
        }
        XCTAssertTrue(GameMode.lander.handBindings().contains(HandBinding("arrow.up.and.down", "Left hand: pinch, hold and raise or lower", "Throttle")))
        XCTAssertTrue(GameMode.lander.handBindings(swapHands: true).contains { $0.gesture.hasPrefix("Right hand") && $0.action == "Throttle" })
        XCTAssertTrue(GameMode.lander.handTips(steering: .move)[1].contains("joystick"))
    }

    func testHandSettingsDefaultAndRoundTrip() throws {
        var s = GameSettings()
        XCTAssertTrue(s.handControls)
        XCTAssertEqual(s.handSteering, .tilt)
        XCTAssertFalse(s.swapHands)
        s.handControls = false
        s.handSteering = .move
        s.swapHands = true
        let decoded = try JSONDecoder().decode(GameSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(decoded, s)
        // Settings saved before hand controls existed, or with a steering this build does not know
        let old = try JSONDecoder().decode(GameSettings.self, from: Data(#"{"snapTurn":true,"handSteering":"wave"}"#.utf8))
        XCTAssertTrue(old.snapTurn)
        XCTAssertTrue(old.handControls)
        XCTAssertEqual(old.handSteering, .tilt)
    }
}
