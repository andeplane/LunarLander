# Surface variety: before/after screenshots

Transfer branch for the "surface variety and sharper far terrain" work on the native
Mac app (`native/`). Images only; nothing here is meant to be merged.

## before/

Baseline of `main` at `6b2bcec81e69b3e9403e673213229e22d31b5efe`, release build, taken headless on the M4 Mac
(1920x1200, JPEG quality 88 via `sips`). Terrain streaming had settled
(`pending=0`, 441 chunks) before every snapshot.

Run A, 79 s wall (10 poses from the origin, 7 s apart, first at 14 s):

```
.build/release/QuietMoonMac --offscreen 1920x1200 \
  --poses "0,0,300,30,-6;0,0,1500,30,-25;0,0,300,120,-6;0,0,1500,120,-25;0,0,300,210,-6;0,0,1500,210,-25;0,0,300,300,-6;0,0,1500,300,-25;0,0,40,30,-8;0,0,250,30,-15" \
  --snapshot 14,21,28,35,42,49,56,63,70,77 --snapshot-dir <dir>/A --quit-after 79
```

Run B, 42 s wall (the two poses that stream new terrain, 20 s each):

```
.build/release/QuietMoonMac --offscreen 1920x1200 \
  --poses "0,0,8000,30,-50;2000,1500,600,75,-12" \
  --snapshot 20,40 --snapshot-dir <dir>/B --quit-after 42
```

| File | Pose (x,z,height,yaw,pitch) | Run, snapshot time |
| --- | --- | --- |
| before-01-h300-yaw030.jpg | 0,0,300,30,-6 | A, 14 s |
| before-02-h1500-yaw030.jpg | 0,0,1500,30,-25 | A, 21 s |
| before-03-h300-yaw120.jpg | 0,0,300,120,-6 | A, 28 s |
| before-04-h1500-yaw120.jpg | 0,0,1500,120,-25 | A, 35 s |
| before-05-h300-yaw210.jpg | 0,0,300,210,-6 | A, 42 s |
| before-06-h1500-yaw210.jpg | 0,0,1500,210,-25 | A, 49 s |
| before-07-h300-yaw300.jpg | 0,0,300,300,-6 | A, 56 s |
| before-08-h1500-yaw300.jpg | 0,0,1500,300,-25 | A, 63 s |
| before-09-h40-yaw030.jpg | 0,0,40,30,-8 | A, 70 s |
| before-10-h250-yaw030.jpg | 0,0,250,30,-15 | A, 77 s |
| before-11-h8000-yaw030.jpg | 0,0,8000,30,-50 | B, 20 s |
| before-12-x2000-z1500-h600-yaw075.jpg | 2000,1500,600,75,-12 | B, 40 s |

Benchmark on main, `--offscreen 2880x1800 --benchmark 15` (3.50 M triangles, 441 chunks):
115.1, 114.4 and 116.4 fps in three back-to-back runs. Two earlier runs, while other
builds were loading the Mac harder, gave 59.4 and 104.3 fps, so compare like with like.
With `--poses "0,0,300,30,-6"` one run gave 84.1 fps (3.14 M triangles), also under load.

## Headless patch used for these runs

On main, `--offscreen` still opens a visible 1440x900 placeholder window when the
display is awake. The shots were taken with this local, uncommitted change to
`native/Sources/QuietMoonMac/App.swift`, which does not touch rendering:

```diff
diff --git a/native/Sources/QuietMoonMac/App.swift b/native/Sources/QuietMoonMac/App.swift
index d95ecae..2e63681 100644
--- a/native/Sources/QuietMoonMac/App.swift
+++ b/native/Sources/QuietMoonMac/App.swift
@@ -146,7 +146,21 @@ final class AppDelegate: NSObject, NSApplicationDelegate {
     func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
 }
 
+/// Entry point. Headless (--offscreen) runs skip SwiftUI altogether, so no window is ever
+/// created: with the scene in place macOS opens the placeholder window whenever the display is awake.
 @main
+enum Main {
+    private static let headlessDelegate = AppDelegate()
+
+    static func main() {
+        guard CommandLine.arguments.contains("--offscreen") else { QuietMoonApp.main(); return }
+        let app = NSApplication.shared
+        app.setActivationPolicy(.prohibited)
+        app.delegate = headlessDelegate
+        app.run()
+    }
+}
+
 struct QuietMoonApp: App {
     @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
     @StateObject private var holder = ControllerHolder()
```

## after-v1/

First look at the feature branch `claude/project-thread-to3nr5` at `6f2b48c` (it built
with no compile fixes), default settings, before any tuning. `after-NN-*.jpg` are the
same Run A and Run B commands as `before/`, so each pairs with `before-NN-*.jpg`.

Extra poses (young rayed craters), 62 s wall:

```
.build/release/QuietMoonMac --offscreen 1920x1200 \
  --poses "211,628,600,30,-45;1410,785,450,120,-40;667,-212,3000,30,-40" \
  --snapshot 20,40,60 --snapshot-dir <dir>/X --quit-after 62
```

| File | Pose | Subject |
| --- | --- | --- |
| extra-01-rayed-crater-r110-h600.jpg | 211,628,600,30,-45 | 110 m radius crater at (-89, 108), youth 1.0, 16 rays, sun behind the camera |
| extra-02-rayed-crater-r40-h450-sidelit.jpg | 1410,785,450,120,-40 | 40 m radius crater at (946, 1053), youth 1.0, 26 rays, side lit |
| extra-03-wide-h3000-big-young-crater.jpg | 667,-212,3000,30,-40 | wide view toward the 796 m radius crater at (-1120, -3308), youth 0.92, 8 rays |

## after-v2/

Tuned set, feature branch `claude/project-thread-to3nr5` at `ab60f44`, default settings.
Same Run A, Run B and extra poses as above, plus a check run. Every run adds `--settle`
(new in this commit), which holds a snapshot until terrain streaming and the surface map
are both up to date, so the Mac's load cannot leave a shot half built. The four runs
took 5 min 50 s of wall time together, with the Mac under heavy load from other work.

What changed since after-v1: about 3.5% of craters keep bright ejecta (was about 16%),
ejecta is drawn only where the level also resolves the crater, the collar is striated
and brightest at the rim, young crater floors are darker than their walls, and rays are
thin, uneven, 10 to 20 per crater plus feathers, breaking into streaks past the collar.

Check run:

```
.build/release/QuietMoonMac --offscreen 1920x1200 --settle \
  --poses "0,0,2500,30,-75;0,0,300,120,-6;0,0,300,120,-6;0,0,200,30,-20;300,0,200,30,-20;600,0,200,30,-20;900,0,200,30,-20;1200,0,200,30,-20;1500,0,200,30,-20" \
  --snapshot 10,20,21,30,40,50,60,70,80 --snapshot-dir <dir>/C --quit-after 82
```

| File | Pose | What it checks |
| --- | --- | --- |
| check-01-topdown-h2500.jpg | 0,0,2500,30,-75 | squares or rings at clipmap level borders (none seen) |
| check-02-flicker-a.jpg, check-03-flicker-b.jpg | 0,0,300,120,-6 | same pose 1 s apart; the PNGs are bit-identical |
| check-04-fly-x0000.jpg to check-09-fly-x1500.jpg | x = 0 to 1500 in 300 m steps, 200 m up, yaw 30, pitch -20 | popping or shifting ejecta and normals while flying |

The extras now show: `extra-01` the 110 m crater at (-89, 108) with 37 rays, `extra-02`
the 40 m crater at (946, 1053) side lit, `extra-03` the 796 m crater at (-1120, -3308),
which is now young (youth 0.99, 34 rays) and reads as the landmark of the area.

### Benchmark and memory at ab60f44

`--offscreen 2880x1800 --benchmark S`, with and without `--no-surface-map`, runs
interleaved. One to three other headless Quiet Moon renders from other work were on the
same GPU the whole time (load average 220 to 270), so main's 115 fps could not be
reproduced and only the with/without comparison means anything.

| Run | With map | Without map |
| --- | --- | --- |
| 15 s, pair 1 | 29.5 fps | 28.8 fps |
| 15 s, pair 2 | 26.6 fps | 25.8 fps |
| 15 s, pair 3 | 27.1 fps | 23.1 fps |
| 15 s, pair 4 | 33.4 fps | 31.3 fps |
| 15 s, pair 5 | 21.1 fps | 25.3 fps |
| 60 s (all 5 levels loaded from 32 s on) | 26.3 fps | 25.6 fps |

The map's frame cost is below the run-to-run noise (about 20%). In the 15 s runs the map
was still generating (0 or 1 of 5 levels loaded), because the load starves its
utility-priority queue; only the 60 s run measures the loaded map.

Peak memory in the 60 s runs (`/usr/bin/time -l`): 1667 MB footprint and 788 MB resident
with the map, 1460 MB and 526 MB without. That is about +210 MB footprint, in line with
five 2048x2048 RGBA16 textures with mips (224 MB).

Generation time per level (release, 2048x2048, measured alone in a test while the load
average was near 500): 1.5 to 2.7 s wall and 3 to 16 core-seconds, most for the coarse
levels. Inside the app, on the utility queue under the same load, a level took 5 to 50 s.
