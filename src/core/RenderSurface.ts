import * as THREE from 'three';
import { EffectComposer } from 'three/addons/postprocessing/EffectComposer.js';
import { OutputPass } from 'three/addons/postprocessing/OutputPass.js';
import { RenderPass } from 'three/addons/postprocessing/RenderPass.js';
import { UnrealBloomPass } from 'three/addons/postprocessing/UnrealBloomPass.js';
import { SunShadows } from '../rendering/SunShadows';
import type { CameraConfig } from '../types';
import { COMPOSER_MSAA_SAMPLES, MAX_PIXEL_RATIO } from './EngineSettings';

/** Owns the canvas, postprocessing and shadow resources used to draw a frame. */
export abstract class RenderSurface {
  protected readonly renderer: THREE.WebGLRenderer;
  protected readonly scene: THREE.Scene;
  protected readonly camera: THREE.PerspectiveCamera;
  // Post-processing
  private renderScale = 1;
  private composer: EffectComposer;
  private bloomPass: UnrealBloomPass;
  private outputPass: OutputPass;

  protected lastTriangleCount: number | null = null; // null means not yet measured
  protected lastDrawCalls: number | null = null; // null means not yet measured
  // Camera state tracking for render optimization
  private previousCameraPosition: THREE.Vector3 = new THREE.Vector3();
  private previousCameraQuaternion: THREE.Quaternion = new THREE.Quaternion();
  private needsRender: boolean = true; // Always render first frame

  // Cascaded sun shadow maps for terrain and rocks
  protected readonly sunShadows: SunShadows;
  constructor(
    canvas: HTMLCanvasElement,
    cameraOptions?: Pick<CameraConfig, 'fov' | 'near' | 'far'>
  ) {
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
      0.5, // strength - intensity of bloom
      0.4, // radius - spread of bloom
      0.85 // threshold - brightness cutoff for bloom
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

    // Initialize camera tracking state
    this.previousCameraPosition.copy(this.camera.position);
    this.previousCameraQuaternion.copy(this.camera.quaternion);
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
   * Render loop (called every frame)
   */
  protected render(deltaTime: number): void {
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
    this.composer.render(deltaTime);

    // In wireframe mode, Three.js counts lines instead of triangles.
    // We add render.lines / 3 to account for triangles rendered as wireframes.
    this.lastDrawCalls = this.renderer.info.render.calls;
    this.lastTriangleCount = Math.round(
      this.renderer.info.render.triangles + this.renderer.info.render.lines / 3
    );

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
  protected readonly handleResize = (): void => {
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

  protected disposeRenderer() {
    this.sunShadows.dispose();
    this.bloomPass.dispose();
    this.outputPass.dispose();
    this.composer.dispose();
    this.renderer.dispose();
  }
}
