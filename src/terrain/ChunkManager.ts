import { ROCK_HIDDEN_PX, ROCK_PREFETCH_PX } from '../environment/rockScreenLod';
import { PebbleSurface, type PebbleGroundSampler } from './PebbleSurface';
import type { SunShadowUniforms } from '../rendering/SunShadows';
import { type Scene, Vector3, type Camera, type PerspectiveCamera, type InstancedMesh, MeshBasicMaterial, Color } from 'three';
import { EXCAVATION_RADIUS, Excavations, type DigSite } from './Excavations';
import { Chunk } from './Chunk';
import type { TerrainGenerator } from './TerrainGenerator';
import type { RockManager } from '../environment/RockManager';
import type { TerrainArgs } from './terrain';
import type { ChunkWorkerResult, RockBandResult } from './ChunkWorker';
import type { RockGenerationConfig, CraterGenerationConfig } from '../types';
import {
  getNeighborKeys,
  parseGridKey,
  getDistanceToChunk,
  getLodLevelForScreenSize,
  type LodDetailLevel,
  projectToScreenSpace,
  type NeighborLods
} from './LodUtils';
import { ChunkRequestQueue, type QueuedRequest } from './ChunkRequestQueue';
import { FarTerrain } from './FarTerrain';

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
 * Number of chunks that the high-priority worker targets (3x3 grid)
 */
const HP_WORKER_TARGET_CHUNKS = 9;

/**
 * Number of nearest chunks that get Tier 1 priority boost (~5x5 grid)
 */
const NEAREST_CHUNKS_HIGH_PRIORITY = 25;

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

interface RockBandRequest {
  chunk: Chunk;
  range: [number, number];
}

/** One worker can build a terrain mesh or extend a boulder catalogue. */
interface WorkerState {
  rockRequest?: RockBandRequest;
  worker: Worker;
  busy: boolean;
  isHighPriority: boolean;
}

/**
 * ChunkManager orchestrates chunk lifecycle, owns the worker pool,
 * and coordinates between TerrainGenerator and RockManager.
 */
export class ChunkManager {
  private readonly excavations = new Excavations();
  private chunks: Map<string, Chunk> = new Map();
  private requestQueue: ChunkRequestQueue;
  private workers: WorkerState[] = [];
  private inFlight: Set<string> = new Set(); // "gridKey:lodLevel"
  private hpWorkerKeys: Set<string> = new Set(); // Nearest 9 chunks for HP worker
  private scene: Scene;
  private config: ChunkConfig;
  private terrainGenerator: TerrainGenerator;
  private streamBoulders = false;
  private nextRockBand?: RockBandRequest;
  private rockManager: RockManager;
  private rockGenerationConfig: RockGenerationConfig;
  private baseTerrainArgs: Omit<TerrainArgs, 'resolution' | 'posX' | 'posZ'>;
  private camera: Camera | null = null;
  private cameraForward: Vector3 = new Vector3();
  // Reusable vector for rock bounding sphere world-space center (avoids per-rock allocation)
  private readonly rockWorldCenter: Vector3 = new Vector3();
  private debugMode: boolean = false;
  private collisionLodLevel: number = 0;
  /** Last known terrain height (world Y) under the camera, for LOD distances */
  private cameraTerrainY: number = 0;
  private requestRender: () => void;
  /** Bumped whenever the set of visible terrain or rock meshes changes. */
  private terrainRevision: number = 0;
  private pebbleSurface?: PebbleSurface;
  private pebbleShadowRevision = 0;
  private pebbleGroundRevision = 0;
  private minPebbleGround = Infinity;
  private maxPebbleGround = -Infinity;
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
    this.rockGenerationConfig = rockGenerationConfig;
    this.requestRender = requestRender;
    this.debugMode = config.debugWireframe ?? false;

    // Base terrain args (without position/resolution - those are per-request)
    this.baseTerrainArgs = {
      // Noise parameters for lunar terrain
      seed: 0,
      gain: 0.4,
      lacunarity: 2,               // Octave wavelengths span ~67m down to ~8m, keeping the surface smooth (craters/rocks add fine detail)
      frequency: 0.015,            // Low frequency for broad lunar features
      amplitude: 0.4,              // Fine undulation only (~±3 m); rolling ground and massifs come from the relief layer
      altitude: 0.1,
      octaves: 4,                  // Few octaves for smooth terrain (craters add detail)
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

    this.requestQueue = new ChunkRequestQueue({
      chunkWidth: config.chunkWidth,
      chunkDepth: config.chunkDepth,
    });

    this.farTerrain = new FarTerrain(this.terrainGenerator.getMaterial(), this.baseTerrainArgs);
    this.scene.add(this.farTerrain.mesh);
    // Near-camera rock meshes (RockManager.updateNearDetail)
    this.scene.add(this.rockManager.getNearDetailRoot());

    this.setupWorkers();

    // Identify the LOD level closest to resolution 32 for collision detection
    this.collisionLodLevel = this.findCollisionLodLevel(32);
  }

  setExcavationDepth(site: DigSite, cut: number): number {
    let cellDiagonal = 0;
    if (cut > 0) this.excavations.depths.set(site, cut);
    else this.excavations.depths.delete(site);
    const { chunkWidth, chunkDepth, lodLevels } = this.config;
    for (const chunk of this.chunks.values()) {
      const { x, z } = chunk.lod.position;
      if (!this.excavations.touches(site, x, z, chunkWidth, chunkDepth)) continue;
      for (const level of chunk.builtLevels) {
        const mesh = chunk.getTerrainMesh(level);
        if (mesh) this.excavations.apply(mesh.geometry, lodLevels[level], x, z, chunkWidth, chunkDepth, site, cut);
      }
      const resolution = lodLevels[chunk.currentLodLevel];
      if (resolution) cellDiagonal = Math.max(cellDiagonal, Math.hypot(chunkWidth, chunkDepth) / resolution);
      chunk.excavationRevision++;
    }
    this.terrainRevision++;
    this.pebbleGroundRevision++;
    this.requestRender();
    return EXCAVATION_RADIUS + cellDiagonal;
  }

  /**
   * Find the LOD level index closest to target resolution
   */
  private findCollisionLodLevel(targetResolution: number): number {
    let closestIndex = 0;
    let minDiff = Infinity;

    for (let i = 0; i < this.config.lodLevels.length; i++) {
      const diff = Math.abs(this.config.lodLevels[i] - targetResolution);
      if (diff <= minDiff) {
        minDiff = diff;
        closestIndex = i;
      }
    }
    return closestIndex;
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
   * Compute the distance threshold for a given LOD level.
   */
  private computeLodDistance(lodLevel: number): number {
    if (lodLevel === 0) {
      return 0;
    }

    const finerLodIndex = lodLevel - 1;
    const finerResolution = this.config.lodLevels[finerLodIndex];
    const edgeLength = this.config.chunkWidth / (finerResolution - 1);

    const view = this.camera as PerspectiveCamera | null;
    const fov = view?.isPerspectiveCamera ? view.getEffectiveFOV() : 70;
    const fovRadians = (fov * Math.PI) / 180;
    const screenHeight = window.innerHeight;
    const tanHalfFov = Math.tan(fovRadians / 2);
    const tiltFactor = Math.cos(Math.PI / 12);

    const targetPixels = this.config.lodDetailLevel;
    const distance = (edgeLength * screenHeight * tiltFactor) / (2 * targetPixels * tanHalfFov);

    return distance;
  }

  private setupWorkers(): void {
    // Use hardwareConcurrency if available, with reasonable defaults and caps
    const defaultWorkerCount = typeof navigator !== 'undefined' && navigator.hardwareConcurrency
      ? Math.max(2, Math.min(navigator.hardwareConcurrency - 1, 8)) // Leave 1 core for main thread, cap at 8
      : 3; // Fallback for browsers without hardwareConcurrency
    
    const count = Math.max(1, this.config.workerCount ?? defaultWorkerCount);

    for (let i = 0; i < count; i++) {
      const worker = new Worker(
        new URL('./ChunkWorker.ts', import.meta.url),
        { type: 'module' }
      );

      worker.onmessage = (e: MessageEvent<ChunkWorkerResult | RockBandResult>) => {
        this.handleWorkerResult(e.data, i);
      };

      this.workers.push({
        worker,
        busy: false,
        isHighPriority: i === 0,
      });
    }
  }

  /**
   * Handle chunk data from worker
   */
  private handleWorkerResult(result: ChunkWorkerResult | RockBandResult, workerIndex: number): void {
    const worker = this.workers[workerIndex];
    if ('rockBand' in result) {
      const chunk = worker.rockRequest?.chunk;
      worker.rockRequest = undefined;
      worker.busy = false;
      // A chunk can leave the streaming region and be recreated under the same key.
      if (chunk && this.chunks.get(result.gridKey) === chunk) {
        chunk.rockFloor = result.rockBand[0];
        for (const mesh of this.rockManager.createRockMeshes(result.rockPlacements)) {
          chunk.addBoulderMesh(mesh);
          if (this.debugMode) this.setRockMaterial(mesh, chunk.gridKey);
        }
        if (result.rockPlacements.length) this.terrainRevision++;
      }
      this.requestRender();
      this.dispatchNext();
      return;
    }
    const { gridKey, lodLevel } = result;

    // Worker is no longer busy
    this.workers[workerIndex].busy = false;

    // Clear from in-flight
    const requestKey = `${gridKey}:${lodLevel}`;
    this.inFlight.delete(requestKey);

    // Ignore results for chunks that are no longer wanted (pruned while the
    // build was in flight). Re-creating them here would resurrect zombie
    // chunks that get disposed again on the next update.
    const chunk = this.chunks.get(gridKey);
    if (!chunk) {
      this.dispatchNext();
      return;
    }

    // Create terrain mesh via TerrainGenerator
    const terrainMesh = this.terrainGenerator.createTerrainMesh(result, this.debugMode, gridKey);

    for (const [site, cut] of this.excavations.depths) {
      const { x, z } = chunk.lod.position;
      const { chunkWidth, chunkDepth, lodLevels } = this.config;
      if (this.excavations.touches(site, x, z, chunkWidth, chunkDepth))
        this.excavations.apply(terrainMesh.geometry, lodLevels[lodLevel], x, z, chunkWidth, chunkDepth, site, cut);
    }

    // Store original indices for edge stitching. The same array the geometry
    // wraps is stored: stitching swaps in separately cached index arrays and
    // never mutates this one, so no defensive copy is needed.
    this.terrainGenerator.storeOriginalIndices(gridKey, lodLevel, result.index);

    // Add terrain mesh to chunk
    const distance = this.computeLodDistance(lodLevel);
    chunk.addTerrainMesh(terrainMesh, lodLevel, distance);
    this.terrainRevision++;
    this.requestRender();

    // Replace any existing rock meshes for this LOD level so a repeated
    // result never leaves duplicated rock instances behind
    chunk.clearRockMeshes(lodLevel);

    // Create rock meshes via RockManager (if placements exist)
    if (!this.streamBoulders && result.rockPlacements && result.rockPlacements.length > 0) {
      const rockMeshes = this.rockManager.createRockMeshes(result.rockPlacements);
      for (const rockMesh of rockMeshes) {
        chunk.addRockMesh(rockMesh, lodLevel);
        
        // Apply debug material if debug mode is active
        if (this.debugMode) {
          rockMesh.material = new MeshBasicMaterial({ 
            wireframe: true, 
            color: this.generateChunkColor(gridKey) 
          });
        }
      }
      this.requestRender();
    }

    // Dispatch next request from queue
    this.dispatchNext();
  }

  /**
   * Generate a color from a grid key (for debug visualization)
   */
  private generateChunkColor(gridKey: string): Color {
    let hash = 0;
    for (let i = 0; i < gridKey.length; i++) {
      hash = gridKey.charCodeAt(i) + ((hash << 5) - hash);
    }

    const r = ((hash & 0xFF0000) >> 16) % 200 + 55;
    const g = ((hash & 0x00FF00) >> 8) % 200 + 55;
    const b = (hash & 0x0000FF) % 200 + 55;

    return new Color(r / 255, g / 255, b / 255);
  }

  /**
   * Toggle debug wireframe mode
   */
  toggleDebugMode(): void {
    this.debugMode = !this.debugMode;

    // Update all existing terrain meshes
    for (const [gridKey, chunk] of this.chunks.entries()) {
      for (let lodLevel = 0; lodLevel < chunk.getLodLevelCount(); lodLevel++) {
        const mesh = chunk.getTerrainMesh(lodLevel);
        if (mesh) {
          const oldMaterial = mesh.material;

          // Only dispose debug materials (MeshBasicMaterial), never the shared MoonMaterial
          if (oldMaterial instanceof MeshBasicMaterial) {
            oldMaterial.dispose();
          }

          // Create new material
          mesh.material = this.debugMode
            ? new MeshBasicMaterial({ wireframe: true, color: this.generateChunkColor(gridKey) })
            : this.terrainGenerator.getMaterial();
        }
      }
    }

    for (const [gridKey, chunk] of this.chunks) {
      for (const mesh of chunk.boulders) this.setRockMaterial(mesh, gridKey);
      for (let level = 0; level < chunk.getLodLevelCount(); level++) {
        for (const mesh of chunk.getRockMeshes(level)) this.setRockMaterial(mesh, gridKey);
      }
    }

    console.log(`Debug wireframe mode: ${this.debugMode ? 'ON' : 'OFF'}`);
    this.requestRender();
  }

  private setRockMaterial(mesh: InstancedMesh, gridKey: string) {
    if (mesh.material instanceof MeshBasicMaterial) mesh.material.dispose();
    mesh.material = this.debugMode
      ? new MeshBasicMaterial({ wireframe: true, color: this.generateChunkColor(gridKey) })
      : this.rockManager.getMaterial();
  }

  /**
   * Create a new chunk
   */
  private createChunk(gridKey: string): Chunk {
    const [gridX, gridZ] = parseGridKey(gridKey);
    const worldX = gridX * this.config.chunkWidth;
    const worldZ = gridZ * this.config.chunkDepth;

    const chunk = new Chunk(gridKey, worldX, worldZ, this.config.lodLevels.length);
    chunk.addToScene(this.scene);
    this.requestRender();

    return chunk;
  }

  /**
   * Request a specific LOD level for a chunk (adds to priority queue)
   */
  private requestChunkLod(gridKey: string, lodLevel: number): void {
    if (this.requestQueue.has(gridKey, lodLevel)) {
      return;
    }

    // Already being built by a worker - don't re-queue it
    if (this.inFlight.has(`${gridKey}:${lodLevel}`)) {
      return;
    }

    const chunk = this.chunks.get(gridKey);
    if (chunk?.hasLodLevel(lodLevel)) {
      return;
    }

    const [gridX, gridZ] = parseGridKey(gridKey);
    const resolution = this.config.lodLevels[lodLevel] ?? this.config.lodLevels[0];

    const args: TerrainArgs = {
      ...this.baseTerrainArgs,
      resolution,
      posX: gridX * this.config.chunkWidth,
      posZ: gridZ * this.config.chunkDepth,
    };

    this.requestQueue.add({ gridKey, lodLevel, terrainArgs: args });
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
   * Pop queued requests until one is still worth building.
   * Drops requests whose chunk has been pruned or already has the LOD built
   * (e.g. a duplicate queued while the same build was in flight).
   */
  private takeNextValidRequest(isHighPriority: boolean): QueuedRequest | undefined {
    for (;;) {
      const request = isHighPriority
        ? this.requestQueue.shiftMatching(this.hpWorkerKeys, this.inFlight) || this.requestQueue.shiftAny(this.inFlight)
        : this.requestQueue.shiftAny(this.inFlight);

      if (!request) {
        return undefined;
      }

      const chunk = this.chunks.get(request.gridKey);
      if (!chunk || chunk.hasLodLevel(request.lodLevel)) {
        continue;
      }

      return request;
    }
  }

  /**
   * Dispatch next highest-priority requests to idle workers
   */
  private dispatchNext(): void {
    for (const workerState of this.workers) {
      if (workerState.busy) {
        continue;
      }

      if (this.nextRockBand) {
        const request = this.nextRockBand;
        this.nextRockBand = undefined;
        if (this.chunks.get(request.chunk.gridKey) === request.chunk) {
          workerState.busy = true;
          workerState.rockRequest = request;
          const pos = request.chunk.lod.position;
          workerState.worker.postMessage({
            gridKey: request.chunk.gridKey,
            lodLevel: 0,
            rockBand: request.range,
            rockLibrarySize: this.rockManager.getLibrarySize(),
            rockConfig: this.rockGenerationConfig,
            terrainArgs: { ...this.baseTerrainArgs, posX: pos.x, posZ: pos.z, resolution: 128 },
          });
          continue;
        }
      }
      const request = this.takeNextValidRequest(workerState.isHighPriority);

      if (request) {
        const key = `${request.gridKey}:${request.lodLevel}`;
        this.inFlight.add(key);
        workerState.busy = true;

        const message = {
          terrainArgs: request.terrainArgs,
          gridKey: request.gridKey,
          lodLevel: request.lodLevel,
          rockLibrarySize: this.streamBoulders ? 0 : this.rockManager.getLibrarySize(),
          rockConfig: this.rockGenerationConfig,
        };

        workerState.worker.postMessage(message);
      }
    }
  }

  private getNearbyChunkPositionKeys(center: Vector3, radius: number): string[] {
    const keys: { key: string; distance: number }[] = [];
    const cx = Math.round(center.x);
    const cz = Math.round(center.z);
    const r = Math.ceil(radius);

    for (let x = cx - r; x <= cx + r; x++) {
      for (let z = cz - r; z <= cz + r; z++) {
        const dx = x - center.x;
        const dz = z - center.z;
        const distance = Math.sqrt(dx * dx + dz * dz);
        if (distance <= radius) {
          keys.push({ key: `${x},${z}`, distance });
        }
      }
    }
    keys.sort((a, b) => a.distance - b.distance);
    return keys.map((k) => k.key);
  }

  /**
   * Determine which LOD level a chunk should use based on screen-space triangle size.
   */
  private getLodLevelForChunkOptimized(
    gridKey: string,
    cameraWorldPos: Vector3,
    fovRadians: number,
    screenHeight: number
  ): number {
    const [gridX, gridZ] = parseGridKey(gridKey);
    const distance = getDistanceToChunk(
      cameraWorldPos.x,
      cameraWorldPos.y,
      cameraWorldPos.z,
      gridX,
      gridZ,
      this.config.chunkWidth,
      this.config.chunkDepth,
      this.cameraTerrainY
    );

    return getLodLevelForScreenSize(
      distance,
      this.config.lodLevels,
      this.config.chunkWidth,
      fovRadians,
      screenHeight,
      this.config.lodDetailLevel
    );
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
    // Keeps the last known height while the chunk under the camera loads.
    const terrainY = this.getHeightAt(cameraPosition.x, cameraPosition.z);
    if (terrainY !== null) {
      this.cameraTerrainY = terrainY;
    }

    const camPosInGrid = cameraPosition.clone();
    camPosInGrid.x /= this.config.chunkWidth;
    camPosInGrid.z /= this.config.chunkDepth;
    camPosInGrid.y = 0;

    const renderDistance = Math.floor(this.config.renderDistance);
    const nearbyKeys = this.getNearbyChunkPositionKeys(camPosInGrid, renderDistance);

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

    this.requestQueue.pruneStale(nearbySet);

    const view = this.camera as PerspectiveCamera | null;
    const fov = view?.isPerspectiveCamera ? view.getEffectiveFOV() : 70;
    const fovRadians = (fov * Math.PI) / 180;
    const screenHeight = window.innerHeight;

    // nearbyKeys is sorted by distance, so the first entries are the chunks
    // the camera is most likely to approach next.
    const finerPrefetchKeys = new Set(nearbyKeys.slice(0, FINER_LOD_PREFETCH_CHUNKS));

    for (const gridKey of nearbyKeys) {
      const desiredLod = this.getLodLevelForChunkOptimized(
        gridKey,
        cameraPosition,
        fovRadians,
        screenHeight
      );

      if (!this.chunks.has(gridKey)) {
        const chunk = this.createChunk(gridKey);
        this.chunks.set(gridKey, chunk);
      }

      const chunk = this.chunks.get(gridKey);
      if (!chunk) {
        continue; // Skip if chunk creation failed
      }

      if (!chunk.hasLodLevel(this.collisionLodLevel)) {
        this.requestChunkLod(gridKey, this.collisionLodLevel);
      }

      if (!chunk.hasLodLevel(desiredLod)) {
        this.requestChunkLod(gridKey, desiredLod);
      }

      const coarsestLod = this.config.lodLevels.length - 1;
      if (!chunk.hasLodLevel(coarsestLod)) {
        this.requestChunkLod(gridKey, coarsestLod);
      }

      if (
        desiredLod > 0 &&
        finerPrefetchKeys.has(gridKey) &&
        !chunk.hasLodLevel(desiredLod - 1)
      ) {
        this.requestChunkLod(gridKey, desiredLod - 1);
      }
      if (desiredLod < this.config.lodLevels.length - 1 && !chunk.hasLodLevel(desiredLod + 1)) {
        this.requestChunkLod(gridKey, desiredLod + 1);
      }
    }

    this.hpWorkerKeys = new Set(nearbyKeys.slice(0, HP_WORKER_TARGET_CHUNKS));

    const nearestHighPriorityKeys = new Set(nearbyKeys.slice(0, NEAREST_CHUNKS_HIGH_PRIORITY));
    const maxLodLevel = this.config.lodLevels.length - 1;
    this.requestQueue.sort(cameraPosition, this.cameraForward, nearestHighPriorityKeys, maxLodLevel);

    this.dispatchNext();

    const focal = viewportHeight / (2 * Math.tan(fovRadians / 2));
    const reach = this.pebbleSurface?.groundReach(focal) ?? 0;
    const chunkLodLevels = this.updateChunkVisibility(cameraPosition, fovRadians, screenHeight, reach);
    if (this.streamBoulders) {
      this.rockManager.getMaterial().setRockCamera(cameraPosition, focal);
      this.prepareRockBand(cameraPosition, focal);
      this.dispatchNext();
    }
    this.updateRockVisibility(cameraPosition, fovRadians, viewportHeight);
    this.updateEdgeStitching(chunkLodLevels);
    if (this.pebbleSurface) {
      const changed = this.pebbleSurface.update(
        cameraPosition,
        this.pebbleGroundRevision,
        !this.debugMode,
        this.camera,
        viewportHeight,
        this.minPebbleGround,
        this.maxPebbleGround
      );
      if (changed) {
        this.pebbleShadowRevision++;
        this.requestRender();
      }
    }

    this.evictStaleLodLevels(cameraPosition, fovRadians, screenHeight);

    // Update rock material uniforms (curvature)
    this.updateRockMaterialUniforms(cameraPosition);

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
   * Update rock material uniforms per-frame for curvature.
   * Syncs enableCurvature and planetRadius from terrain material.
   * Note: cameraPosition is automatically provided by Three.js.
   */
  private updateRockMaterialUniforms(cameraPosition: Vector3): void {
    const rockMaterial = this.rockManager.getMaterial();

    // Sync curvature settings from terrain material
    const terrainMaterial = this.terrainGenerator.getMaterial();
    const enableCurvature = terrainMaterial.getParam('enableCurvature');
    const planetRadius = terrainMaterial.getParam('planetRadius');

    rockMaterial.setParam('enableCurvature', enableCurvature);
    rockMaterial.setParam('planetRadius', planetRadius);

    // Tighten per-mesh culling bounds from the actual camera distance
    // (the curvature drop the shader applies depends on it). Only the active
    // terrain mesh of each chunk is drawn, so only it needs a tight sphere.
    this.rockManager.updateCullingBounds(cameraPosition);
    for (const chunk of this.chunks.values()) {
      const terrainMesh = chunk.getTerrainMesh(chunk.currentLodLevel);
      if (terrainMesh) {
        this.terrainGenerator.updateCullingBounds(terrainMesh, cameraPosition);
      }
    }
  }

  /**
   * Update mesh visibility for all chunks.
   */
  private updateChunkVisibility(
    cameraPosition: Vector3,
    fovRadians: number,
    screenHeight: number,
    pebbleReach: number
  ): Map<string, number> {
    const chunkLodLevels = new Map<string, number>();
    this.minPebbleGround = Infinity;
    this.maxPebbleGround = -Infinity;

    for (const [gridKey, chunk] of this.chunks.entries()) {
      const desiredLod = this.getLodLevelForChunkOptimized(
        gridKey,
        cameraPosition,
        fovRadians,
        screenHeight
      );

      const actualLod = chunk.findBestAvailableLod(desiredLod);
      if (chunk.currentLodLevel !== actualLod) this.terrainRevision++;
      chunk.setLodLevel(actualLod);
      const mesh = chunk.getTerrainMesh(actualLod);
      const near =
        pebbleReach > 0 &&
        Math.abs(cameraPosition.x - chunk.lod.position.x) <= pebbleReach + this.config.chunkWidth / 2 &&
        Math.abs(cameraPosition.z - chunk.lod.position.z) <= pebbleReach + this.config.chunkDepth / 2;
      const groundId = near ? mesh?.id : undefined;
      if (chunk.pebbleGroundId !== groundId) {
        chunk.pebbleGroundId = groundId;
        this.pebbleGroundRevision++;
      }
      if (near && mesh) {
        const bounds = mesh.userData.heightRange;
        this.minPebbleGround = Math.min(this.minPebbleGround, bounds?.[0] ?? -Infinity);
        this.maxPebbleGround = Math.max(this.maxPebbleGround, bounds?.[1] ?? Infinity);
      }
      chunkLodLevels.set(gridKey, actualLod);
    }

    return chunkLodLevels;
  }

  /**
   * Extend the nearest incomplete catalogue before its missing rocks become visible.
   */
  private prepareRockBand(eye: Vector3, focal: number) {
    if (this.nextRockBand || this.workers.some(w => w.rockRequest)) return;
    const { minDiameter, maxDiameter, lodMinDiameterScale } = this.rockGenerationConfig;
    let closest = Infinity;
    for (const chunk of this.chunks.values()) {
      if (chunk.rockFloor <= minDiameter) continue;
      const mesh = chunk.getTerrainMesh(chunk.currentLodLevel);
      if (!mesh) continue;
      const { x, z } = chunk.lod.position;
      const heights = mesh.userData.heightRange;
      const distance = Math.hypot(
        Math.max(0, Math.abs(eye.x - x) - this.config.chunkWidth / 2),
        heights ? Math.max(0, heights[0] - eye.y, eye.y - heights[1]) : 0,
        Math.max(0, Math.abs(eye.z - z) - this.config.chunkDepth / 2)
      );
      if (distance >= closest) continue;
      // Placement can stretch the footprint by up to 12% and a boulder can
      // straddle its chunk boundary. Both corrections favour early streaming.
      const cutoff = (distance - maxDiameter) * ROCK_PREFETCH_PX / (focal * 1.12);
      if (cutoff >= Math.min(chunk.rockFloor, maxDiameter)) continue;
      let floor = minDiameter;
      for (const scale of lodMinDiameterScale) {
        const size = scale * minDiameter;
        if (size <= cutoff) floor = Math.max(floor, size);
      }
      if (floor >= chunk.rockFloor) continue;
      closest = distance;
      this.nextRockBand = { chunk, range: [floor, chunk.rockFloor] };
    }
  }

  /**
   * Skip a catalogue batch only after its largest possible footprint is below the fade cutoff.
   * The vertex shader handles each instance within a visible batch.
   */
  private updateRockVisibility(
    cameraPosition: Vector3,
    fovRadians: number,
    screenHeight: number
  ): void {
    const minScreenSize = this.config.lodDetailLevel;
    const focal = screenHeight / (2 * Math.tan(fovRadians / 2));

    for (const chunk of this.chunks.values()) {
      for (const mesh of chunk.boulders) {
        // LOD uses placement coordinates; the frustum sphere includes the camera-relative curvature drop.
        const sphere = mesh.userData.placementBounds ?? mesh.boundingSphere;
        if (!sphere) continue;
        this.rockWorldCenter.copy(sphere.center).add(chunk.lod.position).sub(cameraPosition);
        const reach = mesh.userData.maxRockDiameter * focal / ROCK_HIDDEN_PX + sphere.radius;
        mesh.visible = this.rockWorldCenter.lengthSq() <= reach * reach;
      }
      // Only the active LOD level's rocks can be visible; Chunk.setLodLevel()
      // has already hidden every other level's rock meshes.
      for (const rockMesh of chunk.getRockMeshes(chunk.currentLodLevel)) {
        // Ensure bounding sphere is computed
        if (!rockMesh.boundingSphere) {
          rockMesh.computeBoundingSphere();
        }

        if (!rockMesh.boundingSphere) {
          // No bounding sphere available, hide the mesh
          rockMesh.visible = false;
          continue;
        }

        // Transform bounding sphere center to world space (reusable vector)
        const worldCenter = this.rockWorldCenter
          .copy(rockMesh.boundingSphere.center)
          .applyMatrix4(rockMesh.matrixWorld);

        // Calculate distance from camera to bounding sphere center in world space
        const dx = cameraPosition.x - worldCenter.x;
        const dy = cameraPosition.y - worldCenter.y;
        const dz = cameraPosition.z - worldCenter.z;
        const distance = Math.sqrt(dx * dx + dy * dy + dz * dz);

        // Calculate screen space size of bounding sphere diameter
        const diameter = rockMesh.boundingSphere.radius * 2;
        const screenSize = projectToScreenSpace(diameter, distance, fovRadians, screenHeight);

        // Show rock if bounding sphere diameter is >= threshold
        rockMesh.visible = screenSize >= minScreenSize;
      }
    }
  }

  /**
   * Update edge stitching for chunks that have LOD mismatches with neighbors.
   */
  private updateEdgeStitching(chunkLodLevels: Map<string, number>): void {
    for (const [gridKey, chunk] of this.chunks.entries()) {
      const myLod = chunk.currentLodLevel;
      const [gridX, gridZ] = parseGridKey(gridKey);
      const neighbors = getNeighborKeys(gridX, gridZ);

      const neighborLods: NeighborLods = {
        north: chunkLodLevels.get(neighbors.north) ?? myLod,
        south: chunkLodLevels.get(neighbors.south) ?? myLod,
        east: chunkLodLevels.get(neighbors.east) ?? myLod,
        west: chunkLodLevels.get(neighbors.west) ?? myLod,
      };

      const mesh = chunk.getTerrainMesh(myLod);
      if (mesh) {
        this.terrainGenerator.applyEdgeStitching(
          gridKey,
          mesh,
          myLod,
          neighborLods,
          this.config.lodLevels
        );
      }
    }
  }

  /**
   * Evict built LOD levels that are no longer needed, freeing GPU memory.
   *
   * For each chunk, a retained set of levels is kept and everything else is
   * disposed:
   * - desired level and desired±1 (matches what update() prefetches)
   * - the currently displayed level (never evict a visible mesh)
   * - the collision LOD level (getHeightAt relies on it)
   * - the coarsest level (cheap, always-available fallback)
   *
   * Evicted levels are rebuilt on demand if the camera comes back.
   */
  private evictStaleLodLevels(
    cameraPosition: Vector3,
    fovRadians: number,
    screenHeight: number
  ): void {
    const coarsestLod = this.config.lodLevels.length - 1;

    for (const [gridKey, chunk] of this.chunks.entries()) {
      const desiredLod = this.getLodLevelForChunkOptimized(
        gridKey,
        cameraPosition,
        fovRadians,
        screenHeight
      );

      const retained = new Set<number>([
        desiredLod,
        desiredLod - 1,
        desiredLod + 1,
        chunk.currentLodLevel,
        this.collisionLodLevel,
        coarsestLod,
      ]);

      // Copy: removeLodLevel mutates builtLevels while we iterate
      for (const lodLevel of [...chunk.builtLevels]) {
        if (retained.has(lodLevel)) {
          continue;
        }

        chunk.removeLodLevel(lodLevel);
        this.terrainGenerator.clearStitchingData(gridKey, lodLevel);
      }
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
    return this.workers.length;
  }

  /**
   * Get number of workers currently processing chunks
   */
  getActiveWorkerCount(): number {
    return this.workers.filter(w => w.busy).length;
  }

  /**
   * Get build queue length
   */
  getBuildQueueLength(): number {
    return this.requestQueue.length + this.getActiveWorkerCount();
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
    let mesh = chunk.getTerrainMesh(this.collisionLodLevel);
    if (!mesh || !chunk.hasLodLevel(this.collisionLodLevel)) {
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

    const view = this.camera as PerspectiveCamera | null;
    const fov = view?.isPerspectiveCamera ? view.getEffectiveFOV() : 70;
    const fovRadians = (fov * Math.PI) / 180;
    const screenHeight = window.innerHeight;

    const chunkData: Array<{
      gridKey: string;
      distance: number;
      desiredLod: number;
      currentLod: number;
    }> = [];

    for (const [gridKey, chunk] of this.chunks.entries()) {
      const [gridX, gridZ] = parseGridKey(gridKey);

      const distance = getDistanceToChunk(
        cameraPosition.x,
        cameraPosition.y,
        cameraPosition.z,
        gridX,
        gridZ,
        this.config.chunkWidth,
        this.config.chunkDepth,
        this.cameraTerrainY
      );

      const desiredLod = this.getLodLevelForChunkOptimized(
        gridKey,
        cameraPosition,
        fovRadians,
        screenHeight
      );

      chunkData.push({
        gridKey,
        distance,
        desiredLod,
        currentLod: chunk.currentLodLevel,
      });
    }

    chunkData.sort((a, b) => a.distance - b.distance);

    console.log('=== Chunk Distance & LOD Debug ===');
    console.log('Grid Key | Distance (m) | Desired LOD | Current LOD | Match');
    console.log('---------|--------------|-------------|-------------|------');

    for (const data of chunkData) {
      const match = data.desiredLod === data.currentLod ? '✓' : '✗';
      const matchColor = data.desiredLod === data.currentLod ? '' : 'color: orange';
      console.log(
        `%c${data.gridKey.padEnd(9)} | ${data.distance.toFixed(2).padStart(12)} | ${String(data.desiredLod).padStart(11)} | ${String(data.currentLod).padStart(11)} | ${match}`,
        matchColor
      );
    }

    const mismatches = chunkData.filter(d => d.desiredLod !== d.currentLod);
    console.log(`\nTotal chunks: ${chunkData.length}`);
    console.log(`Mismatches: ${mismatches.length}`);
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
  readonly sampleVisibleGround: PebbleGroundSampler = (x, z, out, offset) => {
    const { chunkWidth, chunkDepth, lodLevels } = this.config;
    const gridX = Math.round(x / chunkWidth),
      gridZ = Math.round(z / chunkDepth);
    const chunk = this.chunks.get(`${gridX},${gridZ}`);
    if (!chunk) return false;
    const mesh = chunk.getTerrainMesh(chunk.currentLodLevel);
    if (!mesh) return false;
    const res = lodLevels[chunk.currentLodLevel];
    const u = Math.max(0, Math.min(res, (x / chunkWidth - gridX + 0.5) * res));
    const v = Math.max(0, Math.min(res, (z / chunkDepth - gridZ + 0.5) * res));
    const ix = Math.min(res - 1, Math.floor(u)),
      iz = Math.min(res - 1, Math.floor(v));
    const fx = u - ix,
      fz = v - iz,
      a = iz * (res + 1) + ix;
    const position = mesh.geometry.getAttribute('position');
    const right = position.getY(a + 1),
      below = position.getY(a + res + 1);
    let riseX: number, riseZ: number, height: number;
    if (fx + fz <= 1) {
      const corner = position.getY(a);
      riseX = right - corner;
      riseZ = below - corner;
      height = corner + fx * riseX + fz * riseZ;
    } else {
      const corner = position.getY(a + res + 2);
      riseX = corner - below;
      riseZ = corner - right;
      height = corner - (1 - fx) * riseX - (1 - fz) * riseZ;
    }
    out[offset] = (-riseX * res) / chunkWidth;
    out[offset + 1] = 1;
    out[offset + 2] = (-riseZ * res) / chunkDepth;
    out[offset + 3] = height;
    return true;
  };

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
    for (const workerState of this.workers) {
      workerState.worker.terminate();
    }
    this.workers = [];

    for (const gridKey of this.chunks.keys()) {
      this.removeChunk(gridKey);
    }

    this.chunks.clear();
    this.requestQueue.clear();
    this.inFlight.clear();
    this.pebbleSurface?.dispose();
    this.farTerrain.dispose();
    this.terrainGenerator.dispose();
    this.rockManager.dispose();
  }
}
