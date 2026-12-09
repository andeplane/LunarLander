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
