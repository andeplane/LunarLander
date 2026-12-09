# Vision Pro menu screenshots

Headless captures from the visionOS simulator (`xcrun simctl io … screenshot`,
scaled to 1920×1080), taken with the launch arguments in `native/README.md`.
The gaze highlight is drawn with `-menu-hover`: in the headset the system draws
it where you look, and a headless simulator has no gaze.

| File | What it shows | Launch arguments |
| --- | --- | --- |
| `01-menu.jpg` | Main menu: glass window, title, a card per mode, ornament with controller status, Controls and Settings | (none) |
| `02-hover-lander.jpg` | Fly the Lander highlighted; the backdrop is the LM coming down over the landing site | `-menu-hover lander` |
| `03-hover-explore.jpg` | Explore highlighted; the backdrop is the crater field from high up | `-menu-hover explore` |
| `04-hover-rover.jpg` | Drive the Rover highlighted; the backdrop is the LRV parked by the LM | `-menu-hover rover` |
| `05-settings.jpg` | Settings sheet: boulders, pebbles, sun height, turning, rover view, flight speed | `-menu-settings` |
| `06-controls.jpg` | Controls sheet: controller mapping per mode, Fly the Lander shown | `-menu-controls lander` |
| `07-immersed-lander.jpg` | Fly the Lander in full immersion, from the cockpit window, autopilot descending | `-mode lander -autoplay -no-tips` |
| `08-immersed-explore.jpg` | Explore in full immersion, cruising about 30 m up | `-mode explore -autoplay -no-tips` |
| `09-immersed-rover.jpg` | Drive the Rover from the driver's seat, slaloming | `-mode rover -autoplay -no-tips` |
| `10-intro-rover.jpg` | The intro panel a mode shows the first time, over the Moon | `-mode rover -tips` |
| `11-pause-explore.jpg` | Pause menu over Explore: Resume, Start Over, change mode, Settings, Controls, Leave the Moon | `-mode explore -autoplay -no-tips -pause 26` |

## Scripted pause-menu flows (`-script`)

`-script "step@seconds,…"` runs front-end steps at seconds after launch through
the same `AppModel` calls the pause panel's buttons make (`pause`, `resume`,
`restart`, `change(to:)`, `leave`, `play`) and the settings the Settings form
binds (`setting:sun=60`, `setting:boulders=off`), and logs the model's state
before and after each step. A scripted step exercises the model method, not a
tap, gaze hover, pinch or the controller.

Run A (12–20, final build): `-mode explore -autoplay -no-tips -script "pause@60,setting:sun=60@85,resume@110,pause@140,change:rover@145,restart@180,pause@205,leave@210,play:lander@245,pause@305,leave@310,setting:sun=25@335"`

Run B (21–23): `-mode rover -autoplay -tips -script "resume@45,restart@90,pause@115,setting:boulders=off@135,resume@155,pause@180,change:explore@185,resume@210,setting:boulders=on@235"`

Run C (24, final build): `-mode explore -autoplay -no-tips`, launched after a run that ended with the pause panel open, so the system restores that panel window.

| File | Step | What it shows |
| --- | --- | --- |
| `12-script-explore-running.jpg` | A, before any step | Explore cruising at sun 25° |
| `13-script-paused.jpg` | A, after `pause@60` | Pause panel; the engine log shows the camera frozen |
| `14-script-paused-sun60.jpg` | A, after `setting:sun=60@85` | Same frozen pose, sun at 60°: the light changes while paused |
| `15-script-resumed.jpg` | A, after `resume@110` | Panel gone, flying again under the higher sun |
| `16-script-change-rover.jpg` | A, after `pause@140`, `change:rover@145` | The rover from the driver's seat, driving (no intro: `-no-tips`) |
| `17-script-restart-rover.jpg` | A, after `restart@180` | The rover back at its start by the LM |
| `18-script-leave-menu.jpg` | A, after `pause@205`, `leave@210` | Immersive space gone, the main menu window back in the room |
| `19-script-play-again-lander.jpg` | A, after `play:lander@245` | Second entry: a new engine, the lander descending, terrain streamed |
| `20-script-leave-again-menu.jpg` | A, after `pause@305`, `leave@310` | The main menu again, Fly the Lander featured |
| `21-script-change-intro-explore.jpg` | B, after `pause@180`, `change:explore@185` | With tips on, changing mode shows that mode's intro panel and stays held |
| `22-script-paused-boulders-on.jpg` | B, after `pause@115` | Rover paused, boulders on |
| `23-script-paused-boulders-off.jpg` | B, after `setting:boulders=off@135` | Same pose, boulders off: the boulders on the horizon are gone (the near stones are pebbles, a separate setting) |
| `24-relaunch-after-paused-quit.jpg` | C | No stale "Paused" panel over the running game |
| `25-compare-sun-25-60-paused.jpg` | A, 13 vs 14 | Crop of the same paused pose at sun 25° (left) and 60° (right) |
| `26-compare-boulders-on-off-paused.jpg` | B, 22 vs 23 | Horizon crop with boulders on (top) and off (bottom) |

## After merging main with HDR/MetalFX (#103) and Orbital descent (#104)

A smoke check that the Vision app still renders with the shared renderer from
main, compared with 01, 07–10 above.

| File | Launch arguments | Compare with | What it shows |
| --- | --- | --- | --- |
| `27-merge-menu-fresh-previews.jpg` | `-fresh-previews` (50 s) | `01-menu.jpg` | Main menu with the previews re-rendered by the merged engine: same look |
| `28-merge-immersed-lander.jpg` | `-mode lander -autoplay -no-tips` (32 s) | `07-immersed-lander.jpg` | Same view and brightness from the cockpit |
| `29-merge-immersed-explore.jpg` | `-mode explore -autoplay -no-tips` (32 s) | `08-immersed-explore.jpg` | Same look, a slightly different spot on the autopilot path |
| `30-merge-immersed-rover.jpg` | `-mode rover -autoplay -no-tips` (32 s) | `09-immersed-rover.jpg` | The slalom had turned further, so the sun and Milky Way are in view |
| `31-merge-intro-rover.jpg` | `-mode rover -tips -autoplay` (42 s) | `10-intro-rover.jpg` | The same held start pose: same objects, tone and brightness |
