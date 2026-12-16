import { FlightController } from './camera/FlightController';
import { Engine } from './core/Engine';
import { InputManager } from './core/InputManager';
import { BallManager } from './physics/BallManager';
import { PhysicsWorld } from './physics/PhysicsWorld';
import { TerrainColliderManager } from './physics/TerrainColliderManager';
import { createModes } from './setupModes';
import { cameraConfig, createSky, createWorld } from './setupWorld';
import type { MoonMaterial, MoonMaterialParams } from './shaders/MoonMaterial';
import { LoadingManager } from './ui/LoadingManager';
import { TouchControls } from './ui/TouchControls';
import { isTouchDevice } from './utils/mobile';

/**
 * Main entry point for Quiet Moon
 * Initializes the Three.js scene and starts the render loop
 */

// Get canvas element
const app = document.querySelector<HTMLDivElement>('#app');
if (!app) {
  throw new Error('Could not find #app element');
}
const canvas = document.createElement('canvas');
app.appendChild(canvas);

// Initialize loading manager early
const loadingManager = new LoadingManager();
// Track: surface-high-detail + skybox + 4 Earth textures
loadingManager.registerTextures(5);

// Initialize engine (camera frustum comes from cameraConfig)
const engine = new Engine(canvas, cameraConfig);
// Debug stats stay hidden until Explore mode is entered (onModeChange below)
engine.setStatsVisible(false);

// Initialize input manager
const inputManager = new InputManager();

const world = createWorld(engine);
const { chunkConfig, terrainGenerator, rockManager, chunkManager } = world;
// Initialize flight controller with chunk manager
const flightController = new FlightController(
  engine.getCamera(),
  inputManager,
  cameraConfig,
  chunkManager
);

// Set input manager in engine
engine.setInputManager(inputManager);

// Initialize touch controls early so modes can toggle their visibility
// (touch-capable devices only); hidden until Explore mode is entered
let touchControls: TouchControls | null = null;
if (isTouchDevice()) {
  touchControls = new TouchControls(inputManager);
  touchControls.setFlightController(flightController);
  touchControls.setVisible(false);
}

const { modeManager, menuMode, exploreMode, roverMode, huntMode, landerMode, setDrivingColliders } =
  createModes({
    engine,
    inputManager,
    flightController,
    canvas,
    touchControls,
    world,
    setShaderPanelVisible: (visible) => shaderUI.setVisible(visible),
  });
// Show the main menu once loading completes
loadingManager.setOnComplete(() => {
  modeManager.switchTo(menuMode);
});

// Initialize physics system (async)
const physicsWorld = new PhysicsWorld();
physicsWorld
  .initialize()
  .then(() => {
    console.log('[Physics] Rapier initialized');

    // Create terrain collider manager
    const terrainColliderManager = new TerrainColliderManager(
      physicsWorld.getWorld(),
      chunkManager,
      chunkConfig.chunkWidth,
      chunkConfig.chunkDepth,
      chunkConfig.lodLevels,
      { physicsRange: 2 }
    );

    setDrivingColliders(terrainColliderManager);

    // Create ball manager
    const ballManager = new BallManager(
      physicsWorld.getWorld(),
      engine.getScene(),
      {
        ballRadius: 0.3,
        shootSpeed: 20,
        maxBalls: 100,
        restitution: 0.7,
        friction: 0.3,
        ballColor: 0xff4444,
      },
      // Height sampler: prevents balls from spawning beneath the terrain
      (x, z) => chunkManager.getHeightAt(x, z)
    );

    // Wire up physics system
    physicsWorld.setTerrainColliderManager(terrainColliderManager);
    physicsWorld.addPhysicsStepListener(ballManager);
    engine.setPhysicsWorld(physicsWorld);
    engine.setTerrainColliderManager(terrainColliderManager);

    // Late injection into modes (they exist before physics is ready)
    exploreMode.setBallManager(ballManager);
    roverMode.setPhysics(physicsWorld);
    huntMode.setPhysics(physicsWorld);
    landerMode.setPhysics(physicsWorld, ballManager);

    console.log('[Physics] Physics system ready. Press Space to shoot balls (Explore mode).');
  })
  .catch((err) => {
    roverMode.reportPhysicsFailure();
    huntMode.reportPhysicsFailure();
    console.error('[Physics] Failed to initialize:', err);
  });

// Set initial camera position above terrain
const initialX = -3;
const initialZ = 8;
const terrainHeight = chunkManager.getHeightAt(initialX, initialZ);
if (terrainHeight !== null) {
  engine
    .getCamera()
    .position.set(initialX, terrainHeight + cameraConfig.minAltitudeAGL + 5, initialZ); // Start 5m above min altitude
} else {
  engine.getCamera().position.set(initialX, 4, initialZ); // Fallback height
}
engine.getCamera().rotation.x -= 0.4;
engine.getCamera().rotation.y -= 0.2;
engine.getCamera().rotation.z -= 0.06;

// Force initial render after camera position is set
engine.requestRender();

const { celestialSystem, shaderUI } = createSky(engine, loadingManager, chunkManager);

// Start the render loop
engine.start();

// Poll for chunk readiness (check every frame until nearest chunk has max LOD)
const checkChunkReady = () => {
  if (loadingManager.isLoadingComplete()) {
    return; // Already complete, stop checking
  }

  const camera = engine.getCamera();
  const cameraX = camera.position.x;
  const cameraZ = camera.position.z;

  // Check if chunk at camera position has max LOD (level 0)
  if (chunkManager.hasMaxLodAt(cameraX, cameraZ)) {
    loadingManager.onChunkReady();
  }

  // Continue checking until loading is complete
  requestAnimationFrame(checkChunkReady);
};

// Start checking for chunk readiness after a brief delay to allow initial chunk generation
setTimeout(() => {
  checkChunkReady();
}, 100);

// Expose for debugging (access via window.debug in console)
interface DebugWindow extends Window {
  debug?: {
    engine: typeof engine;
    getTerrainMaterial: () => MoonMaterial;
    getRockMaterial: () => MoonMaterial;
    setDebugMode: (mode: number) => void;
    render: () => void;
    celestialSystem: typeof celestialSystem;
    chunkManager: typeof chunkManager;
    flightController: typeof flightController;
  };
}
// Wrap a live material's setParam to auto-trigger re-render and keep the GUI
// in sync. Idempotent: materials are wrapped at most once, so repeated
// window.debug.get*Material() calls don't nest wrappers without bound.
const debugWrappedMaterials = new WeakSet<MoonMaterial>();
const wrapMaterialForDebug = (mat: MoonMaterial): MoonMaterial => {
  if (debugWrappedMaterials.has(mat)) {
    return mat;
  }
  debugWrappedMaterials.add(mat);
  const originalSetParam = mat.setParam.bind(mat);
  mat.setParam = <K extends keyof MoonMaterialParams>(key: K, value: MoonMaterialParams[K]) => {
    originalSetParam(key, value);
    engine.requestRender();
    // Reflect console tweaks in the shader GUI sliders
    shaderUI.refreshDisplay();
  };
  return mat;
};

(window as DebugWindow).debug = {
  engine,
  getTerrainMaterial: () => wrapMaterialForDebug(terrainGenerator.getMaterial()),
  getRockMaterial: () => wrapMaterialForDebug(rockManager.getMaterial()),
  setDebugMode: (mode: number) => {
    terrainGenerator.getMaterial().setParam('debugMode', mode);
    rockManager.getMaterial().setParam('debugMode', mode);
    // Disable all post-processing in debug mode (bloom, tone mapping wash out colors)
    engine.setPostProcessingEnabled(mode === 0);
    engine.requestRender();
    console.log(`Debug mode set to ${mode}`);
    console.log(
      'Modes: 0=normal, 1=meshNormal, 2=detailNormal, 3=sunVisibility, 4=albedo, 5=lighting'
    );
  },
  render: () => engine.requestRender(),
  celestialSystem,
  chunkManager,
  flightController,
};
console.log('Debug: window.debug.setDebugMode(1-5) to visualize shader values');

// Handle cleanup on page unload
window.addEventListener('beforeunload', () => {
  shaderUI.dispose();
  if (touchControls) {
    touchControls.dispose();
  }
  engine.dispose();
});

// Log instructions to console
if (isTouchDevice()) {
  console.log('Quiet Moon - Mobile Controls:');
  console.log('  Left joystick - Move forward/backward/strafe');
  console.log('  Right side drag - Look around');
  console.log('  Up/Down buttons - Move up/down');
  console.log('  Speed button (top right) - Tap to cycle speed');
  console.log('  O - Toggle debug wireframe (shows LOD chunks)');
  console.log('  Space - Shoot ball (Explore mode)');
} else {
  console.log('Quiet Moon - Desktop Controls:');
  console.log('  Click to enable mouse look');
  console.log('  W/S - Forward/Backward');
  console.log('  A/D - Strafe Left/Right');
  console.log('  Q - Down | E - Up');
  console.log('  Shift - Hold for speed boost (3x faster)');
  console.log('  Mouse - Look around');
  console.log('  Scroll - Adjust speed');
  console.log('  Escape - Pause');
  console.log('  O - Toggle debug wireframe (shows LOD chunks)');
  console.log('  Space - Shoot ball (Explore mode)');
}

// Expose setCameraPosition to window for debugging
(
  window as unknown as { setCameraPosition: (x: number, y: number, z: number) => void }
).setCameraPosition = (x: number, y: number, z: number) => {
  if (modeManager.getActiveMode() === landerMode) {
    console.warn(
      'setCameraPosition is disabled in Lander mode (camera is driven by the lander rig)'
    );
    return;
  }
  engine.getCamera().position.set(x, y, z);
  flightController.syncFromCamera();
  console.log(`Camera position set to: (${x}, ${y}, ${z})`);
};

// Print current camera position command
const cam = engine.getCamera();
console.log(
  `setCameraPosition(${cam.position.x.toFixed(1)}, ${cam.position.y.toFixed(1)}, ${cam.position.z.toFixed(1)})`
);
console.log('Use setCameraPosition(x, y, z) in console to set camera position');
