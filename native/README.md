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
| `QuietMoonVision` | visionOS engine: a Compositor Services immersive space that renders the Moon per eye with head tracking and drives all three modes (Fly the Lander, Explore, Drive the Rover) from a game controller or the player's hands, plus offscreen Moon previews for the menu. |
| `Vision/` | The Vision Pro app (XcodeGen project): main menu window, settings, controls, pause and intro panels. |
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
| `-fake-hands` | scripted hands play the pinch gestures (the simulator has no hand tracking) |
| `-no-audio` | accepted for scripts; the app plays no audio yet |

### Hand controls

On the headset the game can be played with bare hands (ARKit hand tracking;
the app asks for permission the first time). A pinch that is held grabs a
control, letting go releases it, and small glowing guides by the hands show
what is held. Hands and a game controller add up; the hands stand down for
three seconds after the controller is touched.

| Mode | Gesture | Effect |
| --- | --- | --- |
| Lander | pinch once | begin the descent, next mission |
| | right hand: pinch, hold and tilt (or move, a setting) | tilt the lander; twist to yaw; let go to level |
| | left hand: pinch, hold and raise or lower | throttle lever (25 cm from idle to full) |
| | left hand: pinch once | hover hold |
| Explore | right hand: pinch, hold and push | fly that way, further is faster, a long push boosts |
| | left hand: pinch, hold and move sideways | turn |
| Rover | both hands: pinch, hold and turn like a wheel | steer |
| | both hands: push away or pull back | drive, brake and reverse |
| | one hand: pinch, hold and move | joystick |
| | left hand: pinch once | driver's seat or chase view |
| All | pinch twice quickly | pause |

Settings has a Hands section (on/off, tilt or move steering, swap hands).
With hand controls off, or where hands are not tracked, a single pinch in the
space pauses as before.

The gesture logic is platform-free (`QuietMoonCore/Hands`) and covered by
`HandControlsTests`; `QuietMoonVision/VisionHandInput.swift` feeds it from
ARKit. The simulator has no hand tracking, so `-fake-hands` runs scripted
hands through the same code, for example
`-mode lander -no-tips -fake-hands`.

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
