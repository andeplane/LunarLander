// Rover polish that sits beside GameController's rover functions: the ground
// with solid boulders, parking and recovery that avoid them, the instrument
// panel reading, and the headless drive-at-a-rock script.

import CoreGraphics
import Foundation
import ImageIO
import QuietMoonCore
import QuietMoonRender
import simd

/// --drive-at-rock [MIN-MAX][@OFFSET]: which boulder to drive at, and how far to the side of
/// its centre the rover's centre line passes (0.915 puts it in front of the right wheels).
struct RockAim {
    var diameters: ClosedRange<Double> = 1.2...3
    var offset = 0.0

    init(_ text: String?) {
        guard let text else { return }
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        let sizes = (parts.first ?? "").split(separator: "-").compactMap { Double($0) }
        if sizes.count == 2, sizes[0] <= sizes[1] { diameters = sizes[0]...sizes[1] }
        if parts.count > 1, let value = Double(parts[1]) { offset = value }
    }
}

final class RoverSupport {
    /// The terrain plus the boulders the renderer draws near the rover.
    let ground: RoverRockGround
    private let renderer: Renderer
    private let options: LaunchOptions

    /// Where the rover was last parked; recovery falls back to it (RoverMode.spawn).
    private(set) var spawn: SIMD3<Double>?
    /// True from the moment a rover is created until the ground under it has streamed in
    /// and it has been parked on it (the web's "Preparing rover…").
    private(set) var preparing = false
    var status: String { preparing ? "Preparing rover…" : "" }

    init(sampler: TerrainHeightSampler, renderer: Renderer, options: LaunchOptions) {
        self.renderer = renderer
        self.options = options
        ground = RoverRockGround(base: TerrainRoverGround(sampler: sampler), source: renderer)
        if let path = options.roverPanelPath { Self.writePanel(to: path) }
    }

    // MARK: Parking and recovery

    /// Flattest nearby patch under all four wheels that no boulder stands on (RoverMode.findParking).
    func findParking(_ x: Double, _ z: Double) -> SIMD3<Double>? {
        ground.update(x: x, z: z)
        return RoverParking.find(x: x, z: z, on: ground)
    }

    /// A new rover stands at `spot`, chosen before the rocks there were known.
    func placed(at spot: SIMD3<Double>) {
        spawn = spot
        preparing = true
        target = nil
    }

    /// Holds a new rover until the terrain under it is loaded, then parks it clear of the
    /// boulders that came with it. True while still waiting.
    func prepare(_ rover: RoverBody) -> Bool {
        guard preparing else { return false }
        let p = spawn ?? rover.position
        guard renderer.terrain.isReady(at: p.x, p.z) else { return true }
        preparing = false
        if let spot = findParking(p.x, p.z) {
            rover.reset(spawn: spot, yaw: -rover.bearing)
            spawn = spot
        }
        return false
    }

    /// Back on its wheels near where it is, or failing that where it was last parked (RoverMode.recover).
    func recover(_ rover: RoverBody) -> Bool {
        let p = rover.position
        guard let spot = findParking(p.x, p.z) ?? spawn.flatMap({ findParking($0.x, $0.z) }) else { return false }
        rover.reset(spawn: spot, yaw: -rover.bearing)
        spawn = spot
        return true
    }

    // MARK: Instrument panel

    private var panelShown = RoverPanelReading.zero
    private var panelAt = -Double.infinity

    /// The panel follows the drive ten times a second, like the web's HUD tick.
    func panelReading(_ rover: RoverBody) -> RoverPanelReading {
        let now = rover.elapsed
        if now - panelAt >= 0.1 || now < panelAt {
            panelAt = now
            panelShown = RoverPanelReading(speed: rover.speed, bearingDegrees: rover.bearing * 180 / .pi, trip: rover.distance)
        }
        return panelShown
    }

    /// --rover-panel PATH: the panel as it reads 9.4 km/h, 047°, 123 m, for a look at the artwork.
    private static func writePanel(to path: String) {
        let reading = RoverPanelReading(speed: 9.4 / 3.6, bearingDegrees: 47, trip: 123)
        guard let image = RoverPanelArt.image(reading),
              let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        if CGImageDestinationFinalize(dest) { print("ROVER-PANEL \(path)") }
    }

    // MARK: --drive-at-rock (headless proof that boulders are solid)

    struct Controls {
        var throttle = 0.0
        var steer = 0.0
        var brake = false
    }

    private var target: (rock: RoverRockPlacement, aim: SIMD2<Double>)?
    private var searched = false
    private var lastReport = -Double.infinity

    /// Re-parks the rover a few metres short of the nearest boulder of the wanted size and
    /// drives it straight at it. Nil without the flag.
    func script(_ rover: RoverBody, time: Double) -> Controls? {
        guard let aim = options.driveAtRock else { return nil }
        guard !preparing, time > 3 else { return Controls(brake: true) }
        if target == nil && !searched {
            searched = true
            takeAim(rover, aim)
        }
        guard let target else { return Controls(brake: true) }
        let here = SIMD2(rover.position.x, rover.position.z)
        let to = simd_normalize(target.aim - here)
        let f = rover.forward
        let left = SIMD2(f.z, -f.x)
        if time - lastReport >= 0.5 {
            lastReport = time
            let rock = SIMD2(target.rock.origin.x, target.rock.origin.z)
            print(String(format: "ROVER-ROCK t=%.1f centre_distance=%.2f rock_radius=%.2f speed=%.2f wheels=%d contact=%d",
                         time, simd_distance(here, rock), target.rock.diameter / 2, rover.speed, rover.grounded, rover.chassisContact ? 1 : 0))
            fflush(stdout)
        }
        return Controls(throttle: 1, steer: min(max(3 * simd_dot(to, left), -1), 1))
    }

    private func takeAim(_ rover: RoverBody, _ aim: RockAim) {
        let p = rover.position
        let here = SIMD2(p.x, p.z)
        let rocks = renderer.rockPlacements(x: p.x, z: p.z, reach: 150)
            .filter { aim.diameters.contains($0.diameter) }
            .sorted { simd_distance(SIMD2($0.origin.x, $0.origin.z), here) < simd_distance(SIMD2($1.origin.x, $1.origin.z), here) }
        let runUp = 9.0
        for rock in rocks {
            let c = SIMD2(rock.origin.x, rock.origin.z)
            for k in 0..<12 {
                // The rover starts at c + back * runUp (+ the sideways offset) and drives along -back
                let a = Double(k) * .pi / 6
                let back = SIMD2(sin(a), cos(a))
                let side = SIMD2(back.y, -back.x) * aim.offset
                let start = c + back * (rock.diameter / 2 + runUp) + side
                ground.update(x: start.x, z: start.y)
                guard let site = RoverParking.site(x: start.x, z: start.y, on: ground), site.roughness < 0.2 else { continue }
                // Nothing else in the lane, and no steep ground on the way
                var clear = true
                var s = 0.0
                while s < runUp && clear {
                    for lateral in [-0.915, 0, 0.915] {
                        let q = start - back * s + SIMD2(back.y, -back.x) * lateral
                        if simd_distance(q, c) < rock.diameter / 2 + 0.6 { continue }
                        if ground.surfaceHeight(q.x, q.y) - ground.height(q.x, q.y) > 0.08 { clear = false }
                    }
                    s += 0.3
                }
                guard clear, abs(ground.height(c.x, c.y) - ground.height(start.x, start.y)) < 1 else { continue }
                rover.reset(spawn: SIMD3(start.x, site.y, start.y), yaw: atan2(back.x, back.y))
                spawn = rover.position
                target = (rock, c + side - back * 40)
                print(String(format: "ROVER-ROCK target at %.1f,%.1f diameter=%.2f shape=%d; rover starts %.1f m back at %.1f,%.1f",
                             c.x, c.y, rock.diameter, rock.shape, runUp, start.x, start.y))
                fflush(stdout)
                return
            }
        }
        print("ROVER-ROCK no boulder of \(aim.diameters.lowerBound)-\(aim.diameters.upperBound) m with a clear run-up within 150 m")
        fflush(stdout)
    }
}
