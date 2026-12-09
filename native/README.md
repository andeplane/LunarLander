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

Unattended checks (no window, no sound): add `--offscreen WxH --snapshot T1,T2
--quit-after S`. Snapshots in this mode include the instruments. `--warp N`
requests a time warp, `--camera map@T` opens the orbit map at run time T
(`map-lm@T` also zooms in on the module), and the log prints an `ORBIT t=…
alt=… status=…` line every two seconds.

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
