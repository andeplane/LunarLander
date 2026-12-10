# The Long Quiet: campaign framework

The story campaign is four phases played in order on top of the existing modes
(orbit, lander, rover, on foot). The story and the objectives per phase are in
the project's *The Long Quiet* summary; this page is how a phase plugs into the
game.

| Phase | `CampaignPhaseID` | Chapters |
| --- | --- | --- |
| Descent and landing | `.descent` | 1–3 |
| The trail by buggy | `.trail` | 4–7 |
| The Well | `.well` | 8–12 |
| Getting home | `.home` | 13–16 |

## Core (`QuietMoonCore/Campaign`, platform-free, unit tested)

| Type | What it is |
| --- | --- |
| `CampaignState` | Everything that carries between phases and is saved: `phase`, `checkpoint`, `completed`, `clockHours` (L+ hours, negative before landing), `sunElevationDeg`, Plover `ploverPropellantKg` / `ploverDryKg` and the derived `tanks`, `oxygenBottles`, `batteryPercent`, `flags`, `counts`, `places` (named x/z spots in the surface world: `"lander"`, `"mirror"`), and the story `log`. Codable. |
| `CampaignStore` | Saves the state in UserDefaults (`quietmoon.campaign.v1`). `CampaignStore(defaults: nil)` keeps nothing (tests, headless runs). |
| `CampaignDirector` | Owns the state, the `objectives`, the caption queue and the HUD `readouts`. A phase talks to the player only through it: `say(_:_:)`, `objectives.complete(_:)`, `setReadout(_:)` / `showTanks()`, `update { $0... }`, `checkpoint(_:)` (saves), `completePhase()`. `tick(dt:)` runs the mission clock and the captions. |
| `ObjectiveList`, `Objective` | Ordered objectives, `pending → active → done` (or `failed`), with a `progress` string ("412 m") and a `detail` line. `complete` activates the next pending one; `resume(at:)` rebuilds the states at a checkpoint. |
| `StoryLine`, `Speaker`, `CaptionQueue` | Radio lines and captions. Speakers: `.teo`, `.flight`, `.kaia`, `.narration` (italic, no name), `.note`, `.plover`; add your own with `Speaker("NAME")`. Lines show one at a time for about 3 words a second; Tab skips. |
| `CampaignReadout` | A HUD gauge: label, value, level (`normal`, `caution`, `warning`), optional bar and mark. |
| `PloverSpec`, `ClimbGauge` | The CLIMB gauge: `tanks = 100 × Δv / 1830 m/s` from the rocket equation (Isp 311 s, dry 1065 kg, stripped 970 kg, 40 kg packs). Stripping turns 78 into 84 and a pack adds about 4 with no special cases. Full tanks at undocking read 200. |
| `OnFootWalker` | Kaia on foot in 1/6 g: walk 1.3 m/s, Shift lopes at 2.6 m/s, Space hops, ground from a height closure, optional `blocked` closure for props. |

## Mac (`QuietMoonMac/Campaign`)

A phase is a class implementing `CampaignPhaseHost`:

```swift
protocol CampaignPhaseHost: AnyObject {
    var id: CampaignPhaseID { get }
    func titleCard(state: CampaignState) -> CampaignCard
    func begin(game: GameController, director: CampaignDirector, checkpoint: String?)
    func handleKeys(_ pressed: inout Set<UInt16>, game: GameController) -> Bool
    func update(game: GameController, director: CampaignDirector, scene: inout SceneState, dt: Double, frozen: Bool)
    func end(game: GameController)
}
```

Register it with one line in `CampaignPhases.make`. `CampaignController` (one per
`GameController`, `game.campaign`) does the rest:

- The **mode menu** has a *The Long Quiet* card (key 5): Begin, or Continue / New game when a save exists. The **pause menu** gets *Restart from checkpoint*.
- Before a phase starts it shows the phase's **title card**. `game.campaign.showCard(_:action:)` shows any other card (a note found in the world uses `style: .note`, a result uses `.result` or `.warning` with a big `figure`); the game is frozen behind it and Return presses its button. A card can carry an `image` (a QuietMoonAssets path, drawn beside the text) and a `quote` (words found written on something).
- `begin` sets up the world: start the mode you need (`game.startOrbit()`, the lander game, the rover, `game.startOnFoot(at:yaw:)`) and the objectives. `checkpoint` is the id you last passed to `director.checkpoint(_:)`, or nil at the start.
- `handleKeys` sees the keys pressed this frame while no card is up. Remove the keys you use from `pressed` to keep them from the mode underneath (R, Return during a campaign landing), or return true to keep all of them (do this while on foot, so the lander's Return can't start a mission).
- `update` runs every frame after the mode has advanced; draw the walker's camera with `scene.camera = game.stepOnFoot(dt:)`, set props and markers on the scene, and set `game.campaign.prompt` for a short centre prompt ("E  take down the cairn"). `dt` is 0 while frozen.
- When the phase is done call `director.completePhase()` (after the last phase the state is `finished` and the menu offers only a new game), then show your end card; its action calls `game.campaign.advanceToNextPhase(game:)` (or let the controller move on by itself when no card is up).
- `end` undoes what `begin` set (leave orbit, stop on foot, restore anything you changed on the renderer). The controller restores the lighting it found when the campaign started; set the sky with `game.campaign.setSky(...)`.

The shared HUD (`CampaignHUD.swift`) draws the objectives (left), readouts
(right), the caption (bottom) and cards for every phase.

### Headless runs

```bash
swift run -c release QuietMoonMac --campaign --autoplay --offscreen 1920x1200 --no-audio \
  --hud-snapshot --snapshot 5,20,40 --snapshot-dir .build/campaign --quit-after 41
```

`--campaign` starts a new campaign (a run started with it, like any headless or autoplay run, never
reads or writes the player's saved campaign), `--campaign-phase N` and `--campaign-at CHECKPOINT`
start at a phase or checkpoint.
With `--autoplay` cards press themselves after 1.5 s and each phase flies, drives or walks
itself (each phase provides its own autopilot). `--hud-snapshot` draws the campaign HUD into
the snapshots.

## Phase 2: the trail by buggy

`QuietMoonCore/Campaign/Trail` holds the logic (`TrailPhase`, the compressed route, the story
clock with Teo's passes, the pinger hunt, `TrailAutopilot`), `QuietMoonRender/Trail/TrailProps.swift`
the props and `QuietMoonMac/Trail` the host (`TrailPhaseHost`), the glue to the rover
(`TrailMode`) and the trail's own HUD (map, radio, pinger, fender notes). The phase runs its own
story clock (`director.clockRate = 0`, `setClock` every frame) and keeps a copy of the caption
queue so the clock can wait for Teo to finish a pass. Checkpoints: `stripped`, `depotTwo`,
`depotOne`, `base`, `shelter`. At the rim it hands phase 3 `places["well"]` (the rim, where the
cable goes over, on the Well's east side), `places["wellCentre"]` (50 m on along the cable,
west-north-west), `places["buggy"]`, the base sites, the clock, oxygen bottles and battery.

```bash
swift run -c release QuietMoonMac --trail --autoplay --offscreen 1920x1200 --no-audio \
  --hud-snapshot --trail-shots --snapshot-dir .build/trail --fixed-step 60
```

`--trail [CHECKPOINT]` is `--campaign --campaign-phase 2 --campaign-at CHECKPOINT`;
`--trail-shots` takes a snapshot as each clue card opens and once it has closed.

## Phase 4: Getting home

`QuietMoonMac/GettingHome/HomePhase.swift`, on top of the platform-free models in
`QuietMoonCore/GettingHome` (story clock `HomeClock`, `DriveWest`, `MirrorSignal`, the
low-road simulation `LowRoad` with `AscentGuidance` and `TwoBody`).

| Stage | What the player does | Checkpoint |
| --- | --- | --- |
| Drive west | Chase-camera montage of the buggy; Heron's passes on the radio; at km 30 a card: drop three packs (the story) or keep six; the rollover at km 74 takes the transmitter. | (start) |
| The Porch | On foot. E by the Plover pumps the packs (22 story minutes each, +40 kg). At L+108 Heron's window pass: look at the moving star so the mirror puts the Sun on it, three times. With three packs there is time to follow the prints west to her mother. Return by the Plover boards. | `porch` |
| The low road | `LowRoadMode`: light on Teo's mark (Space), W/S pitch onto the green cue, 1–6 warp the coast, C the map. Heron plans its catch from wherever the engine stops. | `launch` |
| First light | Ending captions, then the last card and the main menu. | |

The Plover flies on the campaign's own propellant (`ploverPropellantKg`, stripped dry mass).
A campaign that reaches phase 4 with a reading outside 60–92 starts from the story's 84.
Physics notes: on 96 an optimal climb stops at about 1668 m/s and 16.1 km (the book's
numbers), a coast of about 39 minutes before the ground; 95 gives about 13 minutes and 97 or
more makes a real orbit, so the gauge reading matters to the minute.

```bash
swift run -c release QuietMoonMac --campaign --campaign-phase 4 [--campaign-at porch|launch] \
  --autoplay --offscreen 1920x1200 --no-audio --hud-snapshot --snapshot 10,60 --snapshot-dir .build/home
```

## Phase 3: the Well

Rules in `QuietMoonCore/Well` (pure Swift, tested in `WellTests.swift`), drawing in
`QuietMoonRender/Well` plus the terrain hole (`WellHoleShaders.swift`, function constant 20),
the Mac host in `QuietMoonMac/Well/WellPhaseHost.swift`.

| File | What it is |
| --- | --- |
| `WellSite` | The pit: 50 m mouth, 105 m deep, shaft then bell, rubble cone on the floor, landmarks (camp, cache, listening post, tally wall, graves, cold-wall alcove), the analytic test for sunlight below the rim. Centred at `places["wellCentre"]` (phase 2), else 50 m west-north-west of `places["well"]` (the east-rim point where phase 2's cable comes in), else found near (3200, −1400). The crew's winch, rover and the buggy are on the east rim. |
| `WellHoist` | The hoist: up to five packs clipped two metres apart under the arm; slow / medium / fast; a fast wheel swings them into the throat (two strikes crack a pack). |
| `WellPhase` | Everything else: walking, the line and its knot, tasks with durations, the bottle (8 h, one real second is 30 story seconds), the buggy's battery and sleeping to charge it, Heron's passes, captions and reveals, objectives, success and failure. |
| `WellAutopilot` | Plays the whole phase (tests, `--autoplay`). `WellStage` (`floor`, `hoist`, `loaded`) are the checkpoint ids; a restart replays the autopilot up to the stage. |

Hands over to phase 4: `counts["fuelPacks"]` (intact 40 kg packs on the trailer),
`counts["crackedPacks"]`, `oxygenBottles` (spares plus the one worn), `batteryPercent`,
`clockHours`, flags `well.recording`, `well.teoHeardRecording`, `well.cores`, and
`places["wellCentre"]`. The packs are not in the Plover's tanks yet; the HUD shows the CLIMB
they would give.

Keys: W/A/S/D (W/S on the line), Shift runs, mouse or ←/→ looks, E does what the prompt says,
H runs the wheel, ↑/↓ its speed, L the lamp, B changes bottles and Z sleeps at the buggy. Headless, the whole phase
plays with `--campaign --campaign-phase 3 --autoplay --warp 20` (the autopilot steps 20 times a
frame); `--campaign-at floor|hoist|loaded` starts later.
