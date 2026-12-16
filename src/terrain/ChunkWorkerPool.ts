import type { Vector3 } from 'three';
import { ROCK_PREFETCH_PX } from '../environment/rockScreenLod';
import type { RockGenerationConfig } from '../types';
import type { Chunk } from './Chunk';
import type { ChunkConfig } from './ChunkManager';
import { ChunkRequestQueue, type QueuedRequest } from './ChunkRequestQueue';
import type { ChunkWorkerResult, RockBandResult } from './ChunkWorker';
import { parseGridKey } from './LodUtils';
import type { TerrainArgs } from './terrain';

/**
 * Number of chunks that the high-priority worker targets (3x3 grid)
 */
const HP_WORKER_TARGET_CHUNKS = 9;

/**
 * Number of nearest chunks that get Tier 1 priority boost (~5x5 grid)
 */
const NEAREST_CHUNKS_HIGH_PRIORITY = 25;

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

interface WorkerPoolOptions {
  config: ChunkConfig;
  chunks: ReadonlyMap<string, Chunk>;
  terrain: Omit<TerrainArgs, 'resolution' | 'posX' | 'posZ'>;
  rockConfig: RockGenerationConfig;
  getLibrarySize: () => number;
  onResult: (result: ChunkWorkerResult | RockBandResult, workerIndex: number) => void;
}

/** Owns the request queue, the workers and the work currently assigned to them. */
export class ChunkWorkerPool {
  private requestQueue: ChunkRequestQueue;
  private workers: WorkerState[] = [];
  private inFlight: Set<string> = new Set(); // "gridKey:lodLevel"
  private hpWorkerKeys: Set<string> = new Set(); // Nearest 9 chunks for HP worker
  private nextRockBand?: RockBandRequest;

  constructor(private readonly options: WorkerPoolOptions) {
    const { config, onResult } = options;
    this.requestQueue = new ChunkRequestQueue({
      chunkWidth: config.chunkWidth,
      chunkDepth: config.chunkDepth,
    });

    // Use hardwareConcurrency if available, with reasonable defaults and caps
    const defaultWorkerCount =
      typeof navigator !== 'undefined' && navigator.hardwareConcurrency
        ? Math.max(2, Math.min(navigator.hardwareConcurrency - 1, 8)) // Leave 1 core for main thread, cap at 8
        : 3; // Fallback for browsers without hardwareConcurrency

    const count = Math.max(1, config.workerCount ?? defaultWorkerCount);

    for (let i = 0; i < count; i++) {
      const worker = new Worker(new URL('./ChunkWorker.ts', import.meta.url), { type: 'module' });

      worker.onmessage = (e: MessageEvent<ChunkWorkerResult | RockBandResult>) => {
        onResult(e.data, i);
      };

      this.workers.push({
        worker,
        busy: false,
        isHighPriority: i === 0,
      });
    }
  }

  get workerCount(): number {
    return this.workers.length;
  }

  get activeCount(): number {
    return this.workers.filter((w) => w.busy).length;
  }

  get pendingCount(): number {
    return this.requestQueue.length + this.activeCount;
  }

  pruneStale(nearbySet: Set<string>): void {
    this.requestQueue.pruneStale(nearbySet);
  }

  prioritize(nearbyKeys: string[], cameraPosition: Vector3, cameraForward: Vector3): void {
    this.hpWorkerKeys = new Set(nearbyKeys.slice(0, HP_WORKER_TARGET_CHUNKS));

    const nearestHighPriorityKeys = new Set(nearbyKeys.slice(0, NEAREST_CHUNKS_HIGH_PRIORITY));
    const maxLodLevel = this.options.config.lodLevels.length - 1;
    this.requestQueue.sort(cameraPosition, cameraForward, nearestHighPriorityKeys, maxLodLevel);
  }

  requestLevels(
    gridKey: string,
    desiredLod: number,
    collisionLod: number,
    prefetchFiner: boolean
  ): void {
    const coarsestLod = this.options.config.lodLevels.length - 1;
    this.requestChunkLod(gridKey, collisionLod);
    this.requestChunkLod(gridKey, desiredLod);
    this.requestChunkLod(gridKey, coarsestLod);
    if (desiredLod > 0 && prefetchFiner) this.requestChunkLod(gridKey, desiredLod - 1);
    if (desiredLod < coarsestLod) this.requestChunkLod(gridKey, desiredLod + 1);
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

    const chunk = this.options.chunks.get(gridKey);
    if (chunk?.hasLodLevel(lodLevel)) {
      return;
    }

    const [gridX, gridZ] = parseGridKey(gridKey);
    const resolution = this.options.config.lodLevels[lodLevel] ?? this.options.config.lodLevels[0];

    const args: TerrainArgs = {
      ...this.options.terrain,
      resolution,
      posX: gridX * this.options.config.chunkWidth,
      posZ: gridZ * this.options.config.chunkDepth,
    };

    this.requestQueue.add({ gridKey, lodLevel, terrainArgs: args });
  }

  /**
   * Pop queued requests until one is still worth building.
   * Drops requests whose chunk has been pruned or already has the LOD built
   * (e.g. a duplicate queued while the same build was in flight).
   */
  private takeNextValidRequest(isHighPriority: boolean): QueuedRequest | undefined {
    for (;;) {
      const request = isHighPriority
        ? this.requestQueue.shiftMatching(this.hpWorkerKeys, this.inFlight) ||
          this.requestQueue.shiftAny(this.inFlight)
        : this.requestQueue.shiftAny(this.inFlight);

      if (!request) {
        return undefined;
      }

      const chunk = this.options.chunks.get(request.gridKey);
      if (!chunk || chunk.hasLodLevel(request.lodLevel)) {
        continue;
      }

      return request;
    }
  }

  /** Return only the exact chunk for which the rock band was requested. */
  finish(workerIndex: number, result: ChunkWorkerResult | RockBandResult): Chunk | undefined {
    const worker = this.workers[workerIndex];
    worker.busy = false;
    const chunk = this.options.chunks.get(result.gridKey);
    if ('rockBand' in result) {
      const requested = worker.rockRequest?.chunk;
      worker.rockRequest = undefined;
      return chunk === requested ? chunk : undefined;
    }
    const { gridKey, lodLevel } = result;
    const requestKey = `${gridKey}:${lodLevel}`;
    this.inFlight.delete(requestKey);

    return chunk;
  }

  /**
   * Dispatch next highest-priority requests to idle workers
   */
  dispatchNext(streamBoulders: boolean): void {
    for (const workerState of this.workers) {
      if (workerState.busy) {
        continue;
      }

      if (this.nextRockBand) {
        const request = this.nextRockBand;
        this.nextRockBand = undefined;
        if (this.options.chunks.get(request.chunk.gridKey) === request.chunk) {
          workerState.busy = true;
          workerState.rockRequest = request;
          const pos = request.chunk.lod.position;
          workerState.worker.postMessage({
            gridKey: request.chunk.gridKey,
            lodLevel: 0,
            rockBand: request.range,
            rockLibrarySize: this.options.getLibrarySize(),
            rockConfig: this.options.rockConfig,
            terrainArgs: { ...this.options.terrain, posX: pos.x, posZ: pos.z, resolution: 128 },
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
          rockLibrarySize: streamBoulders ? 0 : this.options.getLibrarySize(),
          rockConfig: this.options.rockConfig,
        };

        workerState.worker.postMessage(message);
      }
    }
  }

  /**
   * Extend the nearest incomplete catalogue before its missing rocks become visible.
   */
  prepareRockBand(eye: Vector3, focal: number) {
    if (this.nextRockBand || this.workers.some((w) => w.rockRequest)) return;
    const { minDiameter, maxDiameter, lodMinDiameterScale } = this.options.rockConfig;
    let closest = Infinity;
    for (const chunk of this.options.chunks.values()) {
      if (chunk.rockFloor <= minDiameter) continue;
      const mesh = chunk.getTerrainMesh(chunk.currentLodLevel);
      if (!mesh) continue;
      const { x, z } = chunk.lod.position;
      const heights = mesh.userData.heightRange;
      const distance = Math.hypot(
        Math.max(0, Math.abs(eye.x - x) - this.options.config.chunkWidth / 2),
        heights ? Math.max(0, heights[0] - eye.y, eye.y - heights[1]) : 0,
        Math.max(0, Math.abs(eye.z - z) - this.options.config.chunkDepth / 2)
      );
      if (distance >= closest) continue;
      // Placement can stretch the footprint by up to 12% and a boulder can
      // straddle its chunk boundary. Both corrections favour early streaming.
      const cutoff = ((distance - maxDiameter) * ROCK_PREFETCH_PX) / (focal * 1.12);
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

  dispose() {
    for (const workerState of this.workers) {
      workerState.worker.terminate();
    }
    this.workers = [];
    this.requestQueue.clear();
    this.inFlight.clear();
    this.nextRockBand = undefined;
  }
}
