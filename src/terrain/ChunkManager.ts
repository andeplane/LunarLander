import { type Camera, type PerspectiveCamera, type Scene, Vector3 } from 'three';
import type { RockManager } from '../environment/RockManager';
import type { SunShadowUniforms } from '../rendering/SunShadows';
import type { CraterGenerationConfig, RockGenerationConfig } from '../types';
import type { Chunk } from './Chunk';
import { ChunkLod, nearbyChunkKeys, viewFovRadians } from './ChunkLod';
import { ChunkRendering } from './ChunkRendering';
import type { ChunkWorkerResult, RockBandResult } from './ChunkWorker';
import { ChunkWorkerPool } from './ChunkWorkerPool';
import { type DigSite, Excavations } from './Excavations';
import { FarTerrain } from './FarTerrain';
import type { LodDetailLevel } from './LodUtils';
import { type PebbleGroundSampler, PebbleSurface } from './PebbleSurface';
import type { TerrainGenerator } from './TerrainGenerator';
import type { TerrainArgs } from './terrain';

/**
 * Configuration for chunk management
 */
export interface ChunkConfig {
  renderDistance: number;
  chunkWidth: number;
  chunkDepth: number;
  /** Resolution levels from highest to lowest, e.g. [512, 256, 128, 64] */
  lodLevels: number[];
  /** Target screen-space triangle size for LOD selection */
  lodDetailLevel: LodDetailLevel;
  /** Debug mode: render wireframe triangles with different color per chunk */
  debugWireframe?: boolean;
  /** Number of terrain generation workers (default: auto-detected from CPU cores, capped at 8) */
  workerCount?: number;
}

/**
 * Number of nearest chunks for which one LOD level *finer* than currently
 * needed is prefetched, so the swap is instant when the camera moves closer.
 *
 * Each finer level has ~4x the vertices of the one below, so prefetching
 * desired-1 for every loaded chunk (the previous behaviour) cost the workers
 * roughly four times the essential build work - and at speed most of those
 * builds were evicted before they were ever displayed. The camera can only
 * move closer to a handful of chunks at a time, so the 3x3 block around it is
 * where the prefetch actually pays off.
 */
const FINER_LOD_PREFETCH_CHUNKS = 9;

/**
 * ChunkManager orchestrates chunk lifecycle, owns the worker pool,
 * and coordinates between TerrainGenerator and RockManager.
 */
export class ChunkManager {
  private readonly excavations = new Excavations();
  private chunks: Map<string, Chunk> = new Map();

  private readonly workers: ChunkWorkerPool;
  private readonly lod: ChunkLod;
  private scene: Scene;
  private config: ChunkConfig;
  private terrainGenerator: TerrainGenerator;
  private streamBoulders = false;
  private rockManager: RockManager;
  private baseTerrainArgs: Omit<TerrainArgs, 'resolution' | 'posX' | 'posZ'>;
  private camera: Camera | null = null;
  private cameraForward: Vector3 = new Vector3();
  private readonly rendering: ChunkRendering;
  private requestRender: () => void;
  /** Bumped whenever the set of visible terrain or rock meshes changes. */
  private terrainRevision: number = 0;
  private pebbleSurface?: PebbleSurface;
  private pebbleShadowRevision = 0;
  private pebbleGroundRevision = 0;
  /** Coarse terrain from the edge of the chunk disc out to the horizon */
  private farTerrain: FarTerrain;

  constructor(
    scene: Scene,
    config: ChunkConfig,
    terrainGenerator: TerrainGenerator,
    rockManager: RockManager,
    rockGenerationConfig: RockGenerationConfig,
    craterGenerationConfig: CraterGenerationConfig,
    requestRender: () => void
  ) {
    this.scene = scene;
    this.config = config;
    this.terrainGenerator = terrainGenerator;
    this.rockManager = rockManager;
    this.requestRender = requestRender;
    this.rendering = new ChunkRendering(config, this.chunks, terrainGenerator, rockManager);

    // Base terrain args (without position/resolution - those are per-request)
    this.baseTerrainArgs = {
      // Noise parameters for lunar terrain
      seed: 0,
      gain: 0.4,
      lacunarity: 2, // Octave wavelengths span ~67m down to ~8m, keeping the surface smooth (craters/rocks add fine detail)
      frequency: 0.015, // Low frequency for broad lunar features
      amplitude: 0.4, // Fine undulation only (~±3 m); rolling ground and massifs come from the relief layer
      altitude: 0.1,
      octaves: 4, // Few octaves for smooth terrain (craters add detail)
      smoothLowerPlanes: 0,

      // Chunk dimensions
      width: config.chunkWidth,
      depth: config.chunkDepth,
      renderDistance: config.renderDistance,

      // Crater generation parameters
      craterSeed: craterGenerationConfig.seed,
      craterDensity: craterGenerationConfig.density,
      craterMinRadius: craterGenerationConfig.minRadius,
      craterMaxRadius: craterGenerationConfig.maxRadius,
      craterPowerLawExponent: craterGenerationConfig.powerLawExponent,
      craterDepthRatio: craterGenerationConfig.depthRatio,
      craterRimHeight: craterGenerationConfig.rimHeight,
      craterRimWidth: craterGenerationConfig.rimWidth,
      craterFloorFlatness: craterGenerationConfig.floorFlatness,
      craterDegradedDepthRatio: craterGenerationConfig.degradedDepthRatio,
      craterFreshnessExponent: craterGenerationConfig.freshnessExponent,
      craterBreakRadius: craterGenerationConfig.breakRadius,
      craterSteepExponent: craterGenerationConfig.steepExponent,
    };

    this.farTerrain = new FarTerrain(this.terrainGenerator.getMaterial(), this.baseTerrainArgs);
    this.scene.add(this.farTerrain.mesh);
    // Near-camera rock meshes (RockManager.updateNearDetail)
    this.scene.add(this.rockManager.getNearDetailRoot());

    this.workers = new ChunkWorkerPool({
      config,
      chunks: this.chunks,
      terrain: this.baseTerrainArgs,
      rockConfig: rockGenerationConfig,
      getLibrarySize: () => this.rockManager.getLibrarySize(),
      onResult: (result, index) => this.handleWorkerResult(result, index),
    });
    this.lod = new ChunkLod(config, this.chunks, terrainGenerator);
  }

  setExcavationDepth(site: DigSite, cut: number): void {
    if (cut > 0) this.excavations.depths.set(site, cut);
    else this.excavations.depths.delete(site);
    const { chunkWidth, chunkDepth, lodLevels } = this.config;
    for (const chunk of this.chunks.values()) {
      const { x, z } = chunk.lod.position;
      if (!this.excavations.touches(site, x, z, chunkWidth, chunkDepth)) continue;
      for (const level of chunk.builtLevels) {
        const mesh = chunk.getTerrainMesh(level);
        if (mesh)
          this.excavations.apply(
            mesh.geometry,
            lodLevels[level],
            x,
            z,
            chunkWidth,
            chunkDepth,
            site,
            cut
          );
      }
      chunk.excavationRevision++;
    }
    this.terrainRevision++;
    this.pebbleGroundRevision++;
    this.requestRender();
  }

  /**
   * Set camera reference for LOD updates
   */
  setCamera(camera: Camera): void {
    this.camera = camera;
    if (!this.streamBoulders && (camera as PerspectiveCamera).isPerspectiveCamera) {
      this.streamBoulders = true;
      // Callers may attach a view after the first terrain results have arrived.
      for (const chunk of this.chunks.values()) {
        for (const level of chunk.builtLevels) chunk.clearRockMeshes(level);
      }
      this.terrainRevision++;
      this.requestRender();
    }
  }

  /**
   * Handle chunk data from worker
   */
  private handleWorkerResult(
    result: ChunkWorkerResult | RockBandResult,
    workerIndex: number
  ): void {
    const chunk = this.workers.finish(workerIndex, result);
    if ('rockBand' in result) {
      if (chunk) {
        chunk.rockFloor = result.rockBand[0];
        for (const mesh of this.rockManager.createRockMeshes(result.rockPlacements)) {
          chunk.addBoulderMesh(mesh);
          if (this.rendering.debugMode) this.rendering.setRockMaterial(mesh, chunk.gridKey);
        }
        if (result.rockPlacements.length) this.terrainRevision++;
      }
      this.requestRender();
    } else if (chunk) {
      // A pruned chunk must not be rebuilt when a stale request completes.
      this.rendering.installTerrainLevel(chunk, result, this.excavations, this.lod, this.camera);
      this.terrainRevision++;
      this.requestRender();
      if (this.rendering.replaceLevelRocks(chunk, result, this.streamBoulders))
        this.requestRender();
    }
    this.workers.dispatchNext(this.streamBoulders);
  }

  toggleDebugMode(): void {
    this.rendering.toggleDebugMode();
    this.requestRender();
  }

  /**
   * Base terrain generation args shared by every chunk request (noise,
   * dimensions, crater params — everything except per-chunk
   * resolution/posX/posZ). Used by the lander mode's terrain height
   * sampler and deterministic rock queries so they can never drift from
   * the meshes the workers build.
   */
  getBaseTerrainArgs(): Omit<TerrainArgs, 'resolution' | 'posX' | 'posZ'> {
    return { ...this.baseTerrainArgs };
  }

  /**
   * Update terrain based on camera position
   */
  update(cameraPosition: Vector3, viewportHeight = window.innerHeight): void {
    if (this.camera) {
      this.camera.getWorldDirection(this.cameraForward);
    }

    // Track the terrain height under the camera so LOD distances measure
    // altitude above the terrain instead of distance to the Y=0 plane
    // (which would bias LOD coarser when flying low over elevated terrain).
    this.lod.setCameraTerrainHeight(this.getHeightAt(cameraPosition.x, cameraPosition.z));

    const camPosInGrid = cameraPosition.clone();
    camPosInGrid.x /= this.config.chunkWidth;
    camPosInGrid.z /= this.config.chunkDepth;
    camPosInGrid.y = 0;

    const renderDistance = Math.floor(this.config.renderDistance);
    const nearbyKeys = nearbyChunkKeys(camPosInGrid, renderDistance);

    if (
      this.farTerrain.update(cameraPosition.x, cameraPosition.z, {
        centerX: camPosInGrid.x,
        centerZ: camPosInGrid.z,
        radius: renderDistance,
      })
    ) {
      this.requestRender();
    }
    const nearbySet = new Set(nearbyKeys);

    this.workers.pruneStale(nearbySet);

    const fovRadians = viewFovRadians(this.camera);
    const screenHeight = window.innerHeight;

    // nearbyKeys is sorted by distance, so the first entries are the chunks
    // the camera is most likely to approach next.
    const finerPrefetchKeys = new Set(nearbyKeys.slice(0, FINER_LOD_PREFETCH_CHUNKS));

    for (const gridKey of nearbyKeys) {
      const desiredLod = this.lod.desiredLevel(gridKey, cameraPosition, fovRadians, screenHeight);

      if (!this.chunks.has(gridKey)) {
        const chunk = this.rendering.createChunk(this.scene, gridKey);
        this.requestRender();
        this.chunks.set(gridKey, chunk);
      }

      this.workers.requestLevels(
        gridKey,
        desiredLod,
        this.lod.collisionLodLevel,
        finerPrefetchKeys.has(gridKey)
      );
    }

    this.workers.prioritize(nearbyKeys, cameraPosition, this.cameraForward);
    this.workers.dispatchNext(this.streamBoulders);

    const focal = viewportHeight / (2 * Math.tan(fovRadians / 2));
    const reach = this.pebbleSurface?.groundReach(focal) ?? 0;
    const visibility = this.lod.updateChunkVisibility(
      cameraPosition,
      fovRadians,
      screenHeight,
      reach
    );
    this.terrainRevision += visibility.lodChanges;
    this.pebbleGroundRevision += visibility.groundChanges;
    if (this.streamBoulders) {
      this.rockManager.getMaterial().setRockCamera(cameraPosition, focal);
      this.workers.prepareRockBand(cameraPosition, focal);
      this.workers.dispatchNext(this.streamBoulders);
    }
    this.rendering.updateRockVisibility(cameraPosition, fovRadians, viewportHeight);
    this.lod.updateEdgeStitching(visibility.chunkLodLevels);
    if (this.pebbleSurface) {
      const changed = this.pebbleSurface.update(
        cameraPosition,
        this.pebbleGroundRevision,
        !this.rendering.debugMode,
        this.camera,
        viewportHeight,
        visibility.minPebbleGround,
        visibility.maxPebbleGround
      );
      if (changed) {
        this.pebbleShadowRevision++;
        this.requestRender();
      }
    }

    this.lod.evictStaleLodLevels(cameraPosition, fovRadians, screenHeight);

    // Update rock material uniforms (curvature)
    this.rendering.updateRockMaterialUniforms(cameraPosition);

    for (const gridKey of this.chunks.keys()) {
      if (!nearbySet.has(gridKey)) {
        this.removeChunk(gridKey);
      }
    }

    // Redraw the rocks right around the camera from finer meshes, once the
    // chunk meshes' visibility and unloading are final for this frame
    if (this.rockManager.updateNearDetail(cameraPosition, fovRadians, viewportHeight)) {
      this.requestRender();
    }
  }

  /**
   * Remove a chunk and clean up its resources
   */
  private removeChunk(gridKey: string): void {
    const chunk = this.chunks.get(gridKey);
    if (!chunk) return;

    if (chunk.pebbleGroundId !== undefined) this.pebbleGroundRevision++;
    chunk.removeFromScene(this.scene);
    chunk.dispose();
    this.terrainRevision++;

    // Clear stitching data
    this.terrainGenerator.clearStitchingData(gridKey);

    this.chunks.delete(gridKey);
  }

  /**
   * Get a chunk by grid key (for physics system)
   */
  getChunk(gridKey: string): Chunk | undefined {
    return this.chunks.get(gridKey);
  }

  /**
   * Get number of active chunks
   */
  getActiveChunkCount(): number {
    return this.chunks.size;
  }

  /**
   * Get total number of workers
   */
  getWorkerCount(): number {
    return this.workers.workerCount;
  }

  /**
   * Get number of workers currently processing chunks
   */
  getActiveWorkerCount(): number {
    return this.workers.activeCount;
  }

  /**
   * Get build queue length
   */
  getBuildQueueLength(): number {
    return this.workers.pendingCount;
  }

  /**
   * Get the height of the terrain at a given world (x, z) coordinate.
   */
  getHeightAt(x: number, z: number): number | null {
    const gridX = Math.round(x / this.config.chunkWidth);
    const gridZ = Math.round(z / this.config.chunkDepth);
    const gridKey = `${gridX},${gridZ}`;

    const chunk = this.chunks.get(gridKey);
    if (!chunk) return null;

    // Use collision LOD mesh if available
    let mesh = chunk.getTerrainMesh(this.lod.collisionLodLevel);
    if (!mesh || !chunk.hasLodLevel(this.lod.collisionLodLevel)) {
      // Fallback: use the finest available LOD mesh so collision queries
      // never run against a coarser mesh than necessary
      for (let i = 0; i < this.config.lodLevels.length; i++) {
        if (chunk.hasLodLevel(i)) {
          mesh = chunk.getTerrainMesh(i);
          break;
        }
      }
      if (!mesh) return null;
    }

    return this.terrainGenerator.raycastHeight(x, z, mesh);
  }

  /**
   * Check if the chunk at the given world position has the maximum LOD level (level 0) available.
   * @param x World X coordinate
   * @param z World Z coordinate
   * @returns true if chunk exists and has max LOD, false otherwise
   */
  hasMaxLodAt(x: number, z: number): boolean {
    const gridX = Math.round(x / this.config.chunkWidth);
    const gridZ = Math.round(z / this.config.chunkDepth);
    const gridKey = `${gridX},${gridZ}`;

    const chunk = this.chunks.get(gridKey);
    if (!chunk) return false;

    // Check if chunk has max LOD (level 0)
    return chunk.hasLodLevel(0);
  }

  /**
   * Debug: Log distance and LOD information for all chunks
   */
  logChunkDistancesAndLods(cameraPosition: Vector3): void {
    if (!this.camera) {
      console.warn('Cannot log chunk distances: camera not set');
      return;
    }

    this.lod.logChunkDistancesAndLods(cameraPosition, this.camera);
  }

  /**
   * Get the terrain material (for UI control)
   */
  getMaterial() {
    return this.terrainGenerator.getMaterial();
  }

  /**
   * Update sun direction for horizon occlusion calculation
   * Should be called each frame with the current sun direction in world space
   * Applies to both terrain and rocks
   *
   * @param direction Sun direction vector (normalized, in world space)
   */
  setSunDirection(direction: Vector3): void {
    this.terrainGenerator.setSunDirection(direction);
    this.rockManager.setSunDirection(direction);
  }

  /**
   * Counter that changes whenever shadow-casting geometry is added, removed
   * or swapped to another LOD level. Lets the sun shadow maps refresh only
   * when their contents can have changed.
   */
  getTerrainRevision(): number {
    return this.terrainRevision;
  }

  getNearCasterRevision(): number {
    return this.pebbleShadowRevision;
  }

  /** Height and slope of the actual visible triangle, including a coarser neighbour during streaming. */
  readonly sampleVisibleGround: PebbleGroundSampler = (x, z, out, offset) =>
    this.lod.sampleVisibleGround(x, z, out, offset);

  enablePebbleRelief(): void {
    if (this.pebbleSurface) return;
    this.pebbleSurface = new PebbleSurface(
      this.terrainGenerator.getMaterial(),
      this.sampleVisibleGround,
      this.requestRender
    );
    this.scene.add(this.pebbleSurface.root);
  }

  /**
   * Make terrain and rocks receive the sun shadow cascades.
   */
  setSunShadows(uniforms: SunShadowUniforms, mapSize: number): void {
    this.terrainGenerator.getMaterial().setSunShadows(uniforms, mapSize);
    this.rockManager.getMaterial().setSunShadows(uniforms, mapSize);
  }

  /**
   * Set sun horizon fade factor
   * Should be called each frame with the current horizon fade (0 = below horizon, 1 = above horizon)
   * Applies to both terrain and rocks
   *
   * @param fade Horizon fade factor (0-1)
   */
  setSunHorizonFade(fade: number): void {
    this.terrainGenerator.setSunHorizonFade(fade);
    this.rockManager.setSunHorizonFade(fade);
  }

  /**
   * Clean up resources
   */
  dispose(): void {
    this.workers.dispose();

    for (const gridKey of this.chunks.keys()) {
      this.removeChunk(gridKey);
    }

    this.chunks.clear();
    this.pebbleSurface?.dispose();
    this.farTerrain.dispose();
    this.terrainGenerator.dispose();
    this.rockManager.dispose();
  }
}
