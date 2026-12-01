# Lunar Explorer

A browser-based Moon experience built with TypeScript and Three.js, featuring procedural terrain generation with LOD-based chunk streaming. Five modes are available from the main menu.


- **Lunar Treasure Hunt** sends you out from a lunar field station to excavate mineral samples and build a collection.
- **Drive the Rover** lets you take an Apollo Lunar Roving Vehicle across the terrain in chase or driver view.
- **Explore** — free flight over the lunar surface.
- **Fly the Lander** — a 3D lunar-lander game played from inside the cockpit: real Rapier physics, drone-style assisted attitude control (tilt-to-translate, auto-level on release), fuel management, seeded missions with landing pads, Apollo-derived landing grades (Perfect / Good / Hard / Crash), and scoring with local best tracking. Design decisions are documented in [docs/adr/](docs/adr/).
- **Orbital descent** starts in a circular lunar orbit with a live trajectory map and a lunar module you can fly all the way to touchdown.

**🎮 [Live Demo](https://andeplane.github.io/LunarLander/)** | **📦 [GitHub Repository](https://github.com/andeplane/LunarLander)**

## Getting Started

### Prerequisites

- Node.js 18+ and npm

### Installation

```bash
# Clone the repository
git clone https://github.com/andeplane/LunarLander.git
cd LunarLander

# Install dependencies
npm install

# Start development server
npm run dev

# Build for production
npm run build

# Preview production build
npm run preview
```

The development server will start at `http://localhost:3000` (or the next available port).

### Surface lab

Open the game with `?debug=true` and choose **Surface lab** in the menu to inspect the ground directly below the camera, or open [the lab directly](./surface-lab.html) on the development server. The default comparison pairs the merged terrain remake with the refined flight material. Both retain the same up-close grains and embedded rocks. The refined material shades broader soil variations from ground coordinates. Two additional experiments are available. **Hybrid grain** uses a high-pass extract of the existing surface image over procedural soil. **Procedural** computes the grain, slopes and impact marks from ground coordinates. Both views use the same camera, sun and flat ground. Drag to pan, scroll or pinch to zoom, or choose a distance preset. Changing the viewing angle keeps the distance to the target fixed. Switch to **Albedo** or **Normals** to isolate a pattern, and use **Copy view link** to revisit the same patch and settings.

Choose **Pebbles** and the **Grazing** camera to compare the same ground with flat and raised stones. The **Pebble height** slider lifts the stones at the positions printed in the surface texture. Zero shows their shaded footprints. The flight renderer and lab share the same fractured shapes, mineral texture and sun shadows. A pebble keeps its full relief down to an estimated three pixels across, then blends into its matching soil mark by 1.25 pixels. This estimate uses the straight-line distance from the eye to each stone, its diameter and the camera projection at the actual render resolution.

To rebake the hybrid’s grain after editing the source photo, run `python scripts/bake_surface_lab_grain.py` with the packages in `scripts/requirements.txt`.

**Time both materials** measures seven warmed draws per material on a 512 × 512 target. The result identifies the GPU timer or the synchronized draw-and-readback fallback. These timings cover the isolated ground pass. The flight scene also renders terrain geometry, rocks, shadows and post-processing.

## Features

### Visual Effects (Shaders & Lighting)

#### MoonMaterial Shader Features

- **Planetary Curvature Simulation**: Vertex shader bends terrain to simulate a curved planetary surface using the formula `drop = distance² / (2R)`, creating a convincing horizon effect
- **Hex Tiling**: Eliminates texture repetition using Fabrice Neyret's hex tiling technique with contrast-corrected blending
- **Multi-Scale Color Variation**: Simplex noise-based mare/highlands color blending for realistic lunar surface appearance
- **Elevated-Inspired Micro-Detail**: Derivative-based FBM noise for high-frequency normal perturbation, creating surface detail that fades with distance
- **Fresnel Rim Lighting**: Dusty lunar surface glow at grazing angles, simulating light scattering from regolith
- **Enhanced Specular Highlights**: Subtle specular reflections simulating dust particles catching sunlight
- **Sun Horizon Fade**: Custom lighting effects (fresnel, specular) automatically fade when the sun is below the horizon, matching the main sun light

#### Celestial System

- **Sun**: Custom emissive material with bloom effect for realistic solar glow
- **Earth**: Realistic day/night cycle using 4 texture layers (day map, night map, clouds, specular)
- **Milky Way Starfield**: Large-scale skybox with equirectangular starfield texture
- **Four Light Sources**:
  - Sun directional light (main illumination)
  - Earthshine directional light (weak bluish reflected light from Earth)
  - Spaceship point light (local illumination attached to camera; off by default, enable via the debug GUI)
  - Flashlight spot light (directional cone pointing where camera looks; off by default, enable via the debug GUI)
- **Sky Curvature Rotation**: Entire celestial container rotates to simulate travel on a curved planetary surface

### Terrain Generation

#### Procedural Terrain System

The terrain is generated using multi-octave Fractal Brownian Motion (FBM) noise with configurable parameters:

- **Multi-Octave FBM Noise**: Layered noise functions with configurable frequency, amplitude, lacunarity, and gain
- **Biome Blending System**: Smooth transitions between desert and default terrain types
- **Erosion Simulation**: Derivative-based noise dampening creates erosion-like effects on ridges
- **Web Worker Background Generation**: Terrain meshes are generated off the main thread to prevent frame drops

**Key Files:**
- [`src/terrain/terrain.ts`](src/terrain/terrain.ts) - Core terrain generation logic
- [`src/terrain/TerrainGenerator.ts`](src/terrain/TerrainGenerator.ts) - Mesh creation and edge stitching
- [`src/terrain/ChunkWorker.ts`](src/terrain/ChunkWorker.ts) - Web Worker for background generation

#### Crater System

Scientifically accurate crater generation based on real lunar crater statistics:

- **Power-Law Size Distribution**: Follows S(D) ≈ D^-2.4 distribution matching real lunar data
- **Poisson-Distributed Counts**: Realistic crater density using Poisson distribution
- **Parabolic/Flat Floor Profiles**: Configurable floor shapes from parabolic bowls to flat floors
- **Raised Rims**: Realistic rim uplift with smooth falloff
- **Irregular Wobbly Rims**: Multi-frequency simplex noise creates organic, non-circular crater rims
- **Seamless Cross-Chunk Generation**: 3x3 neighbor scan ensures craters crossing chunk boundaries are included

**Key Files:**
- [`src/terrain/craters.ts`](src/terrain/craters.ts) - Crater generation and application

#### Chunk System

High-performance infinite terrain through intelligent chunk management:

- **Distance-Based LOD**: 4 levels (256x256 down to 16x16 vertices) based on camera distance
- **Edge Stitching**: Seamless transitions between chunks with different LOD levels
- **Priority Queue**: Closer chunks are built first for optimal loading
- **Memory-Bounded Pooling**: Automatic chunk disposal to prevent memory leaks

### Rock Generation

#### Procedural Rock Algorithm

Inspired by the gl-rock scraping algorithm, rocks are procedurally generated with realistic angular shapes:

1. **IcosahedronGeometry Base**: Uniform triangulation with merged vertices for clean topology
2. **Scraping Algorithm**: Vertices are projected onto randomly placed planes, creating flat facets
3. **Multi-Octave fBm Noise**: Surface variation using 3 octaves of 3D noise
4. **Moment of Inertia Tensor**: Calculated from geometry to determine stable axis
5. **Power Iteration**: Extracts principal eigenvector for stable orientation

#### Scientific Rock Placement

Based on Rüsch et al. 2024 lunar rock distribution research:

- **Power-Law Distribution**: N(>D) = A × D^-2.5 matches real lunar rock size-frequency data
- **Screen-space visibility**: Flight streams boulders by projected diameter and keeps their world positions and shapes across terrain LOD changes. Each boulder eases out between 1.5 and 0.55 rendered pixels across. Its surface uses mineral grain and fractures. Fine detail catches direct sunlight on the sun-facing side.
- **Slope-Aware Placement**: Rocks prefer flatter surfaces with search radius for optimal positioning
- **Stable Axis Alignment**: Rocks orient their stable axis (principal moment of inertia) with surface normal
- **Realistic Burial Depth**: 40-60% of rock is buried below surface for natural appearance
- **Instanced Rendering**: High-performance rendering using Three.js instanced meshes

**Key Files:**
- [`src/environment/RockBuilder.ts`](src/environment/RockBuilder.ts) - Rock geometry generation
- [`src/environment/RockManager.ts`](src/environment/RockManager.ts) - Rock placement and instancing

Open **Settings** from the main menu or press **Esc** during play. General controls rover cockpit mouse look, Video adjusts ground texture detail, rock bump strength, rover shadow quality and 3D render scale, and Audio mutes lander sound. Choose **Continue** to resume where you paused.

The address bar follows the selected game and lander mission. For example, bookmark `#hunt` to open the field station or `#lander/1` to open the first mission briefing. Back and Forward revisit these choices.

### Drive the Rover

Use **W/S** to drive forward or reverse, **A/D** to steer and **Space** to brake. The arrow keys also work. You start in the driver’s seat. Click the scene to capture the mouse and look around, or drag on a touchscreen. Press **C** for chase view and drag to orbit. Press **R** to recover upright nearby and **Esc** to pause. Touch devices have separate steering and pedal buttons.

The original articulated model uses Apollo wheelbase, track and tire dimensions. Four driven wheels, counter-steering axles and independent spring-damper suspension act on a loaded rigid chassis in lunar gravity. The model includes a suited driver, wire wheels, thermal blankets and a working instrument panel. ImageGen supplied the cloth, foil, fender and alloy surface textures. [NASA Apollo 17 press kit](https://www.nasa.gov/wp-content/uploads/static/apollo50th/pdf/A17_PressKit.pdf)

### Orbital descent

Choose **Orbital descent** in the main menu, or open [the orbital flight console](./orbit.html). The lunar module begins in an 18 km circular equatorial orbit. The map plots the trajectory the craft would follow if its engine were cut now. A retrograde burn lowers periapsis. An orange intersection shows the first point where that path reaches the Moon. Switch between the globe and a close-up flight camera with **C**.

The navball's fixed amber reticle points along engine thrust. The circle shows prograde (where the module is moving), and the crossed circle shows retrograde. An **AFT** cue indicates a direction behind the module. Surface speed includes vertical and sideways motion. The separate vertical and horizontal readouts help you judge the final approach. The simulation uses a stationary Moon.

Hold **W/S** to pitch, **A/D** to yaw, or **Q/E** to roll. The six on-screen thruster buttons also support press and hold. Taking manual control returns time warp to 1×. Releasing a thruster lets the module keep spinning. **Stop rotation** (**Z**) arrests the spin while preserving the current heading, throttle and flight path.

Use **1–3** for retrograde, prograde or upright hold. The pitch slider commands a tilt from local upright in the orbital plane. Adjust thrust with the throttle slider or **↑/↓**, use **F** for full thrust and **X** to cut. **Landing assist** (**4**) flies a powered descent with the same engine and fuel supply. Time warp slows near the surface. **Esc** pauses. Touch down within 12° of upright, at or below 3 m/s vertical and 1.5 m/s horizontal.

Orbital lunar albedo comes from NASA’s Scientific Visualization Studio, Ernie Wright (USRA), Noah Petro (NASA/GSFC), and the LRO/LROC and LOLA teams. [CGI Moon Kit](https://svs.gsfc.nasa.gov/4720/)

### Lunar Treasure Hunt

Leave the field station with three minutes of oxygen and room for three specimens. Follow a numbered signal on the north-up relief map. Click the map or press **M** to enlarge it. Park within 14 m of the signal, brake, and use **E** or the on-screen action button to step out.

On foot, **W/S** move forward and back, **A/D** strafe, and the mouse controls your view. Approach the survey stake, dig until you uncover a sample, then pick it up and carry it to the rover. Board after loading and drive to **B** to refill oxygen and archive your cargo. The vault tracks monazite, xenotime, native gold, and diamonds across visits in the same browser. The edges of your visor pulse red as oxygen runs low. When it runs out, choose **Return to field station** to respawn. Unsecured samples remain at their sites.

The rover receiver picks up an older expedition’s radio. Record a bearing with **F** or the receiver button, drive sideways across the line, and take a second reading. Search their intersection for physical clues. The map, excavation cuts, shelter repairs, and archived samples persist in this browser. Resuming a session puts you at home with unsecured finds back at their dig sites.

Inside the survey shelter, **E** exits and **G** operates the oxygen rack. A replacement bottle packed at the field station occupies one cargo slot. Bring the rover within 14 m of the hatch to install it. Follow the former crew’s skyline sketch and bring any unusual soil home to the geology bench.

### Lander Game

Cockpit-view lunar landing with honest rigid-body physics and an assist layer that makes 3D landing approachable (ADR-0002):

- **Angle-mode attitude control**: input commands a target tilt (max 25°), a critically-damped PD controller flies it; releasing input auto-levels. Yaw is decoupled and rate-limited — tumbling is impossible in normal play.
- **Persistent throttle lever** with hover tick, full-thrust punch (Space), instant cut (X), and a toggleable hover-hold auto-throttle (H, costs a score multiplier).
- **Missions**: seeded landing pads found by a deterministic flat-disc search on unbuilt terrain (with rock exclusion), parameterized difficulty ramp, per-mission best scores in localStorage.
- **Instruments**: vertical speed, radar altitude (physics raycast), drift meter, artificial horizon, throttle/fuel tapes, pad designator with off-screen arrow, touchdown-readiness pips, in-world pad beacon + ballistic impact reticle (curvature-aware).
- **Cameras**: cockpit (windows + struts as tilt reference), belly cam (C), glance-down (V), external aftermath shot on crash.

**Lander Controls:**

| Input | Action |
|-------|--------|
| **W/S, A/D** | Tilt target (release → auto-level) |
| **Q/E** or **←/→** | Yaw |
| **↑/↓** | Throttle lever |
| **Space** | Full thrust while held |
| **X** | Cut throttle |
| **H** | Hover-hold assist |
| **C** | Cockpit ↔ belly camera |
| **V** | Glance down |
| **R** | Restart mission |
| **Esc** | Pause |

Touch devices get a dedicated control set: right stick = tilt, sticky left slider = throttle, yaw paddles, hover-hold button.

### Camera & Controls (Explore)

Free-flight camera system with smooth movement and terrain awareness:

- **5DOF Flight**: Pitch and yaw rotation (no roll) for intuitive FPS-style controls
- **Smooth Acceleration/Deceleration**: Exponential decay for natural movement feel
- **AGL-Based Vertical Speed Scaling**: Automatic slowdown when descending near terrain
- **Scroll Wheel Speed Adjustment**: Dynamic speed multiplier adjustment
- **Shift Key Speed Boost**: 3x speed multiplier for fast travel
- **Terrain Collision Prevention**: Maintains minimum altitude above ground level

**Controls:**

| Input | Action |
|-------|--------|
| **W/S** | Forward/backward |
| **A/D** | Strafe left/right |
| **Q/E** | Move down/up |
| **Shift** | Speed boost (3x multiplier) |
| **Mouse Move** | Pitch/yaw (when pointer locked) |
| **Scroll Wheel** | Adjust speed multiplier |
| **Click** | Enable pointer lock |

**Key Files:**
- [`src/camera/FlightController.ts`](src/camera/FlightController.ts) - Flight control logic

## Tech Stack

- **TypeScript** - Type-safe development
- **Three.js** - 3D rendering engine (WebGL)
- **Vite** - Development server and bundler
- **simplex-noise** - Procedural noise generation
- **alea** - Seeded random number generation
- **vitest** - Unit testing framework

## Project Structure

```
src/
├── main.ts                 # Entry point, scene setup
├── core/
│   ├── Engine.ts           # Main loop, renderer setup
│   └── InputManager.ts     # Keyboard/mouse handling
├── terrain/
│   ├── ChunkManager.ts     # Chunk lifecycle management
│   ├── TerrainGenerator.ts # Mesh creation and stitching
│   ├── ChunkWorker.ts      # Web Worker for background generation
│   ├── terrain.ts          # Core terrain generation
│   └── craters.ts          # Crater generation system
├── camera/
│   └── FlightController.ts # Free-flight camera controls
├── environment/
│   ├── CelestialSystem.ts  # Sun, Earth, skybox, lighting
│   ├── RockBuilder.ts      # Procedural rock generation
│   └── RockManager.ts      # Rock placement and instancing
├── shaders/
│   ├── MoonMaterial.ts    # Unified lunar surface shader
│   ├── glsl_common.ts      # Shared GLSL utilities
│   ├── EarthMaterial.ts    # Earth day/night shader
│   └── SunMaterial.ts     # Sun emissive material
└── utils/
    ├── noise.ts            # Noise utilities
    └── math.ts             # Math helpers
```

## Performance Targets

| Metric | Target |
|--------|--------|
| Frame rate | 60fps stable |
| Frame time | <16.6ms |
| Draw calls | <500 per frame |
| Triangle count | <2M visible |
| Memory | <1GB GPU, <500MB JS heap |
| Chunk build time | <50ms per chunk |

## Credits & References

- **Elevated Demo** - Derivative-based noise and micro-detail techniques
- **Fabrice Neyret** - Hex tiling technique for texture repetition elimination ([Shadertoy](https://www.shadertoy.com/view/MdyfDV))
- **Rüsch et al. 2024** - Scientific lunar rock size-frequency distribution data

## Contributing

Contributions are welcome! Please feel free to submit a Pull Request.
