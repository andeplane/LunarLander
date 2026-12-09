import * as THREE from 'three';
import { EffectComposer } from 'three/addons/postprocessing/EffectComposer.js';
import { RenderPass } from 'three/addons/postprocessing/RenderPass.js';
import { UnrealBloomPass } from 'three/addons/postprocessing/UnrealBloomPass.js';
import { OutputPass } from 'three/addons/postprocessing/OutputPass.js';
import type { ModeManager } from '../modes/ModeManager';
import type { ChunkManager } from '../terrain/ChunkManager';
import type { CelestialSystem } from '../environment/CelestialSystem';
import type { InputManager } from './InputManager';
import type { PhysicsWorld } from '../physics/PhysicsWorld';
import type { TerrainColliderManager } from '../physics/TerrainColliderManager';
import { DEFAULT_PLANET_RADIUS, MAX_PIXEL_RATIO, COMPOSER_MSAA_SAMPLES, MAX_FPS } from './EngineSettings';
import type { CameraConfig } from '../types';
import { exposureForSun } from '../rendering/exposure';
import { ViewAdaptation } from '../rendering/viewAdaptation';
import { SunShadows, type SunShadowFrameState } from '../rendering/SunShadows';

/**
 * Maximum frame delta in seconds. Clamps large deltas (e.g. after
 * tab-backgrounding) so controllers and physics never see huge time jumps.
 */
const MAX_DELTA_TIME = 0.1;

/**
 * Minimum time between ticks, with a small tolerance so that a 60 Hz display
 * whose rAF arrives at 16.6 ms (slightly early due to jitter) is never
 * skipped, while a 120 Hz display's 8.3 ms ticks are skipped every other
 * frame.
 */
const MIN_FRAME_INTERVAL_S = 1 / MAX_FPS - 0.002;

/**
 * Main engine class responsible for:
 * - Renderer setup and initialization
 * - Main render loop with deltaTime tracking
 * - Scene management
 * - FlightController updates
 * - ChunkManager updates
 * - Stats display (FPS, draw calls, triangles)
 */
export class Engine {
  private renderer: THREE.WebGLRenderer;
  private scene: THREE.Scene;
  private camera: THREE.PerspectiveCamera;
  private animationId: number | null = null;
  private modeManager: ModeManager | null = null;
  private chunkManager: ChunkManager | null = null;
  private celestialSystem: CelestialSystem | null = null;
  private inputManager: InputManager | null = null;
  private physicsWorld: PhysicsWorld | null = null;
  private terrainColliderManager: TerrainColliderManager | null = null;
  /** Debug keys (O/I/C) active — disabled while the Lander game runs. */
  private debugKeysEnabled: boolean = true;
  /** Pause state seen last frame, to reset the physics accumulator on resume. */
  private wasPaused: boolean = false;
  
  // Post-processing
  private renderScale = 1;
  private composer: EffectComposer;
  private bloomPass: UnrealBloomPass;
  private outputPass: OutputPass;
  
  // Time tracking
  private clock: THREE.Clock = new THREE.Clock();
  private lastTime: number = 0;
  private deltaTime: number = 0;
  
  // Stats display
  private statsElement: HTMLDivElement | null = null;
  private frameCount: number = 0;
  private fpsUpdateTime: number = 0;
  private currentFPS: number = 0;
  private lastTriangleCount: number | null = null; // null means not yet measured
  private lastDrawCalls: number | null = null; // null means not yet measured
  private lastStatsHTML: string = ''; // Last rendered stats markup (skip DOM writes when unchanged)
  private readonly STATS_UPDATE_INTERVAL_S: number = 0.5; // Update stats display every 500ms

  // Camera state tracking for render optimization
  private previousCameraPosition: THREE.Vector3 = new THREE.Vector3();
  private previousCameraQuaternion: THREE.Quaternion = new THREE.Quaternion();
  private needsRender: boolean = true; // Always render first frame

  // Cascaded sun shadow maps for terrain and rocks
  private sunShadows: SunShadows;
  private sunShadowState: SunShadowFrameState = {
    cameraPosition: new THREE.Vector3(),
    groundHeight: 0,
    sunDirection: new THREE.Vector3(0, 1, 0),
    sunVisible: false,
    terrainRevision: 0,
    nearCasterRevision: 0,
    planetRadius: null,
  };
  
  // Reusable vector for camera direction calculation
  private cameraForward: THREE.Vector3 = new THREE.Vector3();

  // Eye adaptation to the view: darker towards the Sun and Earth, stars wash
  // out while the eye is light adapted (see rendering/viewAdaptation.ts)
  private readonly viewAdaptation = new ViewAdaptation();

  constructor(canvas: HTMLCanvasElement, cameraOptions?: Pick<CameraConfig, 'fov' | 'near' | 'far'>) {
    // Initialize renderer
    // antialias is intentionally off: the scene renders into the composer's
    // offscreen target, so canvas MSAA would only cost memory and a resolve
    // without touching geometry edges. The composer target is multisampled
    // instead (see below).
    this.renderer = new THREE.WebGLRenderer({ canvas, antialias: false });
    this.renderer.setSize(window.innerWidth, window.innerHeight);
    this.renderer.setPixelRatio(Math.min(window.devicePixelRatio, MAX_PIXEL_RATIO));
    this.renderer.toneMapping = THREE.ACESFilmicToneMapping;
    this.renderer.toneMappingExposure = 1.0;

    // Initialize scene
    this.scene = new THREE.Scene();
    this.scene.background = new THREE.Color(0x000000);

    // Initialize camera (frustum values come from CameraConfig in main.ts)
    this.camera = new THREE.PerspectiveCamera(
      cameraOptions?.fov ?? 70,
      window.innerWidth / window.innerHeight,
      cameraOptions?.near ?? 0.1,
      cameraOptions?.far ?? 100000
    );
    this.camera.position.set(0, 100, 200);

    // Initialize post-processing with a multisampled HalfFloat target so
    // geometry edges are anti-aliased before bloom/tone mapping.
    const composerTarget = new THREE.WebGLRenderTarget(
      this.renderer.domElement.width,
      this.renderer.domElement.height,
      { type: THREE.HalfFloatType, samples: COMPOSER_MSAA_SAMPLES }
    );
    this.composer = new EffectComposer(this.renderer, composerTarget);
    // The custom target already uses drawing-buffer pixels.
    this.composer.setPixelRatio(1);
    
    // Render pass - renders the scene
    const renderPass = new RenderPass(this.scene, this.camera);
    this.composer.addPass(renderPass);
    
    // Bloom pass - creates glow effect on bright objects
    const resolution = new THREE.Vector2(window.innerWidth, window.innerHeight);
    this.bloomPass = new UnrealBloomPass(
      resolution,
      0.5,   // strength - intensity of bloom
      0.4,   // radius - spread of bloom
      0.85   // threshold - brightness cutoff for bloom
    );
    this.composer.addPass(this.bloomPass);
    
    // Output pass - applies tone mapping and color space conversion
    this.outputPass = new OutputPass();
    this.composer.addPass(this.outputPass);

    // Render stats (draw calls / triangles) are read from renderer.info right
    // after composer.render(). autoReset must be off because the composer
    // issues multiple internal render calls per frame; we reset manually.
    this.renderer.info.autoReset = false;

    this.sunShadows = new SunShadows(this.renderer);

    // Handle window resize (removable in dispose)
    window.addEventListener('resize', this.handleResize);
    
    // Create stats display
    this.createStatsDisplay();
    
    // Initialize camera tracking state
    this.previousCameraPosition.copy(this.camera.position);
    this.previousCameraQuaternion.copy(this.camera.quaternion);
  }

  /**
   * Create the stats overlay UI
   */
  private createStatsDisplay(): void {
    this.statsElement = document.createElement('div');
    this.statsElement.id = 'stats-display';
    this.statsElement.style.cssText = `
      position: fixed;
      top: 10px;
      left: 10px;
      background: rgba(0, 0, 0, 0.7);
      color: #0f0;
      font-family: 'Monaco', 'Consolas', monospace;
      font-size: 12px;
      padding: 10px;
      border-radius: 4px;
      z-index: 1000;
      pointer-events: none;
      line-height: 1.5;
    `;
    document.body.appendChild(this.statsElement);
  }

  /**
   * Update the stats display.
   * Throttled to the FPS-counter cadence (500ms): the value gathering
   * (including the getHeightAt terrain raycast) and the innerHTML rebuild
   * only run when the display is due for a refresh, and the DOM is only
   * touched when the rendered markup actually changed.
   */
  private updateStatsDisplay(deltaTime: number): void {
    if (!this.statsElement) return;

    // Accumulate FPS counter; skip all display work between refreshes
    this.fpsUpdateTime += deltaTime;
    if (this.fpsUpdateTime < this.STATS_UPDATE_INTERVAL_S) {
      return;
    }
    this.currentFPS = Math.round(this.frameCount / this.fpsUpdateTime);
    this.frameCount = 0;
    this.fpsUpdateTime = 0;

    const chunks = this.chunkManager?.getActiveChunkCount() ?? 0;
    const buildQueue = this.chunkManager?.getBuildQueueLength() ?? 0;
    const busyWorkers = this.chunkManager?.getActiveWorkerCount() ?? 0;
    const totalWorkers = this.chunkManager?.getWorkerCount() ?? 0;
    const idleWorkers = totalWorkers - busyWorkers;
    
    const cameraPos = this.camera.position;
    const terrainHeight = this.chunkManager?.getHeightAt(cameraPos.x, cameraPos.z) ?? null;
    const agl = terrainHeight !== null ? (cameraPos.y - terrainHeight).toFixed(2) : 'N/A';
    const terrainH = terrainHeight !== null ? terrainHeight.toFixed(2) : 'N/A';
    
    // Calculate camera forward direction in world space
    this.camera.getWorldDirection(this.cameraForward);
    
    // Curvature debug info
    const planetRadius = this.celestialSystem?.getPlanetRadius() ?? DEFAULT_PLANET_RADIUS;
    const d = Math.sqrt(cameraPos.x * cameraPos.x + cameraPos.z * cameraPos.z);
    const theta = d / planetRadius;
    const thetaDeg = (theta * 180 / Math.PI).toFixed(1);
    const phi = Math.atan2(cameraPos.z, cameraPos.x);
    const phiDeg = (phi * 180 / Math.PI).toFixed(1);
    
    const statsHTML = `
      <strong>Camera Position</strong><br>
      X: ${cameraPos.x.toFixed(1)}m<br>
      Y: ${cameraPos.y.toFixed(1)}m<br>
      Z: ${cameraPos.z.toFixed(1)}m<br>
      <br>
      <strong>Camera Direction</strong><br>
      X: ${this.cameraForward.x.toFixed(3)}<br>
      Y: ${this.cameraForward.y.toFixed(3)}<br>
      Z: ${this.cameraForward.z.toFixed(3)}<br>
      <br>
      <strong>Curvature</strong><br>
      Distance: ${d.toFixed(1)}m<br>
      θ (tilt): ${thetaDeg}°<br>
      φ (dir): ${phiDeg}°<br>
      Radius: ${planetRadius}m<br>
      <br>
      <strong>Render</strong><br>
      FPS: ${this.currentFPS}<br>
      Draw Calls: ${this.lastDrawCalls !== null ? this.lastDrawCalls : '...'}<br>
      Triangles: ${this.lastTriangleCount !== null ? this.lastTriangleCount.toLocaleString() : '...'}<br>
      <br>
      <strong>Terrain</strong><br>
      Chunks: ${chunks} (queue: ${buildQueue})<br>
      Workers: ${idleWorkers}/${totalWorkers}<br>
      Terrain Y: ${terrainH}m<br>
      AGL: ${agl}m
    `;

    // Only touch the DOM when the content actually changed
    if (statsHTML !== this.lastStatsHTML) {
      this.statsElement.innerHTML = statsHTML;
      this.lastStatsHTML = statsHTML;
    }
  }

  /**
   * Set the mode manager that drives per-frame mode updates
   */
  setModeManager(manager: ModeManager): void {
    this.modeManager = manager;
  }

  /**
   * Set the chunk manager for terrain/rock updates
   */
  setChunkManager(manager: ChunkManager): void {
    this.chunkManager = manager;
    manager.setSunShadows(this.sunShadows.uniforms, this.sunShadows.options.mapSize);
  }

  /**
   * Set the celestial system for sun/Earth updates
   */
  setCelestialSystem(system: CelestialSystem): void {
    this.celestialSystem = system;
  }

  /**
   * Set the input manager for input handling
   */
  setInputManager(manager: InputManager): void {
    this.inputManager = manager;
  }

  /**
   * Set the physics world for physics simulation
   */
  setPhysicsWorld(physics: PhysicsWorld): void {
    this.physicsWorld = physics;
  }

  /**
   * Set the terrain collider manager (called from main.ts after physics init)
   */
  setTerrainColliderManager(manager: TerrainColliderManager): void {
    this.terrainColliderManager = manager;
  }

  /**
   * Enable/disable Engine-level debug keys (O/I/C). LanderMode disables
   * them so game keys can't collide with debug toggles.
   */
  setDebugKeysEnabled(enabled: boolean): void {
    this.debugKeysEnabled = enabled;
  }

  /**
   * Show or hide the stats overlay (hidden in Menu and Lander modes).
   */
  setStatsVisible(visible: boolean): void {
    if (this.statsElement) {
      this.statsElement.style.display = visible ? '' : 'none';
    }
  }

  /**
   * Shared sunlight cascades for vehicle materials.
   */
  getSunShadows(): SunShadows {
    return this.sunShadows;
  }

  getScene(): THREE.Scene {
    return this.scene;
  }

  /**
   * Get the camera
   */
  getCamera(): THREE.PerspectiveCamera {
    return this.camera;
  }

  /**
   * Get the renderer
   */
  getRenderer(): THREE.WebGLRenderer {
    return this.renderer;
  }

  /**
   * Request a render on the next frame
   * Components can call this to trigger a render when they make visual changes
   */
  requestRender(): void {
    this.needsRender = true;
  }

  /**
   * Check if camera has moved since last frame
   * Uses epsilon comparison for position and quaternion dot product for rotation
   */
  private hasCameraChanged(): boolean {
    const POSITION_EPSILON = 0.0001; // meters
    const ROTATION_THRESHOLD = 0.9999; // quaternion dot product threshold
    
    // Check position change
    const positionDelta = this.camera.position.distanceTo(this.previousCameraPosition);
    if (positionDelta > POSITION_EPSILON) {
      return true;
    }
    
    // Check rotation change using quaternion dot product
    // Dot product of identical quaternions is 1.0
    const rotationDot = Math.abs(this.camera.quaternion.dot(this.previousCameraQuaternion));
    if (rotationDot < ROTATION_THRESHOLD) {
      return true;
    }
    
    return false;
  }

  /**
   * Start the render loop
   */
  start(): void {
    this.clock.start();
    this.lastTime = this.clock.getElapsedTime();
    
    const animate = () => {
      this.animationId = requestAnimationFrame(animate);
      
      // Frame cap: on high-refresh displays rAF fires faster than MAX_FPS;
      // skip the tick entirely (lastTime is untouched, so the elapsed time
      // carries over into the next accepted tick).
      const currentTime = this.clock.getElapsedTime();
      if (currentTime - this.lastTime < MIN_FRAME_INTERVAL_S) {
        return;
      }

      // Calculate delta time, clamped to avoid huge jumps after tab-backgrounding
      const deltaTime = Math.min(currentTime - this.lastTime, MAX_DELTA_TIME);
      this.lastTime = currentTime;
      
      this.update(deltaTime);
      this.render();
    };
    animate();
  }

  /**
   * Turn eye adaptation (exposure and star field following the view) on or off.
   */
  /**
   * Adapt straight to the next view instead of easing from the last one
   * (after a camera cut such as a mode switch).
   */
  resetViewAdaptation(): void {
    this.viewAdaptation.reset();
    this.requestRender();
  }

  setViewAdaptationEnabled(enabled: boolean): void {
    if (this.viewAdaptation.enabled === enabled) return;
    this.viewAdaptation.enabled = enabled;
    this.requestRender();
  }

  /**
   * Stop the render loop
   */
  stop(): void {
    if (this.animationId !== null) {
      cancelAnimationFrame(this.animationId);
      this.animationId = null;
    }
  }

  /**
   * Update loop (called every frame)
   */
  private update(deltaTime: number): void {
    this.deltaTime = deltaTime;

    if (this.debugKeysEnabled) {
      // Check for debug toggle (O key)
      if (this.inputManager?.isKeyJustPressed('o') && this.chunkManager) {
        this.chunkManager.toggleDebugMode();
      }

      // Check for chunk distance/LOD debug (I key)
      if (this.inputManager?.isKeyJustPressed('i') && this.chunkManager) {
        this.chunkManager.logChunkDistancesAndLods(this.camera.position);
      }

      // Check for camera position debug (C key)
      if (this.inputManager?.isKeyJustPressed('c')) {
        const pos = this.camera.position;
        this.camera.getWorldDirection(this.cameraForward);

        const positionStr = `Position: (${pos.x.toFixed(2)}, ${pos.y.toFixed(2)}, ${pos.z.toFixed(2)})`;
        const directionStr = `Direction: (${this.cameraForward.x.toFixed(3)}, ${this.cameraForward.y.toFixed(3)}, ${this.cameraForward.z.toFixed(3)})`;
        const copyText = `${positionStr}\n${directionStr}`;

        console.log(positionStr);
        console.log(directionStr);

        // Copy to clipboard
        navigator.clipboard.writeText(copyText).then(() => {
          console.log('Camera position and direction copied to clipboard');
        }).catch((err) => {
          console.error('Failed to copy to clipboard:', err);
        });
      }
    }

    // Pause handling: while paused, freeze mode logic and physics but keep
    // rendering (pause overlays still draw). On resume, drop the physics
    // accumulator so no catch-up burst of steps fires for the paused time.
    const paused = this.modeManager?.isPaused() ?? false;
    if (this.wasPaused && !paused) {
      this.physicsWorld?.resetTimestep();
    }
    this.wasPaused = paused;

    // Update active mode (flight control / lander control / menu drift).
    // ModeManager itself skips the mode update while paused.
    if (this.modeManager) {
      this.modeManager.update(deltaTime);
    }

    // Update chunk manager with camera position
    if (this.chunkManager) {
      this.chunkManager.update(this.camera.position, this.renderer.domElement.height);
    }

    // Update terrain colliders (must happen before physics step)
    if (this.terrainColliderManager) {
      this.terrainColliderManager.update(this.camera.position);
    }

    // Update physics simulation (skipped while paused)
    // If physics objects are moving, request render
    if (!paused && this.physicsWorld?.isReady()) {
      const physicsObjectsMoving = this.physicsWorld.step(deltaTime);
      if (physicsObjectsMoving) {
        this.requestRender();
      }
    }

    // Update celestial system (sun, Earth, curvature)
    if (this.celestialSystem) {
      this.celestialSystem.update(this.camera.position, deltaTime);
      
      // Update sun direction and horizon fade for terrain and rocks
      // Use getSunDirectionForTerrain() which gives direction TO the sun
      if (this.chunkManager) {
        const sunDirection = this.celestialSystem.getSunDirectionForTerrain();
        const sunHorizonFade = this.celestialSystem.getSunHorizonFade();
        this.chunkManager.setSunDirection(sunDirection);
        this.chunkManager.setSunHorizonFade(sunHorizonFade);

        this.camera.getWorldDirection(this.cameraForward);
        const adapted = this.viewAdaptation.update(
          {
            forward: this.cameraForward,
            fovY: THREE.MathUtils.degToRad(this.camera.fov),
            aspect: this.camera.aspect,
            sunDirection,
            sunHorizonFade,
            earthDirection: this.celestialSystem.getEarthDirectionForObserver(),
          },
          deltaTime
        );
        this.celestialSystem.setStarVisibility(adapted.starVisibility);
        const exposure = exposureForSun(sunDirection.y, sunHorizonFade) * adapted.exposureScale;
        // Small steps keep the render going while the eye is still adapting
        if (Math.abs(exposure - this.renderer.toneMappingExposure) > 1e-4) {
          this.renderer.toneMappingExposure = exposure;
          this.requestRender();
        }

        // Decide whether a shadow cascade needs re-rendering this frame
        const shadowState = this.sunShadowState;
        const curvatureOn = this.chunkManager.getMaterial().getParam('enableCurvature');
        shadowState.cameraPosition.copy(this.camera.position);
        shadowState.groundHeight =
          this.chunkManager.getHeightAt(this.camera.position.x, this.camera.position.z) ?? shadowState.groundHeight;
        shadowState.sunDirection.copy(sunDirection);
        shadowState.sunVisible = sunHorizonFade > 0.001;
        shadowState.terrainRevision = this.chunkManager.getTerrainRevision();
        shadowState.nearCasterRevision = this.chunkManager.getNearCasterRevision();
        shadowState.planetRadius = curvatureOn ? this.celestialSystem.getPlanetRadius() : null;
        if (this.sunShadows.plan(shadowState)) {
          this.requestRender();
        }
      }
    }

    // Update input manager (clear just-pressed keys)
    if (this.inputManager) {
      this.inputManager.update();
    }
    
    // Update stats display
    this.updateStatsDisplay(deltaTime);
    
    // Increment frame counter
    this.frameCount++;
  }

  /**
   * Render loop (called every frame)
   */
  private render(): void {
    // Check if camera has moved - skip rendering if unchanged
    const cameraChanged = this.hasCameraChanged();
    if (!this.needsRender && !cameraChanged) {
      return;
    }
    
    // Render with post-processing composer for final output.
    // renderer.info.autoReset is disabled (see constructor), so we reset
    // manually and read the accumulated stats right after composer.render().
    // This avoids the extra full scene render that was previously done into
    // an offscreen target just to collect stats.
    this.renderer.info.reset();
    this.sunShadows.renderPending(this.scene);
    this.composer.render(this.deltaTime);

    // In wireframe mode, Three.js counts lines instead of triangles.
    // We add render.lines / 3 to account for triangles rendered as wireframes.
    this.lastDrawCalls = this.renderer.info.render.calls;
    this.lastTriangleCount = Math.round(this.renderer.info.render.triangles + this.renderer.info.render.lines / 3);


    // Update previous camera state after rendering
    this.previousCameraPosition.copy(this.camera.position);
    this.previousCameraQuaternion.copy(this.camera.quaternion);
    this.needsRender = false;
  }

  setRenderScale(scale: number): void {
    if (scale === this.renderScale) return;
    this.renderScale = scale;
    this.handleResize();
  }

  /**
   * Handle window resize.
   * Arrow function property so the listener can be removed in dispose().
   */
  private handleResize = (): void => {
    const width = window.innerWidth;
    const height = window.innerHeight;

    this.camera.aspect = width / height;
    this.camera.updateProjectionMatrix();
    const ratio = Math.min(window.devicePixelRatio, MAX_PIXEL_RATIO) * this.renderScale;
    if (this.renderer.getPixelRatio() !== ratio) this.renderer.setPixelRatio(ratio);
    this.renderer.setSize(width, height);
    this.composer.setSize(this.renderer.domElement.width, this.renderer.domElement.height);

    // Force re-render after resize
    this.needsRender = true;
  };

  /**
   * Enable or disable post-processing effects (bloom, tone mapping, etc.)
   */
  setPostProcessingEnabled(enabled: boolean): void {
    this.bloomPass.enabled = enabled;
    this.outputPass.enabled = enabled;
    this.needsRender = true;
  }

  /**
   * Cleanup resources
   */
  dispose(): void {
    this.stop();
    window.removeEventListener('resize', this.handleResize);
    if (this.physicsWorld) {
      this.physicsWorld.dispose();
    }
    if (this.chunkManager) {
      this.chunkManager.dispose();
    }
    if (this.celestialSystem) {
      this.celestialSystem.dispose();
    }
    if (this.statsElement) {
      this.statsElement.remove();
    }
    this.sunShadows.dispose();
    this.bloomPass.dispose();
    this.outputPass.dispose();
    this.composer.dispose();
    this.renderer.dispose();
  }
}
