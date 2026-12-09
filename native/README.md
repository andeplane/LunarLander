# Quiet Moon — native (Swift + Metal)

The native Apple-silicon port of the web game, starting with macOS and heading
for Apple Vision Pro. The plan, architecture and milestones are in the
[port plan](https://claude.ai/artifact/EgPQ4cVVm8dJQB6AVfZs1c).

## Layout

| Target | What it is |
| --- | --- |
| `QuietMoonCore` | Platform-free game logic ported line by line from `src/`: Alea PRNG and simplex noise (bit-identical to the npm packages), terrain relief, craters, chunk meshes, height sampler, LOD selection, the lander flight model (attitude controller, engine, rigid body), missions, pad search and scoring. |
| `QuietMoonRender` | Metal renderer: chunk streaming on background threads, camera-relative rendering with planetary curvature, regolith (Lommel-Seeliger) lighting, sky with Milky Way, sun and Earth, 4× MSAA HDR and ACES tone mapping. The scene pass renders into any target so the visionOS host can reuse it per eye. |
| `QuietMoonMac` | macOS app: SwiftUI window, Metal view, keyboard input, HUD and mission screens. |
| `QuietMoonCoreTests` | Golden tests against values generated from the TypeScript engine, plus physics sanity tests. |

## Build and run (macOS 14+, Xcode 16+)

```bash
cd native
swift run -c release QuietMoonMac            # play
swift run -c release QuietMoonMac --autoplay  # watch the autopilot fly mission 1
swift run -c release QuietMoonMac --benchmark 20   # prints average fps and quits
swift test                                    # golden + physics tests
```

Or open `native/Package.swift` in Xcode and run the `QuietMoonMac` scheme.

Controls: W/S/A/D tilt (release to auto-level), Q/E or ←/→ yaw, ↑/↓ throttle
(tap = 5 %, hold to slew), Space full thrust, X cut, H hover hold, C camera
(cockpit, belly, chase; drag and scroll in chase), R restart, Return to launch
or continue.

## Driving the rover

Pick Drive the Rover on the menu, or start with `--drive`. W/S (or ↑/↓) drive
and reverse, A/D (or ←/→) steer, Space brakes, C swaps the chase camera for
the driver's seat, R puts the rover back on its wheels, drag orbits the chase
camera and the mouse looks around from the seat.

- **Dynamics** (`QuietMoonCore/RoverBody.swift`): a hand port of the raycast
  vehicle the web game drives in Rapier, on the streamed terrain.
- **Solid boulders** (`QuietMoonCore/RoverRocks.swift`,
  `QuietMoonRender/RoverRockSource.swift`): every rock drawn within 18 m of the
  rover is solid, as on the web. Placements are read back from the chunk
  instance buffers the renderer draws from, and each rock is a convex shape
  fitted to its baked prototype mesh, so what stops the rover is what you see.
  The tyre rides over stones on its suspension, and tyre and chassis stop
  against boulders. Parking and R avoid boulders, and the chase camera's boom
  shortens at them. With rocks switched off in the settings nothing is solid.
- **Instrument panel** (`QuietMoonCore/RoverInstruments.swift`,
  `QuietMoonRender/RoverPanel.swift`): the velocity needle and the heading and
  distance counters in the cab follow the drive, repainted only when a reading
  changes.
- **HUD** (`QuietMoonMac/RoverHUD.swift`): speed, trip and heading, the keys,
  and "Preparing rover…" while the ground under a new rover streams in.

Headless checks (always with `--offscreen` and `--quit-after`):

```bash
# Park 9 m short of the nearest tall boulder (1.2-5 m across, at least 1.1 m high) and drive
# straight at it; prints ROVER-ROCK lines with the distance to the rock and the speed
swift run -c release QuietMoonMac --offscreen 1920x1200 --no-audio --drive-at-rock \
  --rover-orbit 250,14 --snapshot 20,25 --snapshot-dir .build/shots --quit-after 26
# A 0.4-0.7 m stone under the right wheels instead: --drive-at-rock 0.4-0.7@0.915
# The driver's seat with the panel reading the slalom: --drive --autoplay --camera cab@4
# The panel artwork and the HUD (headless runs draw only the scene) as PNGs:
#   --drive --rover-panel panel.png --rover-hud hud.png
```

## Keeping the two engines in step

The TypeScript in `src/` stays the reference. After changing terrain, crater,
mission or flight-model code there, regenerate the fixtures and run the Swift
tests:

```bash
npx tsx native/scripts/golden.ts   # from the repository root
cd native && swift test
```

## Milestone 1 scope

Done: streamed cratered terrain matching the web seed, core moon lighting with
curvature, sky, the Fly the Lander mode (missions, pad search, flight model,
grading, scoring, cockpit/belly/chase cameras, HUD).

Not yet (milestone 2): regolith detail textures and pebbles, rocks and
boulders, cascaded sun shadows, bloom, edge stitching between LODs, far
terrain, the Apollo LM model, audio, high scores, menus and the other modes.
