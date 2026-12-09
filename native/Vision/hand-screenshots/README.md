# Hand-control screenshots (visionOS simulator, scripted hands)

Taken headless on a visionOS 26.5 simulator with `-fake-hands` (the simulator
has no hand tracking, so there are no real hands in the pictures; the guides
float where the scripted hands are). Remove this folder before merging.

| File | Launch arguments | Shows |
| --- | --- | --- |
| `lander-hands.jpg` | `-mode lander -fake-hands -no-tips` | Throttle rail at 50 % by the left hand, attitude plate over the right |
| `lander-hands-low.jpg` | same, later | The same guides close to the ground, plate tilted the other way |
| `explore-hands-push-and-turn.jpg` | `-mode explore -fake-hands -no-tips` | Right hand's push band and the left hand's turn band |
| `explore-hands-push.jpg` | same, later | Right hand's push band alone |
| `rover-hands-wheel-left.jpg` | `-mode rover -fake-hands -no-tips` | Wheel bar between the hands, right hand up (steering left), orange push bar |
| `rover-hands-wheel-right.jpg` | same, later | Wheel bar the other way |
| `lander-tips-hands.jpg` | `-mode lander -tips -fake-hands` | Intro panel with the hand tips |
| `menu-settings.jpg` | `-menu-settings` | Settings sheet (the Hands section is below the fold) |
| `menu-controls-lander.jpg` | `-menu-controls lander` | Controls sheet (the Hands section is below the fold) |
