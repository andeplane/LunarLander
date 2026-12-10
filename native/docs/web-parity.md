# Web vs Mac: features and controls

What the web game (`src/`, the reference) offers a player, and where the native
Mac app (`native/Sources/QuietMoonMac`) stands on each point. Audited
2026-12-09 against main at `6b2bcec` by reading both code bases.

Keep this file honest: when a row changes in either code base, change the row.

Status values:

| Status | Meaning |
| --- | --- |
| Same | Mac matches the web behaviour |
| Mac extra | Mac has it, web does not |
| Differs, kept | Deliberate difference, noted so nobody "fixes" it |
| **Fix now** (P1/P2/P3) | Small gap, being closed in the PR that adds this file. P1 first |
| In progress | Another piece of work already under way covers it |
| Later | Real gap, bigger than a small fix |
| Not planned | Web-only by nature (touch, browser debug tools) |

## 1. Menu, pause and settings

| Feature | Web | Mac | Status |
| --- | --- | --- | --- |
| Title screen over the live 3D world | Slow yaw drift from a fixed spot | Night-to-day flight, mode cards show their mode on hover | Mac extra |
| Mode list | Explore, Fly the Lander, Orbital descent (separate page), Drive the Rover, Lunar Treasure Hunt | Explore, Fly the Lander, Orbital descent (disabled "coming soon"), Drive the Rover | See rows below |
| Orbital descent | `orbit.html` | Disabled card | In progress (orbit and landing work) |
| Lunar Treasure Hunt (base, EVA, digging, survey map, oxygen, story, saves) | Yes (`src/hunt/`) | Missing | Later (large; needs its own plan) |
| Menu shortcuts | Browser Tab/Enter focus only | Return/Space = Play, 1-3 pick a mode, Esc back | Mac extra |
| Arrow-key navigation of menu, pause and settings buttons | Browser focus (Tab, Enter) | ↑/↓ or Tab (Shift-Tab back) move a highlight and Return or Space activates it, on the main menu, the mode page (the backdrop shows the highlighted mode) and the pause screen; moving the mouse takes over again. Nothing is highlighted until a key moves it, so the shortcuts above work as before. Settings keeps the mouse and Esc | Done |
| Esc while playing opens Pause | Yes, in every phase | Yes (closes the controls panel first if open) | Same |
| Pause freezes simulation, silences audio, frees the mouse | Yes | Yes | Same |
| Pause buttons | Continue, Settings, Main menu | Continue, Controls, Photo mode, Settings, Main menu | Mac extra |
| Pause when the window loses focus | Explore only (pointer lock drops, which pauses) | The pause screen comes up while the lander is flying, in Explore and in the rover, and held keys are released. Menus, start panels, the briefing and debrief and photo mode stay as they are; autoplay, benchmark and headless runs never pause | Done |
| Settings tabs | General, Video, Audio | Video, Audio, Controls, General | Same |
| Setting: Cockpit mouse look (rover seat) | Yes, default on | Yes, default on | Same |
| Setting: Render scale 50/75/100% | Yes | Yes | Same |
| Setting: Mute sound | Yes | Yes | Same |
| Setting: Ground texture detail Low/Medium/High | Yes | No | Later (tie to the surface-detail work) |
| Setting: Rock bump strength Off/Subtle/Natural/Strong | Yes | No | Later (same) |
| Setting: Rover shadow quality | Yes | No (one 4096 shadow map for everything) | Differs, kept |
| Settings: Boulders, Pebbles, Sun height, Frame rate counter, Mouse sensitivity, Invert vertical look, Tips, Show tips again | No | Yes | Mac extra |
| Settings persist | `localStorage` | `UserDefaults` | Same |
| Loading screen with progress bar | Yes | "Starting…" then the menu; terrain streams in behind it | Differs, kept |

## 2. Explore (free flight)

| Feature | Web | Mac | Status |
| --- | --- | --- | --- |
| Intro panel every entry with the key list and START FLYING | Yes | Yes | Same |
| Click captures the mouse; look at 0.002 rad/px, pitch clamped just short of ±90° | Yes | Yes (× sensitivity, optional invert) | Same |
| Capture is dropped on Esc and on focus loss; Continue re-captures | Yes | Yes | Same |
| W/S forward/back along the heading (pitch does not tilt it), A/D strafe, E/Q up/down | Yes | Yes | Same |
| Shift ×3 | Yes | Yes | Same |
| Scroll changes speed | 1 to 1000 m/s | 1 to 1000 m/s | Done |
| Velocity easing (rate 5/s), diagonal normalised | Yes | Yes | Same |
| Descent slows near the ground, floor 0.5 m above terrain | Yes | Yes | Same |
| Arrow keys turn and tilt the head | No | Yes | Mac extra |
| Field of view 70° | Yes | Yes | Same |
| Position is remembered when you leave and come back | Yes (session) | Yes (app run): position, yaw, pitch and speed | Done |
| Where the first entry starts | At the menu camera, near the ground | 6 m above the ground, 32 m from the landing pad of the current mission, looking at it (at the lander instead, once it stands on the ground). The lander is drawn only when it is on the ground | Done |
| HUD | None ("Press Esc to pause" pill for 2.5 s on capture, ☰ Menu button when not captured) | ALT/SPD box, "? controls  Esc menu" hint | Mac extra |
| ALT/SPD box hidden behind the intro panel | n/a | Hidden while a start panel is up (the rover HUD too) | Done |
| Space shoots a bouncing red ball | Yes | No | Later (needs ball physics; low value) |
| First-run tips | No | Yes | Mac extra |
| Dead code: drag-look branch that a click-capture always pre-empts; `toggleExplore()` and the Tab key are never used; comments still say Tab switches modes | n/a | Removed; the comments are fixed. Tab is now a menu key (it moves the highlight) | Done |

## 3. Fly the Lander

### Flow and screens

| Feature | Web | Mac | Status |
| --- | --- | --- | --- |
| Mission picker: grid of cards with number, stars, best score, locks; at least 8 cards, 3 locked previews; "Menu" button | Yes | Yes, in the menu style: entering Fly the Lander opens it, a click or Return/Space on the highlighted card (arrow keys or the mouse move the highlight) opens that briefing, Esc or Menu goes back to the main menu; the newest open mission starts highlighted | Done |
| Unlock rule: highest landed mission + 1 | Yes | Yes | Same |
| Briefing: mission number, fuel, pad distance, multiplier, key list | Yes | Yes | Same |
| Briefing LAUNCH button (disabled with "Preparing terrain…" until the ground has streamed) | Button and Enter | Button, Return and Space | Done |
| ←/→ on the briefing steps through unlocked missions | No | Yes | Mac extra |
| Debrief: grade, reason, stars, factor table, multipliers, total, new best, previous best, touchdown stats | Yes | Yes | Same |
| Debrief buttons: Retry [R], Next Mission [Enter] (off after a crash), Missions | Clickable and keys | Clickable and keys; Next Mission and Return are off after a crash (Retry is the highlighted button then); Missions opens the picker | Done |
| Camera returns to the cockpit at the start of every mission | Yes | Yes (`LanderGame.startMission`) | Done |
| C changes camera only while flying | Yes | While flying, and around the wreck in the crash aftermath (the web locks the aftermath to the chase view); only a switch made in flight costs the "Instruments only" bonus, and the flag is cleared at mission start and at launch | Done |
| Crash: 3.5 s chase view of the wreck, then the debrief | Yes | Yes | Same |

### Controls

| Control | Web | Mac | Status |
| --- | --- | --- | --- |
| W/S, A/D tilt to ±25° at 60°/s, auto-level | Yes | Yes | Same |
| Q/E and ←/→ yaw at 60°/s | Yes | Yes | Same |
| ↑/↓ hold slews the throttle at 50%/s | Yes | Yes | Same |
| ↑/↓ tap = one 5% step | No (`throttleStep` unused) | Yes | Mac extra |
| Space full thrust while held | Yes | Yes | Same |
| X cut, H hover hold (score ×0.8) | Yes | Yes | Same |
| V hold: glance down 0.85 rad | Yes | Yes | Same |
| C camera: cockpit, belly, chase | Yes | Yes | Same |
| R restart, Return launch/next, M mute | Yes | Yes | Same |
| Chase camera drag (0.005 rad/px) and scroll zoom | Pitch −0.35 to 1.45, zoom 6 to 60 m, 2.5 m above ground | Pitch −0.2 to 1.4, zoom 6 to 200 m, 1.5 m above ground | Differs, kept (wider zoom is useful on a big display) |
| Controls panel (`?`) and briefing key list are complete | Web list omits ←/→ yaw, V and R | Complete: the briefing key list and the `?` panel both list ←/→ yaw, ←/→ mission select and Space as confirm | Done |
| M mutes | Lander only | Lander only, but Settings says "in flight" | Same |

### HUD and world markers

| Element | Web | Mac | Status |
| --- | --- | --- | --- |
| Altitude above ground | Yes | Yes | Same |
| Vertical speed coloured green/amber/red at 2 and 3 m/s | Yes, with ▲/▼ | Yes, signed number | Same |
| Horizontal speed | Drift scope: dot shows drift relative to the nose, 3 m/s full scale, ring at 1.5 m/s | Drift scope on the left edge (same scale and ring), with the H/S number kept | Done |
| Attitude | Ball with horizon (roll, pitch ±30°) and "P ±n° R ±n°" | Ball with horizon and "P ±n° R ±n°" under the drift scope on the left edge (the web has it at the bottom centre); TILT number kept | Done |
| Attitude ball pitch direction | Nose down moves the ball's horizon down | Nose down moves it up, like the real horizon in the cockpit window (standard artificial horizon) | Differs, kept |
| Throttle bar with hover tick | Yes | Yes, plus lever tick | Same |
| "HOLD" badge while hover hold is on | Yes | "HOVER HOLD" | Same |
| "ASSIST ×0.8" tag once hover hold has been used this mission | Yes | Yes, under the fuel readout | Done |
| Fuel | Bar, amber ≤25%, red ≤10%, seconds of burn left at the current throttle | Percent, kg and seconds of burn left at the current throttle ("--" with the engine off); amber ≤25%, red ≤10%; no bar | Done |
| Pad designator: ◇ with distance over the pad when on screen, edge arrow toward it when off screen | Yes | ◇ with distance when on screen, arrow with distance toward the pad when off screen (on an ellipse 39% × 40% out instead of the web's 42% box, to stay clear of the corner readouts); PAD and BRG numbers kept | Done |
| Readiness strip below 15 m: VSPD, DRIFT, TILT pips light when inside the Good limits | Yes | Yes, top centre (`LanderConfig.HUD.readinessRevealAGL`) | Done |
| Blinking SLOPE warning below 15 m over ground steeper than 12° | Yes | Yes, under the readiness strip | Done |
| Pad ring and pulsing beacon column | Yes | Yes | Same |
| "×n" label on the beacon when the multiplier is above 1 | Yes | No | Later (small; needs text in the 3D scene) |
| Amber impact reticle at the predicted touchdown point while sinking faster than 0.5 m/s | Yes | Yes: an amber ground ring (`SceneState.impactPoint`), same size and rule as the web | Done |
| Camera label | No | Yes | Mac extra |
| First-run tips | No | Yes | Mac extra |

### Gameplay and audio

| Feature | Web | Mac | Status |
| --- | --- | --- | --- |
| Flight model, fuel, missions, difficulty ramp, pad search | Reference | Line-by-line port with golden tests | Same |
| Grades, score, stars, crash reasons | Reference | Port | Same |
| Hull hitting a boulder is a crash | Yes | No: the lander only knows the bare height field | Later (reuse the rover's boulder collision once it lands) |
| Best score and stars per mission saved | Yes | Yes (same key) | Same |
| Engine, RCS hiss, touchdown thud, crash sound | Yes | Yes | Same |
| Cockpit vibration, touchdown jolt, FOV widening | Yes | Yes | Same |

## 4. Drive the Rover

| Feature | Web | Mac | Status |
| --- | --- | --- | --- |
| W/S or ↑/↓ drive, A/D or ←/→ steer, Space brake | Yes | Yes | Same |
| C chase/driver view, R recover | Yes | Yes | Same |
| Chase drag orbit (0.008 / 0.005 rad/px), auto-follow above 0.35 m/s until dragged | Yes | Yes | Same |
| Driver-seat look follows the cursor up to ±15° | Yes | Yes | Same |
| Scroll does nothing | Yes | Yes | Done |
| Vehicle model (speeds, steering, suspension, roll-over) | Reference | Port with tests | Same |
| Boulders are solid | Yes, within 18 m | Yes, within 18 m: convex shapes fitted to the drawn rock meshes, read from the same instance buffers the renderer draws | Done |
| Parking and recover avoid boulders | Yes | Yes; recover falls back to the last parking spot | Done |
| Chase boom shortens at boulders as well as hills | Yes | Yes | Done |
| Dash panel in the cab: velocity needle, heading, distance | Live | Live, repainted when a shown value changes | Done |
| Where the rover starts | Under the camera, wherever you last were | Where the player last was: under the Explore camera after Explore, 14 m beside the lander once it stands on the ground, otherwise 14 m from the landing pad. Coming straight back to the rover, it is where it was left | Done |
| Trip distance resets each time you start driving | Yes | Yes: every drive from the menu starts at rest with a trip of zero | Done |
| HUD: speed, trip, heading | Bottom left | Top left, plus wheels-down warning | Same |
| HUD buttons: Menu, Driver/Chase view, Recover | Yes | Keys only | Differs, kept (keys are in the `?` panel) |
| Persistent key strip | "W S Drive, A D Steer, Space Brake" plus the mouse hint | "? controls  Esc menu" plus first-run tips | Differs, kept |
| Controls panel lists the arrow keys | n/a | Yes, in the `?` panel and on the start panel | Done |
| Intro panel | No | Yes | Mac extra |
| Wheel tracks and thrown dust | Yes | No | In progress (dust and tracks work) |
| Rover sound | None | None | Same |

## 5. Global

| Feature | Web | Mac | Status |
| --- | --- | --- | --- |
| Procedural lander audio only, no music | Yes | Yes | Same |
| Mute remembered | Yes | Yes | Same |
| Fullscreen | Browser | Green button, ⌃⌘F, `--fullscreen` | Same |
| Frame cap | 60 fps, pixel ratio ≤ 1.25 | 120 fps, full Retina | Mac extra |
| Tips | None are first-run only | Three per mode on first run | Mac extra |
| Tips are marked seen as soon as they are queued, so leaving mid-sequence loses the rest; paused time counts against a tip | n/a | A tip is marked seen when it is put up, so the rest come next time; the tip clock runs only while the game does (not on the pause screen, in photo mode or behind a start panel) | Done |
| Photo mode | No | P or the pause screen: frozen game, free camera, sun, field of view and roll sliders, Save photo to `~/Pictures/Quiet Moon` | Mac extra |
| Touch controls | Yes | n/a | Not planned |
| Debug overlay, shader panel, wireframe keys, console helpers (`?debug=true`) | Yes | Frame rate counter, command-line flags | Not planned |
| `native/README.md` describes the app as it is | n/a | Rewritten: modes, menus, settings, sound, controls, flags and what is still missing | Done |
| `App.swift` header lists every flag; comments about V and Tab are right | n/a | Lists every flag `LaunchOptions` reads, with the headless ones (`--keys`, `--ui-shot`) | Done |

## Not carried over on purpose

- The web caps the pixel ratio and frame rate for weaker GPUs; the Mac app does not need to.
- The web's rover HUD buttons and Explore's ☰ Menu button exist for touch and
  for when the pointer is not locked; on the Mac the keys and the pause screen cover them.
