# Contact shading: before/after screenshots

Branch `claude/project-thread-bmxl6o` at commit 9523c3a, release build, offscreen render at 1920x1200 with the default sun unless noted.
Each montage shows the same build twice: left with `--no-contact` (BEFORE), right without it (AFTER).
Montages are scaled to 62 %; the crops are 1:1 pixels from the 1920x1200 frames.

The command for one image is the line below with the pose given. One process runs per pose, and the snapshot waits until two consecutive stats lines report `pending=0` (T=10 s, retried at 20, 30 or 40 s if terrain is still streaming):

    QuietMoonMac --offscreen 1920x1200 --no-audio --explore --poses "<pose>" --snapshot T --snapshot-dir DIR --quit-after T+1 [--no-contact] [extra]

Pose = `x,z,heightAboveGround,yawDeg,pitchDeg`.

| Image | Pose | Extra | What it shows |
|---|---|---|---|
| 01_boulders_1.7m_across_sun.jpg | `-18.56,60.48,1.7,144,-22` | | boulders and pebbles, eye 1.7 m, sun from the side |
| 02_boulder_0.9m_toward_sun.jpg | `61.69,-14.33,0.9,234,-15` | | looking toward the sun, back-lit boulder |
| 03_boulders_0.9m_across_sun.jpg | `34.25,19.94,0.9,80,-18` | | 0.5-0.8 m rocks 2-6 m away, eye 0.9 m |
| 04_pebbles_only_0.4m.jpg | `10,-10,0.4,200,-20` | | only pebbles and soil, eye 0.4 m |
| 05_boulder_1.7m_down_sun.jpg | `60.05,21.77,1.7,215,-20` | | sun behind and to the side, eye 1.7 m |
| 06_rocks_0.4m_away_from_sun.jpg | `46.84,28.63,0.4,324,-12` | | sun behind the camera, eye 0.4 m |
| 07_from_40m.jpg | `0,0,40,234,-35` | | 40 m up: identical (max pixel difference 11/255 on 12 pixels) |
| 08_sun_elevation_10.jpg | `34.25,19.94,0.9,80,-18` | `--sun-elevation 10` | low sun, long pebble shadows |
| 09_sun_elevation_55.jpg | `34.25,19.94,0.9,80,-18` | `--sun-elevation 55` | high sun |
| 10_rover_chase_camera.jpg | — | rover: `--drive --snapshot 20 --quit-after 21` (no `--poses`, `--explore`) | rover chase camera, parked |
| crop1_rock_feet_0.9m.png | as 03, crop 640,380-1240,780 | | shadows starting at the feet of the rocks |
| crop2_boulder_base_1.7m.png | as 05, crop 760,560-1260,860 | | boulder base and the pebbles around it |
| crop3_pebbles_0.4m.png | as 04, crop 1000,750-1600,1100 | | centimetre pebbles at 0.4 m |
| flicker_check_3cm_apart.png | `34.28,19.94,0.9,80,-18` and `34.25,19.97,0.91,80.3,-18`, crop as crop1 | | AFTER only: two camera positions a few cm apart give the same shadow edges |
