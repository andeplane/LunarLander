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

## Photo mode

Press **P** while playing (lander, Explore or rover), or choose **Photo mode** on the
pause screen. The game freezes (physics, mission clock, scoring, tips and sound), the
HUD disappears and a free camera starts from the view you had. **Esc** or **P** leaves
it and puts the sun, the camera and the game back exactly as they were; entered from
the pause screen, it returns to the pause screen.

| Key | Action |
| --- | --- |
| W / S | Move along the lens (forward / back, pitch included) |
| A / D | Move left / right, level |
| Q / E | Straight down / up |
| Shift, Option | Fast (6×), slow (0.15×) |
| Drag | Look around (the pointer stays free for the panel) |
| Scroll | Move speed, 0.25 to 400 m/s (starts at 4 m/s) |
| H | Hide or show the panel, for a completely clean view |
| Return | Save photo |
| Esc / P | Leave photo mode |

The panel has sliders for the sun's height (10° below the horizon to overhead) and
direction, the field of view (10° to 120°, with the matching full-frame focal length)
and camera roll (snaps to level), plus **Save photo**, **Hide panel** and **Done**. Sun
changes last only while photo mode is up. The camera stays at least 0.2 m above the
ground and the terrain keeps streaming around it. Leaving the lander cockpit shows the
ship from outside, and leaving the rover's driver's seat puts the crew back on the
rover, so you can photograph your own vehicle. The landing-pad ring and beacon are
hidden in photo mode.

**Save photo** renders the view without any UI at the window's full drawable resolution
and writes `~/Pictures/Quiet Moon/Quiet Moon YYYY-MM-DD at HH.MM.SS.png`.

Headless check (no window, nothing written to `~/Pictures`):

```bash
swift run -c release QuietMoonMac --offscreen 1920x1200 --no-audio --autoplay \
  --snapshot 8,11,14 --snapshot-dir .build/shots --quit-after 15 \
  --photo "9,5,-1,-15,0,0,7,aim=1,az=200,fov=45,save=10,exit=12" --photo-dir .build/shots
```

`--photo` is `T,dx,dy,dz,yawDeg,pitchDeg,sunDeg[,key=value...]`: enter at run time T, move
the camera from the starting view (x right, y up, z back), turn it and set the sun. Keys:
`fov`, `roll`, `az`, `aim=1` (look at the starting place), `save=T`, `ui=T` (writes
`photo-ui.png`, the panel drawn over the view), `exit=T`. The run prints `PHOTO enter` and
`PHOTO exit` lines with the lander and rover state, and `PHOTO start` and `PHOTO restored`
lines with the camera and sun before and after.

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
