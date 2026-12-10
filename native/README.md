# Quiet Moon — native (Swift + Metal)

The native Apple-silicon port of the web game: a Mac app, with a first Apple
Vision Pro host beside it. The plan, architecture and milestones are in the
[port plan](https://claude.ai/artifact/EgPQ4cVVm8dJQB6AVfZs1c). The web game in
`src/` stays the reference; [`docs/web-parity.md`](docs/web-parity.md) lists,
feature by feature and key by key, where the Mac app matches it, differs on
purpose or still lacks something.

## What the Mac app has

- **Main menu** over a slow flight across the Moon from night into day: Play,
  Settings, Quit, then a mode page whose cards show their mode in the
  background when hovered or highlighted. The mouse, the arrow keys with
  Return, or the number keys choose.
- **The Long Quiet**: a story campaign in four phases (orbital descent and a
  hand landing, the trail by buggy, the Well, getting home), with checkpoints
  and a save between launches.
- **Explore**: free flight over the endless surface. It starts near the ground
  beside the landing site and remembers where you were for the rest of the run.
- **Fly the Lander**: a mission picker, missions with a pad search, the web
  game's flight model, grading, score and stars, a cockpit, belly and chase
  camera, a briefing and a debrief with buttons, and the web game's instruments
  (below). The best score and stars of every mission are saved, and landing a
  mission unlocks the next.
- **Orbital descent**: from an 18 km parking orbit down to the surface, the
  port of the web game's `orbit.html` (below).
- **Drive the Rover**: the Apollo LRV with the web game's vehicle model, solid
  boulders, tyre tracks and thrown dust, a chase camera and a driver's seat
  with a live, faintly backlit instrument panel, and a driving HUD (below). It
  is parked where you last were: under the Explore camera, beside the landed
  lander, or else by the landing site.
- **Pause** (Esc, or the window losing focus): Continue, Controls, Photo mode,
  Settings, Main menu, and Restart from checkpoint in the campaign. The
  simulation, the sound and the tips stop.
- **Photo mode** in every mode but Orbital descent (below).
- **Settings**, saved between launches: boulders, pebbles, render scale,
  MetalFX upscaling, HDR and its brightness, eye adaptation, sun height, frame
  rate counter, mute, mouse sensitivity, inverted look, cockpit mouse look,
  tips.
- **Sound**: the lander's engine, thrusters, touchdown and crash, synthesised
  as in the web game. There is no music, and the rover is silent.
- **Controls panel** (`?`) in every mode, and three first-run tips per mode.
- The world: streamed cratered terrain matching the web seed out to the
  horizon, regolith detail maps, boulders and pebbles, cascaded sun shadows,
  the sky with the Milky Way, Sun and Earth, bloom and ACES tone mapping, the
  Apollo LM and LRV models.

Not in the Mac app: Lunar Treasure Hunt. The parity list has the smaller gaps.

## Layout

| Target | What it is |
| --- | --- |
| `QuietMoonCore` | Platform-free game logic ported line by line from `src/`: Alea PRNG and simplex noise (bit-identical to the npm packages), terrain relief, craters, chunk meshes, far terrain, height sampler, LOD selection, rock and pebble placement, the lander flight model (attitude controller, engine, rigid body), missions, pad search, scoring and saved best scores, the autopilot, the rover body, the lander sound synthesiser, the orbital descent (`Orbit/`) and The Long Quiet campaign. Also the small rules of the Mac front end that are worth testing: photo camera, menu highlight, tips, where Explore and the rover start, focus-loss pause, scroll routing. |
| `QuietMoonRender` | Metal renderer: chunk streaming on background threads, camera-relative rendering with planetary curvature, regolith (Lommel-Seeliger) lighting, the surface map clipmap (below), sky with Milky Way, sun and Earth, 4× MSAA HDR and ACES tone mapping. On HDR displays (XDR) the Mac app presents in EDR: the tone curve keeps the SDR look up to its knee and lets highlights run up to the display's headroom. A render scale below 100% is brought back to full size with MetalFX spatial upscaling. The scene pass renders into any target so the visionOS host can reuse it per eye. Stones are grounded by contact shading (`ContactShading.swift`): a contact shadow map with millimetre texels near the camera, sized by the eye's height above the ground, and dust banked against the feet of rocks and pebbles (`--no-contact` renders without it). |
| `QuietMoonAssets` | Baked textures, meshes and maps shared by every host (`scripts/bake-*.ts` make them from the web code). |
| `QuietMoonMac` | macOS app: SwiftUI window, Metal view, keyboard and mouse input, menus, settings, HUD and mission screens, photo mode, audio output. |
| `QuietMoonVision` | visionOS engine: a Compositor Services immersive space that renders the Moon per eye with head tracking and drives all three modes (Fly the Lander, Explore, Drive the Rover) from a game controller, plus offscreen Moon previews for the menu. |
| `Vision/` | The Vision Pro app (XcodeGen project): main menu window, settings, controls, pause and intro panels. |
| `QuietMoonCoreTests` | Golden tests against values generated from the TypeScript engine, physics and rover tests, and tests of the front-end rules above. |

## Build and run (macOS 14+, Xcode 16+)

```bash
cd native
swift run -c release QuietMoonMac            # play: opens on the main menu
swift run -c release QuietMoonMac --explore  # straight into Explore
swift run -c release QuietMoonMac --drive    # straight into the rover
swift run -c release QuietMoonMac --autoplay # watch the autopilot fly mission 1
swift run -c release QuietMoonMac --benchmark 20   # prints average fps and quits
swift run -c release QuietMoonMac --offscreen 2880x1800 --hdr 4 --snapshot 12 --quit-after 13   # headless HDR still (.png, _range.png, .heic)
swift test                                    # golden, physics and front-end tests
```

Or open `native/Package.swift` in Xcode and run the `QuietMoonMac` scheme.

## Controls

Press `?` while playing for the keys of the mode you are in, and `P` for photo mode.

**Menus and pause.** Mouse, or ↑/↓ (or Tab) to move the highlight and Return to
choose. Return or Space on the main menu is Play; on the mode page 1 to 5 pick
Explore, Fly the Lander, Orbital descent, Drive the Rover or The Long Quiet;
Esc goes back. Esc while playing pauses, and so does the window losing focus.

**Explore.** Click to capture the mouse and look around; the arrow keys turn
and tilt the head too. W/S fly forward and back along the heading, A/D strafe,
E/Q climb and descend, Shift is a ×3 boost, scroll changes the speed (1 to
1000 m/s). Esc releases the mouse and pauses.

**Fly the Lander.** On the mission picker, click a card or move with the arrow
keys and press Return (Esc goes back to the menu). On the briefing, ←/→ change
the mission and LAUNCH, Return or Space start the descent. In flight: W/S/A/D
tilt (release to auto-level), Q/E or ←/→ yaw, ↑/↓ throttle (tap = 5 %, hold to
slew), Space full thrust, X cut, H hover hold, V (held) glance down at the
instruments, C camera (cockpit, belly, chase; drag and scroll in chase; only
while flying, and every mission starts in the cockpit), R restart, M mute. The
debrief offers Retry (R), Next Mission (Return, after a landing) and Missions.

**Drive the Rover.** W/S or ↑/↓ drive and reverse, A/D or ←/→ steer, Space
brake, C driver's seat or chase camera, drag to swing the chase camera round,
move the mouse to look around from the seat, R puts the rover back on its
wheels.

**Orbital descent.** See its section below.

## Lander instruments

The corner readouts give altitude, vertical and horizontal speed, tilt, pad
distance and bearing, fuel with the seconds of burn left at the current
throttle (amber at 25 %, red at 10 %), and the throttle bar with its hover
tick. On the left are a drift scope (the dot is your drift relative to the
nose, 3 m/s full scale, with a ring at the 1.5 m/s landing limit) and an
attitude ball with the pitch and roll angles under it. The ball's horizon moves
like the real one in the window, which is the opposite of the web game's.

A ◇ with the distance sits over the landing pad when it is on screen, and an
arrow at the edge points to it when it is not. An amber ring on the ground
marks where you will touch down while you sink faster than 0.5 m/s. Below 15 m
a VSPD / DRIFT / TILT strip lights each pip that is inside the limits for a
good landing, and SLOPE blinks over ground steeper than 12°. "ASSIST ×0.8"
shows once hover hold has been used in a mission.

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
rover, so you can photograph your own vehicle. The landing-pad ring, its beacon and the
impact ring are hidden in photo mode.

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
  changes. The needle, dial marks and counter digits carry a faint backlight
  (a mask in the panel texture's alpha, added as emission by the rover shader),
  so they stay readable when the dash is in shadow.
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
#   (add --rover-bearing 250 for the dash in shadow, 70 for the dash in the sun)
# The panel artwork and the HUD (headless runs draw only the scene) as PNGs:
#   --drive --rover-panel panel.png --rover-hud hud.png
```
## Dust and tracks

`SurfaceEffects` (in `QuietMoonRender`) draws what the vehicles do to the
regolith, from the lander and rover poses the host already puts in the scene:

- Below about 30 m the descent engine scours a ring of ground under it. The
  dust leaves as a low, fast, radial sheet of streaks (the terrain under the
  lander drawn again with `blast_fragment`) plus ballistic grains, and the
  swept ground stays paler after shutdown. The exhaust itself is a port of
  `src/orbit/DescentPlume.ts`.
- Footpads kick up a puff on touchdown.
- The rover leaves chevron tyre tracks (ribbons laid on the displayed mesh)
  and throws rooster tails that fall back on parabolas: there is no air, so
  nothing billows or hangs.

The logic that does not need Metal (`Effects/Dust.swift`,
`Effects/WheelTracks.swift`) lives in `QuietMoonCore` and is unit tested.
`--no-effects` turns it all off for before/after renders.

## Vision Pro app

```bash
cd native/Vision
xcodegen generate
xcodebuild -project QuietMoonVision.xcodeproj -scheme QuietMoonVisionApp \
  -destination 'platform=visionOS Simulator,name=<your simulator>' build
```

Use the `QuietMoonVisionApp` scheme: the SwiftPM library product is also
called `QuietMoonVision`, so that scheme name is ambiguous. After changing the
Swift package, do a clean build.

The app opens on a glass main menu with a card per mode. Looking at a card
lights it up and fades the window background to that mode's Moon preview
(rendered offscreen by the real engine and cached). The bottom ornament has
Controls (the controller mapping for each mode) and Settings (boulders,
pebbles, sun height, turning, rover view, flight speed, invert tilt, tips),
saved under the same `quietmoon.settings` key as the Mac app. Choosing a mode
opens the full immersive space and closes the menu; a pinch or the
controller's Menu button opens the pause panel (Resume, Restart, Change mode,
Settings, Controls, Leave the Moon).

Launch arguments for headless runs and screenshots:

| Argument | Effect |
| --- | --- |
| `-menu-hover lander\|explore\|rover` | draw that card highlighted and show its preview |
| `-menu-settings`, `-menu-controls [mode]` | open the Settings or Controls sheet |
| `-mode lander\|explore\|rover` | start straight in that mode, immersed |
| `-immerse` | start immersed right away (Fly the Lander unless `-mode` says otherwise) |
| `-autoplay` | autopilot, cruise or slalom, so the mode moves without a controller |
| `-pause [seconds]` | open the pause panel after the given delay (default 8) |
| `-tips`, `-no-tips` | force the intro panel on or off |
| `-fresh-previews` | re-render the menu previews instead of using the cache |
| `-no-audio` | accepted for scripts; the app plays no audio yet |

## Orbital descent

The port of the web game's `orbit.html`: start in an 18 km parking orbit,
brake, and fly the lunar module down to the surface. Choose it on the mode
menu (key 3) or start it directly:

```bash
swift run -c release QuietMoonMac --orbit              # fly it yourself
swift run -c release QuietMoonMac --orbit --autoplay   # the guided descent flies it down
```

Controls (the same keys as the web): W/S pitch, A/D yaw, Q/E roll, T attitude
hold (on by default: release a key and the RCS stops the turn), Z brake spin,
↑/↓ throttle in 5 % steps, F full thrust, X cut, 1 to 9 time warp (1× to 256×,
limited near terrain), M or C flight camera or orbit map, drag to orbit the
camera and scroll to zoom, H hide the instruments, ? controls, R restart from
orbit, Esc pause.

What the Mac version adds over the web view, with the same flight model and
controls: the module casts its own shadow (a shadow map from the sun, used both
for the shadow the module throws on itself and for a module-shaped shadow on
the ground that softens with height), gold and black thermal blankets with a
crinkled-foil finish that pick up the sunlit ground, a bright core in the
descent plume, sun glare with a corona and short streaks, a Milky Way that
stays visible beside the sunlit Moon, baked regolith relief under the module
below a few hundred metres, and near touchdown a warm engine glow and dust
streaks on the ground.

Unattended checks (no window, no sound): add `--offscreen WxH --snapshot T1,T2
--quit-after S --no-audio`. Snapshots in this mode include the instruments (or
the mode cards with `--menu orbit@0`). The log prints an `ORBIT t=… alt=…
status=…` line every two seconds. Scripting flags:

| Flag | What it does |
| --- | --- |
| `--warp N` | Requests a time warp. |
| `--camera map@T` | Opens the orbit map at run time T; `map-lm@T` also zooms in on the module. |
| `--camera flight:yaw,pitch[,range]@T` | Sets the flight camera pose (radians, metres). `map:yaw,pitch[,range]@T` does the same for the map. |
| `--orbit-skip S[@R]` | With `--autoplay`: flies the guided descent to mission time S before the first frame, then runs at R times real time (default 1). Makes late-descent snapshots repeatable whatever the frame rate. Guided timeline: 438 s pitch-over (RCS), 502 s about 22 m up, 508 s about 4 m, 510 s touchdown. |

The look is set by the tunables at the top of
`Sources/QuietMoonRender/Orbit/OrbitRenderer.swift` (sun, earthshine, regolith
response, plume and RCS gains, engine glow, dust, foil crinkle) and
`Renderer.orbitExposure`.

## Command-line flags and headless checks

The header of [`Sources/QuietMoonMac/App.swift`](Sources/QuietMoonMac/App.swift)
lists every flag. `--offscreen` renders without a window (it works with the
screen locked), is silent, and neither reads nor writes your saved settings,
tips-seen counts, mute or scores: every headless run starts from the defaults.

```bash
# The 3D scene only: qm_006.png
swift run -c release QuietMoonMac --offscreen 1920x1200 --no-audio --explore \
  --snapshot 6 --snapshot-dir .build/shots --quit-after 7

# The menus, panels and HUD drawn over the scene, driven by key presses: ui_006.png
swift run -c release QuietMoonMac --offscreen 1920x1200 --no-audio --menu \
  --keys "2:down,3:down" --ui-shot 6 --snapshot-dir .build/shots --quit-after 7
```

`--snapshot` writes the Metal scene; `--ui-shot` adds the SwiftUI layers (HUD,
lander screens, controls panel, tips, menus, pause, photo panel) as the window
would show them, and `--hud-snapshot` draws the HUD, lander screens and menus
into the `--snapshot` PNGs themselves.
`--keys` is `T:key,...` on the run clock: `2:return`, `5:w~3` (hold W for 3 s),
`8:blur` (the window losing focus), `9:scroll=-40`. A `--keys` run prints a `UI`
line whenever the screen, highlight, panels or tip change.

Lander helpers for such shots: `--missions` (open the mission picker),
`--controls` (open the `?` panel), `--demo-scores 0:1240:3,1:980:2` (best
scores for this run only), `--stage drop|final|hold|turned|slope` (put the
lander in a state worth a picture) and `--snapshot-agl 12,4` (a snapshot when
the lander first sinks below each height):

```bash
swift run -c release QuietMoonMac --offscreen 1920x1200 --no-audio --hud-snapshot \
  --stage slope --snapshot 11 --snapshot-dir .build/shots --quit-after 13
```

## Keeping the two engines in step

The TypeScript in `src/` stays the reference. After changing terrain, crater,
mission or flight-model code there, regenerate the fixtures and run the Swift
tests:

```bash
npx tsx native/scripts/golden.ts   # from the repository root
cd native && swift test
```

The orbital descent has its own fixture, `Fixtures/orbit-golden.json`
(gravity, the craft, engine and RCS, the flight step, guided descents and the
predicted path), written from `src/orbit/`. After changing anything there,
regenerate it and run the Swift tests:

```bash
npx vitest run --config native/scripts/golden-orbit.config.ts   # from the repository root
cd native && swift test
```

## Surface map (native only)

Beyond about a kilometre the terrain triangles are metres wide (50 m on the far
grid), so vertex normals alone leave the ground soft and every crater smaller
than a triangle disappears. The surface map fixes that per pixel. It is a
clipmap of five 2048² textures centred on the camera, at 2, 4, 8, 16 and 32 m
per texel (the last one reaches 32 km), generated on background threads by
`QuietMoonCore/SurfaceMap.swift` from the same height function and crater
population as the meshes, and re-centred as the camera travels. Each texel
holds:

- the terrain slope, used as the lighting normal wherever the mesh is coarser
  than the map, and
- albedo: bright ejecta blankets and rays around young craters, broad darker
  patches, brighter highland on the massifs and darker floors in large old
  craters. The shader adds a little darkening on steep slopes.

Only the freshest craters are bright: about 4% of small craters show any ejecta
(large ones keep theirs a little longer), each with a striated collar that is
brightest at the rim, a darker floor, and for most a spray of thin, clustered
rays. A level draws ejecta only on craters it also shapes, so there is always
a crater under a bright patch.

`--no-surface-map` renders the terrain without it, and `--surface-tune K=V,...`
overrides its settings for one run (see the option list at the top of
`Sources/QuietMoonMac/App.swift`). A level takes a few core-seconds to
generate, at low priority; headless screenshot runs can pass `--settle` so each
snapshot waits until the terrain and the map have finished loading. The look is set by `SurfaceVariety` (what is
baked) and the strengths on `SurfaceClipmap` (how the shader applies it).

## Not yet

Lunar Treasure Hunt, the ground-texture and rock-bump quality settings, the
lander hitting boulders, the "×n" label on the pad beacon, keyboard navigation
inside Settings, and Explore's bouncing ball.
[`docs/web-parity.md`](docs/web-parity.md) is the full list with the status of
each.
