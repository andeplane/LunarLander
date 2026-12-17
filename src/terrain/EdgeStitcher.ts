/**
 * Edge stitching utility for LOD terrain
 *
 * When adjacent chunks have different LOD levels, gaps can appear at the edges.
 * This module modifies the index buffer of higher-resolution chunks to "drop"
 * vertices along edges to match the lower-resolution neighbor.
 *
 * Example: If chunk A (512 res) borders chunk B (128 res):
 * - A has vertices every (width/512) units
 * - B has vertices every (width/128) units = 4x spacing
 * - We modify A's triangles along that edge to skip 3 out of every 4 vertices
 */

import { edgeInset, type StitchSteps, writeGridQuads } from './gridIndices';
import type { NeighborLods, CardinalDirection } from './LodUtils';

// Simple LRU cache for stitched indices
const stitchCache: Map<string, Uint32Array> = new Map();
const MAX_CACHE_SIZE = 256;

/**
 * Generate a cache key for a specific stitching configuration
 */
function getCacheKey(resolution: number, neighborLods: NeighborLods, myLodLevel: number): string {
  return `${resolution}:${myLodLevel}:${neighborLods.north}:${neighborLods.south}:${neighborLods.east}:${neighborLods.west}`;
}

/**
 * Calculate the step ratio between two LOD levels.
 * Returns how many vertices to skip on the higher-res side.
 *
 * @param myResolution - Resolution of this chunk
 * @param neighborResolution - Resolution of the neighbor chunk
 * @returns Step ratio (1 = same, 2 = skip every other, 4 = skip 3 of 4, etc.)
 */
export function calculateStepRatio(myResolution: number, neighborResolution: number): number {
  if (neighborResolution >= myResolution || neighborResolution <= 0) {
    return 1; // No stitching needed - neighbor is same or higher resolution
  }
  return Math.round(myResolution / neighborResolution);
}

/**
 * Get the resolution for a given LOD level
 */
export function getResolutionForLevel(lodLevel: number, lodLevels: readonly number[]): number {
  if (lodLevel < 0 || lodLevel >= lodLevels.length) {
    return lodLevels[0] ?? 512;
  }
  return lodLevels[lodLevel];
}

/**
 * Get vertex index in the grid for position (x, z)
 * PlaneGeometry generates vertices row by row (x varies fastest)
 *
 * @param x - Column index (0 to resolution)
 * @param z - Row index (0 to resolution)
 * @param resolution - Number of segments (vertices = resolution + 1)
 */
export function getVertexIndex(x: number, z: number, resolution: number): number {
  const verticesPerRow = resolution + 1;
  return z * verticesPerRow + x;
}

/**
 * Generate standard grid indices for a PlaneGeometry
 * This creates two triangles per cell in the grid.
 *
 * @param resolution - Number of segments per side
 * @returns Uint32Array of triangle indices
 */
export function generateGridIndices(resolution: number): Uint32Array {
  const triangleCount = resolution * resolution * 2;
  const indices = new Uint32Array(triangleCount * 3);

  writeGridQuads(indices, resolution);
  return indices;
}

/**
 * Check if a vertex is on a specific edge of the grid
 */
export function isOnEdge(
  x: number,
  z: number,
  resolution: number,
  edge: CardinalDirection
): boolean {
  switch (edge) {
    case 'north':
      return z === 0;
    case 'south':
      return z === resolution;
    case 'west':
      return x === 0;
    case 'east':
      return x === resolution;
  }
}

/**
 * Compute stitched indices for a chunk that needs to match lower-resolution neighbors.
 *
 * The strategy is:
 * 1. Generate standard grid indices
 * 2. For each edge where neighbor has lower LOD:
 *    - Rebuild triangles along that edge to use fewer vertices
 *    - Creates "fan" triangles from interior to snapped edge vertices
 *
 * @param resolution - Number of segments per side (e.g., 512)
 * @param neighborLods - LOD levels of cardinal neighbors
 * @param myLodLevel - This chunk's LOD level
 * @param lodLevels - Array mapping LOD level to resolution
 * @returns Uint32Array of stitched triangle indices
 */
export function computeStitchedIndices(
  resolution: number,
  neighborLods: NeighborLods,
  myLodLevel: number,
  lodLevels: readonly number[]
): Uint32Array {
  // Check cache first
  const cacheKey = getCacheKey(resolution, neighborLods, myLodLevel);
  const cached = stitchCache.get(cacheKey);
  if (cached) {
    // Refresh recency so the cache behaves as LRU rather than FIFO
    stitchCache.delete(cacheKey);
    stitchCache.set(cacheKey, cached);
    return cached;
  }

  const myResolution = getResolutionForLevel(myLodLevel, lodLevels);

  // Calculate step ratios for each edge
  const stepRatios: StitchSteps = {
    north: calculateStepRatio(myResolution, getResolutionForLevel(neighborLods.north, lodLevels)),
    south: calculateStepRatio(myResolution, getResolutionForLevel(neighborLods.south, lodLevels)),
    east: calculateStepRatio(myResolution, getResolutionForLevel(neighborLods.east, lodLevels)),
    west: calculateStepRatio(myResolution, getResolutionForLevel(neighborLods.west, lodLevels)),
  };

  // If no stitching needed (all neighbors same or higher res), return standard indices
  if (
    stepRatios.north === 1 &&
    stepRatios.south === 1 &&
    stepRatios.east === 1 &&
    stepRatios.west === 1
  ) {
    const standardIndices = generateGridIndices(resolution);
    cacheToMap(cacheKey, standardIndices);
    return standardIndices;
  }

  // Build indices with edge stitching
  const indices = buildStitchedIndices(resolution, stepRatios);

  // Cache the result
  cacheToMap(cacheKey, indices);

  return indices;
}

const fanOrder: readonly CardinalDirection[] = ['north', 'south', 'west', 'east'];

/** Allocate the upper bound once, including room for a closing triangle at either end of each fan. */
function buildStitchedIndices(resolution: number, steps: StitchSteps): Uint32Array {
  const maxTriangles = resolution * resolution * 2 + (resolution * 2 + 2) * 4;
  const indices = new Uint32Array(maxTriangles * 3);
  let cursor = writeGridQuads(indices, resolution, steps);
  for (const edge of fanOrder) {
    if (steps[edge] > 1) {
      cursor = new EdgeFan(edge, resolution, steps, indices).write(cursor);
    }
  }
  return indices.slice(0, cursor);
}

/**
 * A fan walks a boundary and the parallel interior row. Positions increase in x on
 * north/south and in z on west/east. The two rows differ by one signed grid stride.
 * Each edge has its own winding and starting vertex, including at corner gaps.
 */
class EdgeFan {
  private readonly origin: number;
  private readonly along: number;
  private readonly inward: number;
  private readonly first: number;
  private readonly end: number;
  private readonly step: number;
  private cursor = 0;

  constructor(
    private readonly edge: CardinalDirection,
    private readonly resolution: number,
    steps: StitchSteps,
    private readonly indices: Uint32Array
  ) {
    const vertical = edge === 'west' || edge === 'east';
    const far = edge === 'south' || edge === 'east';
    const across = vertical ? 1 : resolution + 1;
    this.along = vertical ? resolution + 1 : 1;
    this.origin = far ? resolution * across : 0;
    this.inward = far ? -across : across;
    this.step = steps[edge];
    this.first = edgeInset(vertical ? steps.north : steps.west);
    this.end = resolution - edgeInset(vertical ? steps.south : steps.east);
  }

  private anchor(position: number) {
    return this.origin + Math.round(position / this.step) * this.step * this.along;
  }

  private interior(position: number) {
    return this.origin + this.inward + position * this.along;
  }

  write(start: number) {
    this.cursor = start;
    this.closeCorners();
    let anchor = this.anchor(this.first);
    for (let pos = this.first; pos < this.end; pos++) {
      const next = this.anchor(pos + 1);
      const inside = this.interior(pos);
      this.triangle(anchor, inside, inside + this.along);
      // When the anchor changes, close the space between consecutive anchors.
      if (anchor !== next) this.triangle(anchor, inside + this.along, next);
      anchor = next;
    }
    return this.cursor;
  }

  /**
   * A second stitched edge at a corner owns half of its cell. Stop at the
   * diagonal, closing a gap only when the nearest anchor misses the corner.
   * Emit these triangles first to preserve the buffer order used by the mesh.
   */
  private closeCorners() {
    if (this.first !== 0) {
      const snap = this.anchor(this.first);
      if (snap !== this.origin) this.triangle(this.origin, this.interior(this.first), snap);
    }
    if (this.end !== this.resolution) {
      const last = this.origin + this.resolution * this.along;
      const snap = this.anchor(this.end);
      if (snap !== last) this.triangle(snap, this.interior(this.end), last);
    }
  }

  /** North/east follow the grid order. South swaps the first two vertices, west the last two. */
  private triangle(from: number, inside: number, to: number) {
    const indices = this.indices;
    const edge = this.edge;
    indices[this.cursor++] = edge === 'south' ? inside : from;
    indices[this.cursor++] = edge === 'south' ? from : edge === 'west' ? to : inside;
    indices[this.cursor++] = edge === 'west' ? inside : to;
  }
}

/**
 * Add to cache with LRU eviction
 */
function cacheToMap(key: string, indices: Uint32Array): void {
  if (stitchCache.size >= MAX_CACHE_SIZE) {
    // Remove oldest entry (first key in Map)
    const firstKey = stitchCache.keys().next().value;
    if (firstKey) {
      stitchCache.delete(firstKey);
    }
  }
  stitchCache.set(key, indices);
}

/**
 * Clear the stitch cache (useful for testing)
 */
export function clearStitchCache(): void {
  stitchCache.clear();
}

/**
 * Get the current cache size (useful for testing/debugging)
 */
export function getStitchCacheSize(): number {
  return stitchCache.size;
}
