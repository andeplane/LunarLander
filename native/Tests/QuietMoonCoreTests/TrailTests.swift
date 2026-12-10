// The Long Quiet, phase 2 (the trail by buggy): route, pinger, supplies, passes, and a full
// autopilot run on the real terrain with the real rover body.

import XCTest
import simd
@testable import QuietMoonCore

final class TrailTests: XCTestCase {
    private static let sampler = TerrainHeightSampler()
    private static let plover = SIMD2<Double>(0, 0)
    private static let route = TrailRoute(plover: plover) { sampler.height($0, $1) }
    /// Where the Mac's campaign puts the Plover when phase 2 is started on its own (the lander
    /// game's first pad).
    private static let padPlover = SIMD2<Double>(608, -2761)

    func testRouteRunsEastAboutFourKilometresOverGentleGround() {
        let route = Self.route
        XCTAssertGreaterThan(route.worldLength, 3900)
        XCTAssertLessThan(route.worldLength, 4400)
        XCTAssertGreaterThan(route.points.last!.x, 3900)
        // Same terrain, same route
        let again = TrailRoute(plover: Self.plover) { Self.sampler.height($0, $1) }
        XCTAssertEqual(again.points, route.points)
        // The line keeps to slopes a loaded buggy can take
        var steep = 0
        for p in route.points {
            let h = Self.sampler.height(p.x, p.y)
            let s = max(abs(Self.sampler.height(p.x + 3, p.y) - h), abs(Self.sampler.height(p.x, p.y + 3) - h)) / 3
            if s > 0.36 { steep += 1 }   // 20°
        }
        XCTAssertLessThan(steep, route.points.count / 50, "too much of the line is steeper than 20°")
        // Depots in story order, near the line; the base beyond its end
        let d2 = route.site(.depotTwo), d1 = route.site(.depotOne)
        XCTAssertEqual(route.storyKm(at: d2.position), 27, accuracy: 1.5)
        XCTAssertEqual(route.storyKm(at: d1.position), 53, accuracy: 1.5)
        XCTAssertEqual(abs(route.project(d2.position).offset), 62, accuracy: 3)
        XCTAssertEqual(abs(route.project(d1.position).offset), 28, accuracy: 3)
        XCTAssertGreaterThan(route.site(.gnomon).position.x, route.points.last!.x)
    }

    func testBaseLayoutFollowsTheBook() {
        let base = TrailBase(gnomon: [1000, 500])
        XCTAssertEqual(simd_distance(base.petrel, base.gnomon), 300, accuracy: 3)
        // Stakes south of the taller spire, the shelter north looking through the notch at the kettle
        XCTAssertGreaterThan(base.stakes.y, base.tallSpire.y + 40)
        XCTAssertEqual(base.kettle.x, base.gnomon.x)
        XCTAssertEqual(base.shelter.x, base.gnomon.x)
        XCTAssertLessThan(base.shelter.y, base.kettle.y)
        XCTAssertEqual(base.stakePositions.count, 14)
        // Twelve close the loop; 13 and 14 stand a boot's length from 1 and 2
        let s = base.stakePositions
        XCTAssertLessThan(simd_distance(s[12], s[0]), 0.5)
        XCTAssertLessThan(simd_distance(s[13], s[1]), 0.5)
        let spread = s.map { simd_distance($0, base.stakes) }.max()!
        XCTAssertLessThan(spread, 3.2)
    }

    func testBearingsCrossAtTheStake() {
        let stake = SIMD2<Double>(100, -40)
        let a = SIMD2<Double>(0, 0), b = SIMD2<Double>(30, 60)
        XCTAssertEqual(TrailPinger.bearing(from: [0, 0], to: [0, -10]), 0, accuracy: 1e-9)
        XCTAssertEqual(TrailPinger.bearing(from: [0, 0], to: [10, 0]), 90, accuracy: 1e-9)
        XCTAssertEqual(TrailPinger.bearing(from: [0, 0], to: [0, 10]), 180, accuracy: 1e-9)
        let fix = TrailPinger.cross(TrailBearing(station: a, degrees: TrailPinger.bearing(from: a, to: stake), target: .depotTwo),
                                    TrailBearing(station: b, degrees: TrailPinger.bearing(from: b, to: stake), target: .depotTwo))
        XCTAssertNotNil(fix)
        XCTAssertEqual(simd_distance(fix!, stake), 0, accuracy: 1e-6)
        // The loop's error is small and repeatable
        let r1 = TrailPinger.loopReading(from: a, to: stake), r2 = TrailPinger.loopReading(from: a, to: stake)
        XCTAssertEqual(r1, r2)
        XCTAssertEqual(r1, TrailPinger.bearing(from: a, to: stake), accuracy: 2.01)
        // Two stations side by side along the line give no fix
        let c = SIMD2<Double>(10, -4)
        XCTAssertNil(TrailPinger.cross(TrailBearing(station: a, degrees: TrailPinger.bearing(from: a, to: stake), target: .depotTwo),
                                       TrailBearing(station: c, degrees: TrailPinger.bearing(from: c, to: stake), target: .depotTwo)))
    }

    func testPingerNeedsLineOfSight() {
        let flat: (Double, Double) -> Double = { _, _ in 0 }
        XCTAssertTrue(TrailPinger.audible(receiver: [0, 0], stake: [150, 0], height: flat))
        XCTAssertFalse(TrailPinger.audible(receiver: [0, 0], stake: [260, 0], height: flat))
        let ridge: (Double, Double) -> Double = { x, _ in abs(x - 75) < 10 ? 6 : 0 }
        XCTAssertFalse(TrailPinger.audible(receiver: [0, 0], stake: [150, 0], height: ridge))
    }

    func testAirAndBattery() {
        var s = TrailSupplies()
        XCTAssertEqual(s.airHours, 80)
        XCTAssertTrue(s.breathe(hours: 10))
        XCTAssertEqual(s.spareBottles, 8)
        XCTAssertEqual(s.bottleHoursLeft, 6, accuracy: 1e-9)
        XCTAssertFalse(s.breathe(hours: 71))
        var b = TrailSupplies()
        b.run(hours: 2, speedShare: 1, climb: 0, sunElevationDeg: 30)
        // 100 - 2 h x (12 drive + 1 idle - 4.5 sun at 30 degrees)
        XCTAssertEqual(b.battery, 83, accuracy: 1e-9)
        let low = b.battery
        b.run(hours: 3, speedShare: 0, climb: 0, sunElevationDeg: 30)
        XCTAssertGreaterThan(b.battery, low)
        var flat = TrailSupplies(), hill = TrailSupplies()
        flat.run(hours: 1, speedShare: 1, climb: 0, sunElevationDeg: 30)
        hill.run(hours: 1, speedShare: 1, climb: 0.5, sunElevationDeg: 30)
        XCTAssertLessThan(hill.battery, flat.battery)
        var empty = TrailSupplies(battery: 5)
        XCTAssertLessThan(empty.speedLimit, 0.5)
        empty.battery = 50
        XCTAssertEqual(empty.speedLimit, 1)
    }

    func testHeronPassesEndBeforeTheGap() {
        let passes = HeronPasses.passes
        XCTAssertEqual(passes.first?.orbit, 22)
        XCTAssertEqual(passes.last?.orbit, 29)
        XCTAssertEqual(passes[6].rise, 31.7, accuracy: 0.3)   // "L plus thirty-one and a half"
        XCTAssertLessThan(passes.last!.set, 34)
        XCTAssertTrue(HeronPasses.status(at: 40).contains("L+74"))
        XCTAssertTrue(HeronPasses.status(at: passes[1].rise + 0.01).hasPrefix("HERON"))
        XCTAssertEqual(TrailClock.sunElevation(hours: 20), 32, accuracy: 1e-9)
        XCTAssertEqual(TrailClock.sunElevation(hours: 50), 20, accuracy: 1e-9)
    }

    func testObjectivesStartWithStrippingTheShip() {
        let phase = TrailPhase(route: Self.route) { Self.sampler.height($0, $1) }
        XCTAssertTrue(phase.isActive("strip"))
        XCTAssertEqual(phase.progress.tanks, 78)
        XCTAssertEqual(phase.openClue?.id, "intro")
        phase.dismissClue()
        let start = phase.route.points[0]
        let rover = TrailRover(position: SIMD3(start.x, 0, start.y))
        let events = phase.step(dt: 1.0 / 60, rover: rover, input: TrailInput(interact: true))
        XCTAssertTrue(events.contains(.tanks(84)))
        XCTAssertTrue(phase.isDone("strip"))
        XCTAssertTrue(phase.isActive("depotTwo"))
    }

    /// An overturned buggy is put back on its wheels after a moment, and only once per tip-over.
    func testAutopilotRightsAnOverturnedBuggy() {
        let phase = TrailPhase(route: Self.route) { Self.sampler.height($0, $1) }
        phase.dismissClue()
        let p = phase.route.point(at: 400)
        let rover = TrailRover(position: SIMD3(p.x, Self.sampler.height(p.x, p.y), p.y), overturned: true)
        let pilot = TrailAutopilot()
        var recovers = 0
        for _ in 0..<30 {   // 3 s
            if pilot.controls(phase: phase, rover: rover, forward: SIMD2(1, 0), dt: 0.1).recover { recovers += 1 }
        }
        XCTAssertEqual(recovers, 1)
    }

    /// Wherever the Plover stands, the autopilot finds a second station for each depot from
    /// where its first bearing would be taken, and the two bearings make a fix near the stake.
    func testSecondBearingStationsGiveAFix() {
        let sampler = Self.sampler
        let height: (Double, Double) -> Double = { sampler.height($0, $1) }
        for plover in [Self.plover, Self.padPlover, SIMD2(-1500, 900), SIMD2(2500, 2500)] {
            let route = TrailRoute(plover: plover, height: height)
            for depot in [TrailSiteID.depotTwo, .depotOne] {
                let stake = route.site(depot).position
                // First heard along the line (or beside the stake when the ground hides it)
                var station = stake + simd_normalize(route.points[0] - stake) * 8
                var d = 0.0
                while d < route.worldLength {
                    let q = route.point(at: d)
                    if TrailPinger.audible(receiver: q, stake: stake, height: height) { station = q; break }
                    d += 2
                }
                let first = TrailBearing(station: station, degrees: TrailPinger.loopReading(from: station, to: stake), target: depot)
                let stations = TrailAutopilot.secondStations(first: first, stake: stake, height: height)
                guard simd_distance(station, stake) > 40 else { continue }
                XCTAssertFalse(stations.isEmpty, "no second station for \(depot) with the Plover at \(plover)")
                for q in stations {
                    let second = TrailBearing(station: q, degrees: TrailPinger.loopReading(from: q, to: stake), target: depot)
                    let fix = TrailPinger.cross(first, second)
                    XCTAssertNotNil(fix, "station \(q) gives no fix for \(depot)")
                    if let fix { XCTAssertLessThan(simd_distance(fix, stake), 25) }
                }
            }
        }
    }

    /// The whole phase, played by the autopilot on the real terrain with the real rover body.
    func testAutopilotCompletesTheTrail() {
        let sampler = Self.sampler
        let ground = TerrainRoverGround(sampler: sampler)
        let route = TrailRoute(plover: Self.padPlover) { sampler.height($0, $1) }
        let phase = TrailPhase(route: route) { sampler.height($0, $1) }
        let start = phase.route.points[0]
        let spot = RoverParking.spot(nearX: start.x, z: start.y) { sampler.height($0, $1) }
        let rover = RoverBody(ground: ground, spawn: spot, yaw: -.pi / 2)
        let pilot = TrailAutopilot()
        let dt = 1.0 / 60
        var time = 0.0
        var clues: [String] = []
        var crust = 0, recoveries = 0
        var lastReport = 0.0
        while !phase.completed && phase.failure == nil && time < 3600 {
            let f = rover.forward
            let state = TrailRover(rover)
            let c = pilot.controls(phase: phase, rover: state, forward: SIMD2(f.x, f.z), dt: dt)
            if c.dismiss { phase.dismissClue() }
            if c.recover {
                recoveries += 1
                let p = rover.position
                let at = c.recoverAt ?? SIMD2(p.x, p.z)
                rover.reset(spawn: RoverParking.spot(nearX: at.x, z: at.y) { sampler.height($0, $1) }, yaw: -rover.bearing)
                _ = phase.recovered()
            }
            let limit = phase.speedLimit
            rover.throttle = limit == 0 ? 0 : (c.throttle > 0 ? min(c.throttle, limit) : c.throttle)
            rover.steer = c.steer
            rover.brake = c.brake || limit == 0
            rover.step(dt: dt)
            if rover.position.y < sampler.height(rover.position.x, rover.position.z) - 2 {
                let p = rover.position
                rover.reset(spawn: RoverParking.spot(nearX: p.x, z: p.z) { sampler.height($0, $1) }, yaw: -rover.bearing)
            }
            let after = TrailRover(rover)
            for e in phase.step(dt: dt, rover: after, input: TrailInput(interact: c.interact, bearing: c.bearing, rest: c.rest)) {
                if case let .clue(clue) = e { clues.append(clue.id) }
                if case .crustBroke = e { crust += 1 }
            }
            time += dt
            if time - lastReport > 60 {
                lastReport = time
                print(String(format: "TRAIL t=%.0f L+%.1f km=%.1f x=%.0f z=%.0f v=%.1f battery=%.0f air=%.1f objective=%@ hearing=%@ bearings=%d prompt=%@ pilot=%@",
                             time, phase.hours, phase.route.storyKm(at: SIMD2(rover.position.x, rover.position.z)),
                             rover.position.x, rover.position.z, rover.speed, phase.progress.supplies.battery,
                             phase.progress.supplies.airHours, phase.objectives.first { $0.state == .active }?.id ?? "-",
                             phase.hearing?.rawValue ?? "-", phase.progress.bearings.count, phase.prompt ?? "-", pilot.debug))
            }
        }
        print(String(format: "TRAIL done t=%.0f L+%.1f battery=%.0f air=%.1f clues=%@ crust=%d recoveries=%d", time, phase.hours,
                     phase.progress.supplies.battery, phase.progress.supplies.airHours, clues.joined(separator: ","), crust, recoveries))
        XCTAssertNil(phase.failure)
        XCTAssertTrue(phase.completed, "stuck at \(phase.objectives.filter { $0.state == .active }.map(\.id))")
        XCTAssertEqual(clues, ["depotTwo", "depotOne", "stakes", "petrel", "shelter", "kettle", "cablePlate"])
        XCTAssertEqual(phase.progress.notes.count, 5)
        XCTAssertEqual(phase.progress.tanks, 84)
        XCTAssertTrue(phase.progress.passesHeard.isSuperset(of: Set(22...29)))
        // Through the gap in contact, with air to spare and the battery never flat
        XCTAssertGreaterThan(phase.hours, 34)
        XCTAssertLessThan(phase.hours, 66)
        XCTAssertGreaterThan(phase.progress.supplies.airHours, 30)
        XCTAssertGreaterThan(phase.progress.supplies.battery, TrailSupplies.reserve, "the autopilot reaches the rim without limping")
        XCTAssertEqual(crust, 0, "the autopilot eases past the hollows")
    }
}
