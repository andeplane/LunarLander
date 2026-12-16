import { type Crater, compareCraters, craterHeight, smoothstep01 } from './craterProfile';
/**
 * Crater height modification at a world point: the additive sum of every
 * crater's contribution (brute force over the list; use a CraterIndex for
 * repeated queries).
 */
export function getCraterHeightModAt(
  worldX: number,
  worldZ: number,
  craters: readonly Crater[]
): number {
  let total = 0;
  for (let i = 0; i < craters.length; i++) {
    const crater = craters[i];
    total += craterHeight(crater, worldX - crater.centerX, worldZ - crater.centerZ);
  }
  return total;
}

// ---------------------------------------------------------------------------
// Spatial index for point queries
// ---------------------------------------------------------------------------

/** Default bucket edge length in meters. */
export const CRATER_INDEX_BUCKET_SIZE = 8;

/**
 * Uniform-grid index over a crater list.
 *
 * Craters whose radius is at least `largeRadius` are kept in `largeCount`
 * leading entries of the (canonically sorted, largest first) list and tested
 * on every query; all others are referenced from the buckets they overlap.
 */
export interface CraterIndex {
  craters: readonly Crater[];
  /** Number of leading craters tested on every query */
  largeCount: number;
  minX: number;
  minZ: number;
  maxX: number;
  maxZ: number;
  invBucketSize: number;
  bucketsX: number;
  bucketsZ: number;
  /** CSR offsets into bucketItems, length bucketsX * bucketsZ + 1 */
  bucketStarts: Uint32Array;
  /** Crater indices per bucket, ascending (= canonical order) */
  bucketItems: Uint32Array;
}

/**
 * Build a point-query index for the rectangle [minX, maxX] x [minZ, maxZ].
 *
 * @param craters - Craters in canonical order (as returned by
 *   generateCratersForRegion); other orders are sorted into a copy first
 */
export function buildCraterIndex(
  craters: readonly Crater[],
  minX: number,
  minZ: number,
  maxX: number,
  maxZ: number,
  bucketSize: number = CRATER_INDEX_BUCKET_SIZE
): CraterIndex {
  let sorted = craters;
  for (let i = 1; i < craters.length; i++) {
    if (compareCraters(craters[i - 1], craters[i]) > 0) {
      sorted = [...craters].sort(compareCraters);
      break;
    }
  }

  // A crater this large would be listed in 25+ buckets; test it directly
  const largeRadius = bucketSize;
  let largeCount = 0;
  while (largeCount < sorted.length && sorted[largeCount].radius >= largeRadius) largeCount++;

  const invBucketSize = 1 / bucketSize;
  const bucketsX = Math.max(1, Math.ceil((maxX - minX) * invBucketSize));
  const bucketsZ = Math.max(1, Math.ceil((maxZ - minZ) * invBucketSize));
  const bucketStarts = new Uint32Array(bucketsX * bucketsZ + 1);

  // Bucket range covered by a crater's influence square, clamped to the grid
  // (returns false when it lies entirely outside)
  const range = { x0: 0, x1: 0, z0: 0, z1: 0 };
  const bucketRange = (crater: Crater): boolean => {
    const reach = crater.influenceRadius;
    const x0 = Math.floor((crater.centerX - reach - minX) * invBucketSize);
    const x1 = Math.floor((crater.centerX + reach - minX) * invBucketSize);
    const z0 = Math.floor((crater.centerZ - reach - minZ) * invBucketSize);
    const z1 = Math.floor((crater.centerZ + reach - minZ) * invBucketSize);
    if (x1 < 0 || z1 < 0 || x0 >= bucketsX || z0 >= bucketsZ) return false;
    range.x0 = Math.max(0, x0);
    range.x1 = Math.min(bucketsX - 1, x1);
    range.z0 = Math.max(0, z0);
    range.z1 = Math.min(bucketsZ - 1, z1);
    return true;
  };

  // Pass 1: count entries per bucket (stored at bucket + 1 for the prefix sum)
  for (let i = largeCount; i < sorted.length; i++) {
    if (!bucketRange(sorted[i])) continue;
    for (let bz = range.z0; bz <= range.z1; bz++) {
      for (let bx = range.x0; bx <= range.x1; bx++) {
        bucketStarts[bz * bucketsX + bx + 1]++;
      }
    }
  }
  for (let b = 0; b < bucketsX * bucketsZ; b++) {
    bucketStarts[b + 1] += bucketStarts[b];
  }

  // Pass 2: fill, ascending crater index within each bucket
  const bucketItems = new Uint32Array(bucketStarts[bucketsX * bucketsZ]);
  const cursor = bucketStarts.slice(0, bucketsX * bucketsZ);
  for (let i = largeCount; i < sorted.length; i++) {
    if (!bucketRange(sorted[i])) continue;
    for (let bz = range.z0; bz <= range.z1; bz++) {
      for (let bx = range.x0; bx <= range.x1; bx++) {
        bucketItems[cursor[bz * bucketsX + bx]++] = i;
      }
    }
  }

  return {
    craters: sorted,
    largeCount,
    minX,
    minZ,
    maxX,
    maxZ,
    invBucketSize,
    bucketsX,
    bucketsZ,
    bucketStarts,
    bucketItems,
  };
}

/**
 * Crater height modification at a world point via the index. Returns exactly
 * what getCraterHeightModAt returns for the indexed list (same contributions,
 * same order); points outside the indexed rectangle fall back to that brute
 * force scan.
 */
export function sampleCraterIndex(index: CraterIndex, worldX: number, worldZ: number): number {
  const craters = index.craters;
  if (worldX < index.minX || worldX > index.maxX || worldZ < index.minZ || worldZ > index.maxZ) {
    return getCraterHeightModAt(worldX, worldZ, craters);
  }

  let total = 0;
  for (let i = 0; i < index.largeCount; i++) {
    const crater = craters[i];
    total += craterHeight(crater, worldX - crater.centerX, worldZ - crater.centerZ);
  }

  const bx = Math.min(index.bucketsX - 1, Math.floor((worldX - index.minX) * index.invBucketSize));
  const bz = Math.min(index.bucketsZ - 1, Math.floor((worldZ - index.minZ) * index.invBucketSize));
  const bucket = bz * index.bucketsX + bx;
  const items = index.bucketItems;
  const end = index.bucketStarts[bucket + 1];
  for (let k = index.bucketStarts[bucket]; k < end; k++) {
    const crater = craters[items[k]];
    total += craterHeight(crater, worldX - crater.centerX, worldZ - crater.centerZ);
  }
  return total;
}

// ---------------------------------------------------------------------------
// Mesh rasterization
// ---------------------------------------------------------------------------

/** Craters with a radius below this many vertex spacings are left out of a mesh. */
export const LOD_FADE_START = 1.25;
/** Craters with a radius above this many vertex spacings are drawn at full strength. */
export const LOD_FADE_END = 2.5;

/**
 * Mesh-only weight of a crater on a grid with the given vertex spacing.
 *
 * A crater spanning only a couple of vertices cannot be represented and just
 * adds aliasing noise on coarse LODs, so it is faded out smoothly (no pop at
 * LOD transitions) between LOD_FADE_END and LOD_FADE_START spacings. Point
 * sampling never applies this weight.
 */
export function craterLodWeight(radius: number, vertexSpacing: number): number {
  if (!(vertexSpacing > 0)) return 1;
  return smoothstep01((radius / vertexSpacing - LOD_FADE_START) / (LOD_FADE_END - LOD_FADE_START));
}

/**
 * Add craters to a regular height grid.
 *
 * Each crater only touches the vertices inside its influence circle (index
 * ranges are computed per crater and per row), so the cost is proportional
 * to the cratered area instead of craters x vertices.
 *
 * @param heights - Row-major grid, heights[row * xs.length + column]
 * @param xs - World X of every column, ascending and evenly spaced
 * @param zs - World Z of every row, ascending and evenly spaced
 * @param craters - Craters in canonical order (world coordinates)
 * @param vertexSpacing - Grid spacing used for the LOD fade (see
 *   craterLodWeight); 0 applies every crater at full strength
 */
export function rasterizeCraters(
  heights: Float64Array,
  xs: ArrayLike<number>,
  zs: ArrayLike<number>,
  craters: readonly Crater[],
  vertexSpacing: number = 0
): void {
  const columns = xs.length;
  const rows = zs.length;
  if (columns < 2 || rows < 2) return;

  const x0 = xs[0];
  const z0 = zs[0];
  const invStepX = (columns - 1) / (xs[columns - 1] - x0);
  const invStepZ = (rows - 1) / (zs[rows - 1] - z0);

  for (let c = 0; c < craters.length; c++) {
    const crater = craters[c];
    const weight = craterLodWeight(crater.radius, vertexSpacing);
    if (weight === 0) continue;

    const { centerX, centerZ, influenceRadius, influenceSq } = crater;
    // Ranges are padded by one vertex so floating-point error in the index
    // estimate can never exclude a vertex; craterHeight does the exact test.
    const rowStart = Math.max(0, Math.floor((centerZ - influenceRadius - z0) * invStepZ) - 1);
    const rowEnd = Math.min(rows - 1, Math.ceil((centerZ + influenceRadius - z0) * invStepZ) + 1);

    for (let row = rowStart; row <= rowEnd; row++) {
      const dz = zs[row] - centerZ;
      const spanSq = influenceSq - dz * dz;
      if (spanSq <= 0) continue;
      const span = Math.sqrt(spanSq);
      const colStart = Math.max(0, Math.floor((centerX - span - x0) * invStepX) - 1);
      const colEnd = Math.min(columns - 1, Math.ceil((centerX + span - x0) * invStepX) + 1);
      const rowOffset = row * columns;
      for (let col = colStart; col <= colEnd; col++) {
        heights[rowOffset + col] += weight * craterHeight(crater, xs[col] - centerX, dz);
      }
    }
  }
}
