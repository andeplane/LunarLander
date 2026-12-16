import type { Camera, PerspectiveCamera, Vector3 } from 'three';
import type { Chunk } from './Chunk';
import type { ChunkConfig } from './ChunkManager';
import {
  getDistanceToChunk,
  getLodLevelForScreenSize,
  getNeighborKeys,
  type NeighborLods,
  parseGridKey,
} from './LodUtils';
import type { TerrainGenerator } from './TerrainGenerator';

export function viewFovRadians(camera: Camera | null): number {
  const view = camera as PerspectiveCamera | null;
  const fov = view?.isPerspectiveCamera ? view.getEffectiveFOV() : 70;
  return (fov * Math.PI) / 180;
}

export function nearbyChunkKeys(center: Vector3, radius: number): string[] {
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

/** Select, stitch and retain detail levels for the loaded chunks. */
export class ChunkLod {
  /** Last known terrain height (world Y) under the camera, for LOD distances */
  private cameraTerrainY: number = 0;

  readonly collisionLodLevel: number;

  constructor(
    private readonly config: ChunkConfig,
    private readonly chunks: ReadonlyMap<string, Chunk>,
    private readonly terrainGenerator: TerrainGenerator
  ) {
    // Identify the LOD level closest to resolution 32 for collision detection
    this.collisionLodLevel = this.findCollisionLodLevel(32);
  }

  // Keep the last known height while the chunk under the camera loads.
  setCameraTerrainHeight(height: number | null) {
    if (height !== null) this.cameraTerrainY = height;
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
   * Compute the distance threshold for a given LOD level.
   */
  computeLodDistance(lodLevel: number, camera: Camera | null): number {
    if (lodLevel === 0) {
      return 0;
    }

    const finerLodIndex = lodLevel - 1;
    const finerResolution = this.config.lodLevels[finerLodIndex];
    const edgeLength = this.config.chunkWidth / (finerResolution - 1);

    const fovRadians = viewFovRadians(camera);
    const screenHeight = window.innerHeight;
    const tanHalfFov = Math.tan(fovRadians / 2);
    const tiltFactor = Math.cos(Math.PI / 12);

    const targetPixels = this.config.lodDetailLevel;
    const distance = (edgeLength * screenHeight * tiltFactor) / (2 * targetPixels * tanHalfFov);

    return distance;
  }

  /**
   * Determine which LOD level a chunk should use based on screen-space triangle size.
   */
  desiredLevel(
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
   * Update mesh visibility for all chunks.
   */
  updateChunkVisibility(
    cameraPosition: Vector3,
    fovRadians: number,
    screenHeight: number,
    pebbleReach: number
  ) {
    const chunkLodLevels = new Map<string, number>();
    let minPebbleGround = Infinity;
    let maxPebbleGround = -Infinity;
    let lodChanges = 0;
    let groundChanges = 0;

    for (const [gridKey, chunk] of this.chunks.entries()) {
      const desiredLod = this.desiredLevel(gridKey, cameraPosition, fovRadians, screenHeight);

      const actualLod = chunk.findBestAvailableLod(desiredLod);
      if (chunk.currentLodLevel !== actualLod) lodChanges++;
      chunk.setLodLevel(actualLod);
      const mesh = chunk.getTerrainMesh(actualLod);
      const near =
        pebbleReach > 0 &&
        Math.abs(cameraPosition.x - chunk.lod.position.x) <=
          pebbleReach + this.config.chunkWidth / 2 &&
        Math.abs(cameraPosition.z - chunk.lod.position.z) <=
          pebbleReach + this.config.chunkDepth / 2;
      const groundId = near ? mesh?.id : undefined;
      if (chunk.pebbleGroundId !== groundId) {
        chunk.pebbleGroundId = groundId;
        groundChanges++;
      }
      if (near && mesh) {
        const bounds = mesh.userData.heightRange;
        minPebbleGround = Math.min(minPebbleGround, bounds?.[0] ?? -Infinity);
        maxPebbleGround = Math.max(maxPebbleGround, bounds?.[1] ?? Infinity);
      }
      chunkLodLevels.set(gridKey, actualLod);
    }

    return { chunkLodLevels, minPebbleGround, maxPebbleGround, lodChanges, groundChanges };
  }

  /**
   * Update edge stitching for chunks that have LOD mismatches with neighbors.
   */
  updateEdgeStitching(chunkLodLevels: Map<string, number>): void {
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
  evictStaleLodLevels(cameraPosition: Vector3, fovRadians: number, screenHeight: number): void {
    const coarsestLod = this.config.lodLevels.length - 1;

    for (const [gridKey, chunk] of this.chunks.entries()) {
      const desiredLod = this.desiredLevel(gridKey, cameraPosition, fovRadians, screenHeight);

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

  logChunkDistancesAndLods(cameraPosition: Vector3, camera: Camera): void {
    const fovRadians = viewFovRadians(camera);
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

      const desiredLod = this.desiredLevel(gridKey, cameraPosition, fovRadians, screenHeight);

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

    const mismatches = chunkData.filter((d) => d.desiredLod !== d.currentLod);
    console.log(`\nTotal chunks: ${chunkData.length}`);
    console.log(`Mismatches: ${mismatches.length}`);
  }

  /** Height and slope of the actual visible triangle, including a coarser neighbour during streaming. */
  sampleVisibleGround(x: number, z: number, out: Float32Array, offset: number): boolean {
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
  }
}
