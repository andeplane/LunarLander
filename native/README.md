# Quiet Moon — native (Swift + Metal)

The native Apple-silicon port of the web game, starting with macOS and heading
for Apple Vision Pro. The plan, architecture and milestones are in the
[port plan](https://claude.ai/artifact/EgPQ4cVVm8dJQB6AVfZs1c).

## Layout

| Target | What it is |
| --- | --- |
| `QuietMoonCore` | Platform-free game logic ported line by line from `src/`: Alea PRNG and simplex noise (bit-identical to the npm packages), terrain relief, craters, chunk meshes, height sampler, LOD selection, the lander flight model (attitude controller, engine, rigid body), missions, pad search and scoring. |
| `QuietMoonRender` | Metal renderer: chunk streaming on background threads, camera-relative rendering with planetary curvature, regolith (Lommel-Seeliger) lighting, the surface map clipmap (below), sky with Milky Way, sun and Earth, 4× MSAA HDR and ACES tone mapping. On HDR displays (XDR) the Mac app presents in EDR: the tone curve keeps the SDR look up to its knee and lets highlights run up to the display's headroom. A render scale below 100% is brought back to full size with MetalFX spatial upscaling. The scene pass renders into any target so the visionOS host can reuse it per eye. |
| `QuietMoonMac` | macOS app: SwiftUI window, Metal view, keyboard input, HUD and mission screens. |
| `QuietMoonCoreTests` | Golden tests against values generated from the TypeScript engine, plus physics sanity tests. |

## Build and run (macOS 14+, Xcode 16+)

```bash
cd native
swift run -c release QuietMoonMac            # play
swift run -c release QuietMoonMac --autoplay  # watch the autopilot fly mission 1
swift run -c release QuietMoonMac --benchmark 20   # prints average fps and quits
swift run -c release QuietMoonMac --offscreen 2880x1800 --hdr 4 --snapshot 12 --quit-after 13   # headless HDR still (.png, _range.png, .heic)
swift test                                    # golden + physics tests
```

Or open `native/Package.swift` in Xcode and run the `QuietMoonMac` scheme.

Controls: W/S/A/D tilt (release to auto-level), Q/E or ←/→ yaw, ↑/↓ throttle
(tap = 5 %, hold to slew), Space full thrust, X cut, H hover hold, C camera
(cockpit, belly, chase; drag and scroll in chase), R restart, Return to launch
or continue.

## Keeping the two engines in step

The TypeScript in `src/` stays the reference. After changing terrain, crater,
mission or flight-model code there, regenerate the fixtures and run the Swift
tests:

```bash
npx tsx native/scripts/golden.ts   # from the repository root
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

Only the freshest craters are bright: about 3.5% of them show any ejecta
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

## Milestone 1 scope

Done: streamed cratered terrain matching the web seed, core moon lighting with
curvature, sky, the Fly the Lander mode (missions, pad search, flight model,
grading, scoring, cockpit/belly/chase cameras, HUD).

Not yet (milestone 2): regolith detail textures and pebbles, rocks and
boulders, cascaded sun shadows, bloom, edge stitching between LODs, far
terrain, the Apollo LM model, audio, high scores, menus and the other modes.
