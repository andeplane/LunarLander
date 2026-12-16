import * as THREE from 'three';
import type { CelestialSystem } from '../environment/CelestialSystem';
import type { ModeManager } from '../modes/ModeManager';
import type { PhysicsWorld } from '../physics/PhysicsWorld';
import type { TerrainColliderManager } from '../physics/TerrainColliderManager';
import { exposureForSun } from '../rendering/exposure';
import type { SunShadowFrameState } from '../rendering/SunShadows';
import { ViewAdaptation } from '../rendering/viewAdaptation';
import type { ChunkManager } from '../terrain/ChunkManager';
import type { CameraConfig } from '../types';
import { DEFAULT_PLANET_RADIUS, MAX_FPS } from './EngineSettings';
import type { InputManager } from './InputManager';
import { RenderSurface } from './RenderSurface';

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

/** Coordinates mode updates, terrain streaming and physics with the frame clock. */
export class Engine extends RenderSurface {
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

  // Time tracking
  private clock: THREE.Clock = new THREE.Clock();
  private lastTime: number = 0;
  // Stats display
  private statsElement: HTMLDivElement | null = null;
  private frameCount: number = 0;
  private fpsUpdateTime: number = 0;
  private currentFPS: number = 0;
  private lastStatsHTML: string = ''; // Last rendered stats markup (skip DOM writes when unchanged)
  private readonly STATS_UPDATE_INTERVAL_S: number = 0.5; // Update stats display every 500ms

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

  constructor(
    canvas: HTMLCanvasElement,
    cameraOptions?: Pick<CameraConfig, 'fov' | 'near' | 'far'>
  ) {
    super(canvas, cameraOptions);
    this.createStatsDisplay();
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
    const thetaDeg = ((theta * 180) / Math.PI).toFixed(1);
    const phi = Math.atan2(cameraPos.z, cameraPos.x);
    const phiDeg = ((phi * 180) / Math.PI).toFixed(1);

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
      this.render(deltaTime);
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

  private handleDebugKeys() {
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
      navigator.clipboard
        .writeText(copyText)
        .then(() => {
          console.log('Camera position and direction copied to clipboard');
        })
        .catch((err) => {
          console.error('Failed to copy to clipboard:', err);
        });
    }
  }
  private updateLighting(deltaTime: number) {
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
          this.chunkManager.getHeightAt(this.camera.position.x, this.camera.position.z) ??
          shadowState.groundHeight;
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
  }
  private update(deltaTime: number) {
    if (this.debugKeysEnabled) this.handleDebugKeys();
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

    this.updateLighting(deltaTime); // Update input manager (clear just-pressed keys)
    if (this.inputManager) {
      this.inputManager.update();
    }

    // Update stats display
    this.updateStatsDisplay(deltaTime);

    // Increment frame counter
    this.frameCount++;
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
    this.disposeRenderer();
  }
}
