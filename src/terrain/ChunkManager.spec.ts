import {
  BoxGeometry,
  BufferGeometry,
  Group,
  InstancedMesh,
  Mesh,
  MeshBasicMaterial,
  PerspectiveCamera,
  PlaneGeometry,
  Vector3,
} from 'three';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { RockManager } from '../environment/RockManager';
import type { CraterGenerationConfig, RockGenerationConfig } from '../types';
import { type ChunkConfig, ChunkManager } from './ChunkManager';
import type { ChunkWorkerResult, RockBandResult, RockPlacement } from './ChunkWorker';
import { LodDetailLevel } from './LodUtils';
import type { TerrainGenerator } from './TerrainGenerator';

/**
 * Message posted to a chunk worker (subset relevant for these tests)
 */
interface PostedMessage {
  gridKey: string;
  lodLevel: number;
  terrainArgs: { resolution: number };
  rockBand?: [number, number];
}

/**
 * Fake worker that records posted messages so tests can complete builds
 * deterministically by firing onmessage.
 */
class FakeWorker {
  static instances: FakeWorker[] = [];

  onmessage: ((e: MessageEvent<ChunkWorkerResult | RockBandResult>) => void) | null = null;
  posted: PostedMessage[] = [];
  pending: PostedMessage[] = [];

  constructor() {
    FakeWorker.instances.push(this);
  }

  postMessage(msg: PostedMessage): void {
    this.posted.push(msg);
    this.pending.push(msg);
  }

  terminate(): void {
    // no-op
  }

  emitResult(result: ChunkWorkerResult | RockBandResult): void {
    this.onmessage?.({ data: result } as MessageEvent<ChunkWorkerResult | RockBandResult>);
  }
}

function makeResult(
  { gridKey, lodLevel, terrainArgs: { resolution } }: PostedMessage,
  rockPlacements: RockPlacement[] = []
): ChunkWorkerResult {
  return {
    positions: new Float32Array(9),
    normals: new Float32Array(9),
    index: new Uint32Array(3),
    rockPlacements,
    gridKey,
    lodLevel,
    resolution,
  };
}

/** Complete all pending worker builds (including any dispatched as a result). */
function drainWorkers(): void {
  let progress = true;
  while (progress) {
    progress = false;
    for (const worker of FakeWorker.instances) {
      while (worker.pending.length > 0) {
        const msg = worker.pending.shift();
        if (!msg) break;
        worker.emitResult(makeResult(msg));
        progress = true;
      }
    }
  }
}

function allPostedKeys(): string[] {
  return FakeWorker.instances.flatMap((w) =>
    w.posted.map((msg) => `${msg.gridKey}:${msg.lodLevel}`)
  );
}

function handleWorkerResult(manager: ChunkManager, result: ChunkWorkerResult): void {
  (
    manager as unknown as {
      handleWorkerResult(result: ChunkWorkerResult, workerIndex: number): void;
    }
  ).handleWorkerResult(result, 0);
}

function finishPendingBuilds(manager: ChunkManager, origin: Vector3) {
  // Complete the in-flight builds one at a time, interleaved with updates,
  // so any stale queued duplicate would get a chance to dispatch.
  let safety = 100;
  while (safety-- > 0) {
    const worker = FakeWorker.instances.find((w) => w.pending.length > 0);
    if (!worker) break;
    const msg = worker.pending.shift();
    if (!msg) continue;
    worker.emitResult(makeResult(msg));
    manager.update(origin);
  }
}

const PREFETCH_COUNT = 9;
function rankLoadedChunks(manager: ChunkManager) {
  // Rank loaded chunks by distance from the camera, as update() does
  const chunks = (manager as unknown as { chunks: Map<string, unknown> }).chunks;
  const ranked = [...chunks.keys()]
    .map((key) => {
      const [gx, gz] = key.split(',').map(Number);
      return { key, d: Math.hypot(gx, gz) };
    })
    .sort((a, b) => a.d - b.d);

  return ranked;
}

function prefetchStats(manager: ChunkManager, origin: Vector3) {
  const posted = new Set(allPostedKeys());
  const desiredFor = (
    manager as unknown as {
      getLodLevelForChunkOptimized(key: string, cam: Vector3, fov: number, h: number): number;
    }
  ).getLodLevelForChunkOptimized.bind(manager);
  const fovRadians = (70 * Math.PI) / 180;

  const ranked = rankLoadedChunks(manager);
  const nearest = new Set(ranked.slice(0, PREFETCH_COUNT).map((r) => r.key));

  let nearCandidates = 0;
  let nearPrefetched = 0;
  let farPrefetched = 0;
  for (const { key } of ranked) {
    const desired = desiredFor(key, origin, fovRadians, window.innerHeight);
    if (desired === 0) continue;
    const finer = `${key}:${desired - 1}`;
    if (nearest.has(key)) {
      nearCandidates++;
      if (posted.has(finer)) nearPrefetched++;
    } else if (posted.has(finer)) {
      farPrefetched++;
    }
  }

  return { chunkCount: ranked.length, nearPrefetched, nearCandidates, farPrefetched };
}

function sendBoulder(worker: FakeWorker, minDiameter: number) {
  let job = worker.pending.shift();
  while (job && !job.rockBand) {
    worker.emitResult(makeResult(job));
    job = worker.pending.shift();
  }
  expect(job?.rockBand).toEqual([minDiameter, Infinity]);
  if (!job?.rockBand) throw Error('missing rock band');
  const placement = rockPlacement(4);
  worker.emitResult({ gridKey: job.gridKey, rockBand: job.rockBand, rockPlacements: [placement] });

  return job.gridKey;
}

function checkBoulderAcrossLodChanges(manager: ChunkManager, gridKey: string) {
  const chunk = manager.getChunk(gridKey);
  const mesh = chunk?.boulders[0];
  expect(mesh).toBeDefined();
  if (!mesh) throw Error('missing boulder mesh');
  const dispose = vi.spyOn(mesh, 'dispose');
  for (const level of [0, 2, 1]) chunk?.setLodLevel(level);
  chunk?.removeLodLevel(1);
  expect(mesh?.parent).toBe(chunk?.lod);
  expect(dispose).not.toHaveBeenCalled();

  return dispose;
}

function requireChunk(manager: ChunkManager) {
  const chunk = manager.getChunk('0,0');
  expect(chunk).toBeDefined();
  if (!chunk) throw Error('missing origin chunk');
  return chunk;
}

const LOD_LEVELS = [64, 32, 16, 8];
function completeOrigin(manager: ChunkManager) {
  for (const level of LOD_LEVELS.keys()) {
    handleWorkerResult(manager, originResult(level));
  }
}

function rockPlacement(tier: number): RockPlacement {
  return { prototypeId: 0, tier, matrices: new Float32Array(16), colors: new Float32Array(3) };
}

function prepareBoulderCamera(manager: ChunkManager) {
  const camera = new PerspectiveCamera(70, 1, 0.1, 10000);
  // Even the four-metre rocks are subpixel at this range until the camera zooms.
  camera.position.set(0, 6000, 0);
  camera.lookAt(0, 0, 0);
  manager.setCamera(camera);
  const update = () => manager.update(camera.position, 360);
  update();
  drainWorkers();
  update();
  const worker = FakeWorker.instances[0];
  expect(worker.posted.some((message) => message.rockBand)).toBe(false);

  return { camera, worker, update };
}

function loadOriginRocks(manager: ChunkManager) {
  manager.update(new Vector3(0, 50, 0));

  const placements: RockPlacement[] = [rockPlacement(0)];
  handleWorkerResult(manager, originResult(1, placements));

  const chunk = manager.getChunk('0,0');
  const rockMesh = chunk?.getRockMeshes(1)[0];
  expect(rockMesh).toBeDefined();

  if (!rockMesh) throw Error('missing rock mesh');
  return rockMesh;
}

function trackFineMesh(manager: ChunkManager) {
  // Near camera: desired LOD is 0
  manager.update(new Vector3(0, 50, 0));

  completeOrigin(manager);

  const chunk = requireChunk(manager);

  const fineMesh = chunk.getTerrainMesh(0);
  expect(fineMesh).not.toBeNull();
  if (!fineMesh) throw Error('missing fine mesh');
  const disposeSpy = vi.spyOn(fineMesh.geometry, 'dispose');

  return { chunk, fineMesh, disposeSpy };
}

function originResult(level: number, placements: RockPlacement[] = []) {
  return makeResult(
    { gridKey: '0,0', lodLevel: level, terrainArgs: { resolution: LOD_LEVELS[level] } },
    placements
  );
}
describe(ChunkManager.name, () => {
  const rockConfig: RockGenerationConfig = {
    minDiameter: 0.5,
    maxDiameter: 4,
    densityConstant: 0.01,
    powerLawExponent: -2.5,
    lodMinDiameterScale: [1, 1, 1],
  };

  const craterConfig: CraterGenerationConfig = {
    seed: 1,
    density: 1,
    minRadius: 1,
    maxRadius: 10,
    powerLawExponent: -2.4,
    depthRatio: 0.2,
    rimHeight: 0.04,
    rimWidth: 0.1,
    floorFlatness: 0.3,
  };

  const sharedRockGeometry = new BoxGeometry(1, 1, 1);

  let scene: { add: ReturnType<typeof vi.fn>; remove: ReturnType<typeof vi.fn> };
  let terrainMeshesByKey: Map<string, Mesh>;
  let raycastHeight: ReturnType<typeof vi.fn>;
  let terrainGenerator: TerrainGenerator;
  let rockManager: RockManager;
  let nearRoot: Group;
  let updateNearDetail: ReturnType<typeof vi.fn<(...args: [Vector3, number, number]) => boolean>>;

  beforeEach(() => {
    FakeWorker.instances = [];
    vi.stubGlobal('Worker', FakeWorker);
    vi.stubGlobal('window', { innerHeight: 1080 });

    scene = { add: vi.fn(), remove: vi.fn() };

    terrainMeshesByKey = new Map();
    raycastHeight = vi.fn(() => 42);

    const fakeMaterial = {
      getParam: vi.fn(() => 0),
      setParam: vi.fn(),
      setRockCamera: vi.fn(),
    };

    terrainGenerator = {
      createTerrainMesh: vi.fn((result: ChunkWorkerResult) => {
        const mesh = new Mesh(new BufferGeometry(), new MeshBasicMaterial());
        mesh.userData.heightRange = [0, 0];
        terrainMeshesByKey.set(`${result.gridKey}:${result.lodLevel}`, mesh);
        return mesh;
      }),
      storeOriginalIndices: vi.fn(),
      updateCullingBounds: vi.fn(),
      applyEdgeStitching: vi.fn(),
      clearStitchingData: vi.fn(),
      raycastHeight,
      getMaterial: vi.fn(() => fakeMaterial),
      setSunDirection: vi.fn(),
      setSunHorizonFade: vi.fn(),
      dispose: vi.fn(),
    } as unknown as TerrainGenerator;

    nearRoot = new Group();
    updateNearDetail = vi.fn<(...args: [Vector3, number, number]) => boolean>(() => false);
    rockManager = {
      createRockMeshes: vi.fn((placements: RockPlacement[]) =>
        placements.map(() => new InstancedMesh(sharedRockGeometry, new MeshBasicMaterial(), 1))
      ),
      getLibrarySize: vi.fn(() => 1),
      getMaterial: vi.fn(() => fakeMaterial),
      setSunDirection: vi.fn(),
      setSunHorizonFade: vi.fn(),
      updateCullingBounds: vi.fn(),
      updateNearDetail,
      getNearDetailRoot: vi.fn(() => nearRoot),
      dispose: vi.fn(),
    } as unknown as RockManager;
  });

  afterEach(() => {
    vi.unstubAllGlobals();
  });

  function createManager(
    configOverrides: Partial<ChunkConfig> = {},
    requestRender: () => void = vi.fn()
  ): ChunkManager {
    const config: ChunkConfig = {
      renderDistance: 1,
      chunkWidth: 100,
      chunkDepth: 100,
      lodLevels: [64, 32],
      lodDetailLevel: LodDetailLevel.Balanced,
      workerCount: 2,
      ...configOverrides,
    };

    return new ChunkManager(
      scene as never,
      config,
      terrainGenerator,
      rockManager,
      rockConfig,
      craterConfig,
      requestRender
    );
  }

  describe('near-camera rock detail', () => {
    it('adds the near-detail root to the scene once', () => {
      createManager();
      expect(scene.add).toHaveBeenCalledWith(nearRoot);
    });

    it('refines rocks after every update with the view, and renders when that changed anything', () => {
      const requestRender = vi.fn();
      const manager = createManager({}, requestRender);
      const origin = new Vector3(0, 50, 0);
      manager.update(origin);
      drainWorkers();
      manager.update(origin);
      expect(updateNearDetail).toHaveBeenLastCalledWith(origin, (70 * Math.PI) / 180, 1080);

      requestRender.mockClear();
      manager.update(origin);
      const unchanged = requestRender.mock.calls.length;
      updateNearDetail.mockReturnValueOnce(true);
      requestRender.mockClear();
      manager.update(origin);
      expect(requestRender.mock.calls.length).toBe(unchanged + 1);
    });
  });

  describe('request/dispatch lifecycle', () => {
    it('never dispatches the same chunk LOD build twice', () => {
      const manager = createManager();
      const origin = new Vector3(0, 50, 0);

      // First update queues and dispatches builds; second update runs while
      // those builds are still in flight and must not re-queue them.
      manager.update(origin);
      manager.update(origin);

      // Completing builds triggers dispatch of anything still queued
      // (including duplicates under the old behavior).
      drainWorkers();

      manager.update(origin);
      drainWorkers();

      const keys = allPostedKeys();
      expect(keys.length).toBeGreaterThan(0);
      expect(new Set(keys).size).toBe(keys.length);
    });

    it('does not dispatch queued requests whose LOD was already built', () => {
      const manager = createManager();
      const origin = new Vector3(0, 50, 0);

      manager.update(origin);

      finishPendingBuilds(manager, origin);

      const keys = allPostedKeys();
      expect(new Set(keys).size).toBe(keys.length);
    });

    it('prefetches one finer LOD level only for the nearest chunks', () => {
      const manager = createManager({ renderDistance: 3, lodLevels: [...LOD_LEVELS] });
      const origin = new Vector3(0, 50, 0);

      manager.update(origin);
      drainWorkers();
      manager.update(origin);
      drainWorkers();

      const { chunkCount, nearPrefetched, nearCandidates, farPrefetched } = prefetchStats(
        manager,
        origin
      );
      expect(chunkCount).toBeGreaterThan(PREFETCH_COUNT);
      expect(farPrefetched).toBe(0);
      expect(nearPrefetched).toBe(nearCandidates);
    });
  });

  describe('zombie chunks', () => {
    it('ignores worker results for chunks that were pruned while in flight', () => {
      const manager = createManager();

      manager.update(new Vector3(0, 50, 0));
      expect(manager.getChunk('0,0')).toBeDefined();

      const staleBuilds = FakeWorker.instances.flatMap((w) => w.pending.splice(0));
      expect(staleBuilds.length).toBeGreaterThan(0);

      // Move far away so the original chunks are removed
      manager.update(new Vector3(10000, 50, 0));
      expect(manager.getChunk('0,0')).toBeUndefined();
      const chunkCountAfterMove = manager.getActiveChunkCount();

      // Stale results arrive after pruning - they must not resurrect chunks
      for (const [i, msg] of staleBuilds.entries()) {
        FakeWorker.instances[i % FakeWorker.instances.length].emitResult(makeResult(msg));
      }

      expect(manager.getChunk('0,0')).toBeUndefined();
      expect(manager.getActiveChunkCount()).toBe(chunkCountAfterMove);
    });
  });

  function createDigSite() {
    vi.mocked(terrainGenerator.createTerrainMesh).mockImplementation(
      ({ resolution }) =>
        new Mesh(new PlaneGeometry(100, 100, resolution, resolution).rotateX(-Math.PI / 2))
    );
    const manager = createManager();
    const eye = new Vector3(0, 4, 0);
    const site = { x: 0, z: 0 };
    const ground = new Float32Array(4);
    const height = () => {
      expect(manager.sampleVisibleGround(site.x, site.z, ground, 0)).toBe(true);
      return ground[3];
    };

    const load = () => {
      manager.update(eye);
      handleWorkerResult(manager, originResult(0));
    };
    return { manager, site, height, load };
  }
  describe('worker results', () => {
    it('preserves a dig across chunk eviction and restores untouched ground on exit', () => {
      const { manager, site, height, load } = createDigSite();
      load();
      manager.setExcavationDepth(site, 0.96);
      expect(height()).toBeCloseTo(-0.96);
      manager.update(new Vector3(10000, 50, 0));
      expect(manager.getChunk('0,0')).toBeUndefined();
      load();
      expect(height()).toBeCloseTo(-0.96);
      manager.setExcavationDepth(site, 0);
      expect(height()).toBeCloseTo(0);
    });

    it('stores the worker index array for stitching without copying it', () => {
      const manager = createManager();
      manager.update(new Vector3(0, 50, 0));

      const result = originResult(1);
      handleWorkerResult(manager, result);

      expect(terrainGenerator.storeOriginalIndices).toHaveBeenCalledWith('0,0', 1, result.index);
      const storedIndex = vi.mocked(terrainGenerator.storeOriginalIndices).mock.calls[0][2];
      expect(storedIndex).toBe(result.index);
    });
  });

  describe('rock meshes', () => {
    it('streams boulders on zoom and keeps them through a terrain switch and eviction', () => {
      const manager = createManager({ renderDistance: 0, workerCount: 1, lodLevels: [64, 32, 16] });
      const { camera, worker, update } = prepareBoulderCamera(manager);

      camera.zoom = 8;
      camera.updateProjectionMatrix();
      update();

      const gridKey = sendBoulder(worker, rockConfig.minDiameter);
      const dispose = checkBoulderAcrossLodChanges(manager, gridKey);

      camera.position.x = 100000;
      update();
      expect(dispose).toHaveBeenCalledTimes(1);
      expect(manager.getChunk(gridKey)).toBeUndefined();
      manager.dispose();
    });

    it('does not duplicate rock meshes when a LOD result is applied twice', () => {
      const manager = createManager();
      manager.update(new Vector3(0, 50, 0));

      const placements: RockPlacement[] = [rockPlacement(0)];

      handleWorkerResult(manager, originResult(1, placements));
      handleWorkerResult(manager, originResult(1, placements));

      const chunk = manager.getChunk('0,0');
      expect(chunk).toBeDefined();
      const rockMeshes = chunk?.getRockMeshes(1) ?? [];
      expect(rockMeshes.length).toBe(1);

      // The replaced mesh must also be gone from the rendered LOD group
      const rockChildren = chunk?.lod.children.filter((c) => c instanceof InstancedMesh) ?? [];
      expect(rockChildren.length).toBe(1);
      expect(rockChildren[0]).toBe(rockMeshes[0]);
    });

    it('disposes rock instance buffers but never the shared prototype geometry when a chunk is pruned', () => {
      const manager = createManager();
      const rockMesh = loadOriginRocks(manager);

      const meshDispose = vi.spyOn(rockMesh, 'dispose');
      const geometryDispose = vi.spyOn(sharedRockGeometry, 'dispose');

      // Move far away so the chunk is pruned and disposed
      manager.update(new Vector3(10000, 50, 0));
      expect(manager.getChunk('0,0')).toBeUndefined();

      expect(meshDispose).toHaveBeenCalledTimes(1);
      expect(geometryDispose).not.toHaveBeenCalled();

      geometryDispose.mockRestore();
    });
  });

  describe('LOD eviction', () => {
    it('evicts fine LOD levels outside the retained set when the camera recedes', () => {
      // lodLevels [64, 32, 16, 8]: collision LOD = 1 (closest to 32), coarsest = 3
      const manager = createManager({ lodLevels: [...LOD_LEVELS] });

      const { chunk, fineMesh, disposeSpy } = trackFineMesh(manager);

      // Far camera (high above): desired LOD becomes coarsest (3).
      // Retained set = {desired-1=2, desired=3, current=3, collision=1, coarsest=3}
      // so level 0 must be evicted.
      manager.update(new Vector3(0, 100000, 0));

      expect(chunk.hasLodLevel(0)).toBe(false);
      expect(chunk.getTerrainMesh(0)).toBeNull();
      expect(disposeSpy).toHaveBeenCalled();
      expect(chunk.lod.children).not.toContain(fineMesh);
      expect(chunk.lod.levels.some((level) => level.object === fineMesh)).toBe(false);

      // Per-level stitching data for the evicted level is dropped
      expect(terrainGenerator.clearStitchingData).toHaveBeenCalledWith('0,0', 0);

      // Retained levels survive: collision (1), desired-1 (2), coarsest/current (3)
      expect(chunk.hasLodLevel(1)).toBe(true);
      expect(chunk.hasLodLevel(2)).toBe(true);
      expect(chunk.hasLodLevel(3)).toBe(true);
    });

    it('disposes rock instance meshes of evicted LOD levels', () => {
      const manager = createManager({ lodLevels: [...LOD_LEVELS] });
      manager.update(new Vector3(0, 50, 0));

      const placements: RockPlacement[] = [rockPlacement(0)];
      handleWorkerResult(manager, originResult(0, placements));
      handleWorkerResult(manager, originResult(3));

      const chunk = requireChunk(manager);

      const rockMesh = chunk.getRockMeshes(0)[0];
      expect(rockMesh).toBeDefined();
      const rockDisposeSpy = vi.spyOn(rockMesh, 'dispose');

      manager.update(new Vector3(0, 100000, 0));

      expect(chunk.getRockMeshes(0).length).toBe(0);
      expect(rockDisposeSpy).toHaveBeenCalled();
      expect(chunk.lod.children).not.toContain(rockMesh);
    });

    it('never evicts the currently displayed LOD level', () => {
      const manager = createManager({ lodLevels: [...LOD_LEVELS] });
      manager.update(new Vector3(0, 50, 0));

      // Only the finest level is built; it stays the best available (and thus
      // displayed) mesh even when the desired LOD becomes the coarsest.
      handleWorkerResult(manager, originResult(0));

      manager.update(new Vector3(0, 100000, 0));

      const chunk = requireChunk(manager);

      expect(chunk.hasLodLevel(0)).toBe(true);
      expect(chunk.getTerrainMesh(0)?.visible).toBe(true);
    });

    it('keeps collision LOD available for getHeightAt after eviction', () => {
      const manager = createManager({ lodLevels: [...LOD_LEVELS] });
      manager.update(new Vector3(0, 50, 0));

      handleWorkerResult(manager, originResult(0));
      handleWorkerResult(manager, originResult(1));
      handleWorkerResult(manager, originResult(3));

      manager.update(new Vector3(0, 100000, 0));

      const height = manager.getHeightAt(0, 0);
      expect(height).toBe(42);
      expect(raycastHeight).toHaveBeenCalledWith(0, 0, terrainMeshesByKey.get('0,0:1'));
    });

    it('re-requests an evicted level when the camera comes back', () => {
      const manager = createManager({ lodLevels: [...LOD_LEVELS] });
      manager.update(new Vector3(0, 50, 0));

      completeOrigin(manager);

      // Recede: level 0 evicted
      manager.update(new Vector3(0, 100000, 0));
      const chunk = manager.getChunk('0,0');
      expect(chunk?.hasLodLevel(0)).toBe(false);

      // Return: level 0 is desired again and must be re-requested
      manager.update(new Vector3(0, 50, 0));
      drainWorkers();

      expect(chunk?.hasLodLevel(0)).toBe(true);
    });
  });

  describe('getHeightAt', () => {
    it('falls back to the finest available LOD mesh when collision LOD is missing', () => {
      // lodLevels [64, 32, 16]: collision LOD is index 1 (closest to 32)
      const manager = createManager({ lodLevels: [64, 32, 16] });
      manager.update(new Vector3(0, 50, 0));

      // Build only LODs 0 (finest) and 2 (coarsest); collision LOD 1 missing
      handleWorkerResult(manager, originResult(0));
      handleWorkerResult(manager, originResult(2));

      const height = manager.getHeightAt(0, 0);

      expect(height).toBe(42);
      expect(raycastHeight).toHaveBeenCalledTimes(1);
      expect(raycastHeight).toHaveBeenCalledWith(0, 0, terrainMeshesByKey.get('0,0:0'));
    });

    it('uses the collision LOD mesh when available', () => {
      const manager = createManager({ lodLevels: [64, 32, 16] });
      manager.update(new Vector3(0, 50, 0));

      handleWorkerResult(manager, originResult(0));
      handleWorkerResult(manager, originResult(1));

      manager.getHeightAt(0, 0);

      expect(raycastHeight).toHaveBeenCalledWith(0, 0, terrainMeshesByKey.get('0,0:1'));
    });
  });
});
