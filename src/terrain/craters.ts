/**
 * Procedural crater field for lunar terrain.
 *
 * Model
 * - Population: a crater-saturated surface. Cumulative size-frequency
 *   N(>r) = density * r^powerLawExponent craters per km² (r in meters), from
 *   minRadius up to maxRadius. Placement is deterministic per chunk cell.
 * - Age: every crater has a freshness in [0, 1], heavily skewed toward 0
 *   (degraded). Small craters degrade faster than large ones. Freshness
 *   drives depth, rim height, crest sharpness and ejecta.
 * - Profile: an interior bowl and an exterior ejecta curve joined by a cubic
 *   polynomial smooth-min, windowed so it reaches exactly 0 at the cutoff
 *   radius. C1-smooth everywhere (rim crest and cutoff included).
 * - Outline: a few low-order angular harmonics (ellipticity + gentle lobes)
 *   scale the radius by a few percent, so rims are never perfect circles and
 *   never polygonal.
 * - Combination: plain additive superposition (order-independent), so small
 *   craters show up on the floors, walls and rims of large ones.
 *
 * Evaluation
 * - Meshes: rasterizeCraters visits only the vertices inside each crater's
 *   bounding circle of a regular grid.
 * - Point queries: CraterIndex buckets small craters on a uniform grid and
 *   keeps the few large ones in a short list.
 * Both paths sum the same per-crater function (craterHeight) in the same
 * canonical order, so they agree bit for bit.
 */

import alea from 'alea';

import {
  type Crater,
  type CraterParams,
  clamp01,
  compareCraters,
  createCrater,
  DEFAULT_DEGRADED_DEPTH_RATIO,
  DEFAULT_FRESHNESS_EXPONENT,
  DEFAULT_STEEP_EXPONENT,
  MIN_EJECTA_EXTENT,
  smoothstep01,
} from './craterProfile';

export {
  type Crater,
  type CraterParams,
  type CraterShape,
  craterHeight,
  craterHeightProfile,
  craterParamsFromTerrainArgs,
  createCrater,
  DEFAULT_DEGRADED_DEPTH_RATIO,
  DEFAULT_FRESHNESS_EXPONENT,
  DEFAULT_STEEP_EXPONENT,
} from './craterProfile';
export {
  buildCraterIndex,
  CRATER_INDEX_BUCKET_SIZE,
  type CraterIndex,
  craterLodWeight,
  getCraterHeightModAt,
  LOD_FADE_END,
  LOD_FADE_START,
  rasterizeCraters,
  sampleCraterIndex,
} from './craterSampling';

/**
 * Simple string hash for seeding random generator (same as in ChunkWorker)
 */
function hashString(str: string): number {
  let hash = 0;
  for (let i = 0; i < str.length; i++) {
    const char = str.charCodeAt(i);
    hash = (hash << 5) - hash + char;
    hash = hash & hash; // Convert to 32-bit integer
  }
  return hash;
}

/**
 * Craters per km² with radius above `radius`: density * r^exponent up to the
 * break radius and the steeper production slope beyond it, continuous at the
 * break.
 */
export function cumulativeCraterDensity(radius: number, params: CraterParams): number {
  const breakRadius = params.breakRadius ?? Infinity;
  if (radius <= breakRadius) return params.density * radius ** params.powerLawExponent;
  const steep = params.steepExponent ?? DEFAULT_STEEP_EXPONENT;
  return params.density * breakRadius ** params.powerLawExponent * (radius / breakRadius) ** steep;
}

/** Radius at which cumulativeCraterDensity equals `count` (its inverse). */
export function radiusForCumulativeDensity(count: number, params: CraterParams): number {
  const breakRadius = params.breakRadius ?? Infinity;
  const atBreak =
    breakRadius === Infinity ? 0 : params.density * breakRadius ** params.powerLawExponent;
  if (count >= atBreak) return (count / params.density) ** (1 / params.powerLawExponent);
  const steep = params.steepExponent ?? DEFAULT_STEEP_EXPONENT;
  return breakRadius * (count / atBreak) ** (1 / steep);
}

/** Small craters form in loose regolith and start out shallower (Stopar 2017). */
const SHALLOW_FRESH_RADIUS = 25;
const DEEP_FRESH_RADIUS = 200;
const SHALLOW_FRESH_SHARE = 0.6;

/**
 * Rim-to-floor depth / diameter of a newly formed crater: 60% of
 * params.depthRatio up to 25 m radius (0.12 for 0.2), rising with log radius
 * to the full ratio at 200 m.
 */
export function freshDepthRatio(radius: number, params: CraterParams): number {
  const t = smoothstep01(
    Math.log(radius / SHALLOW_FRESH_RADIUS) / Math.log(DEEP_FRESH_RADIUS / SHALLOW_FRESH_RADIUS)
  );
  return params.depthRatio * (SHALLOW_FRESH_SHARE + (1 - SHALLOW_FRESH_SHARE) * t);
}

/** Depth / diameter is (DIFFUSION_SCALE / (b + K))² as diffusion K accumulates. */
const DIFFUSION_SCALE = 0.07;

/**
 * Freshness (1 = just formed, 0 = about to be erased) of a crater whose
 * accumulated topographic diffusion is the fraction `age` of what erases it.
 * Follows the diffusion curve of Minton et al. 2019: depth drops quickly at
 * first and slowly later, so a population with evenly spread ages is mostly
 * shallow with a tail of sharp craters.
 */
export function freshnessForAge(age: number, freshRatio: number, degradedRatio: number): number {
  if (!(freshRatio > degradedRatio)) return 0;
  const start = DIFFUSION_SCALE / Math.sqrt(freshRatio);
  const end = DIFFUSION_SCALE / Math.sqrt(degradedRatio);
  const ratio = (DIFFUSION_SCALE / (start + (end - start) * clamp01(age))) ** 2;
  return clamp01((ratio - degradedRatio) / (freshRatio - degradedRatio));
}

/**
 * Poisson-distributed count. Knuth's product method for small means, a
 * rounded normal approximation above (exp(-mean) underflows for the ~1000
 * craters of a saturated chunk).
 */
export function samplePoissonCount(mean: number, random: () => number): number {
  if (!(mean > 0)) return 0;
  if (mean < 30) {
    const limit = Math.exp(-mean);
    let count = 0;
    let product = random();
    while (product > limit) {
      count++;
      product *= random();
    }
    return count;
  }
  // Box-Muller; 1 - random() keeps the log argument in (0, 1]
  const gaussian = Math.sqrt(-2 * Math.log(1 - random())) * Math.cos(2 * Math.PI * random());
  return Math.max(0, Math.round(mean + Math.sqrt(mean) * gaussian));
}

/**
 * Parse grid key "x,z" to [gridX, gridZ]
 */
export function parseGridKey(gridKey: string): [number, number] {
  const [x, z] = gridKey.split(',').map(Number);
  return [x, z];
}

/**
 * Radius that splits a cell's craters into a "small" population (influence
 * well under a chunk, only the 3x3 neighbor cells can reach this chunk) and
 * a sparse "large" population that is scanned over a wider cell window.
 */
function populationSplitRadius(chunkWidth: number, chunkDepth: number, cutoff: number): number {
  return Math.min(chunkWidth, chunkDepth) / (10 * cutoff);
}

/** Upper bound of influenceRadius / radius: cutoff times the largest harmonic scale. */
const MAX_HARMONIC_SUM = 0.08 + 0.025 + 0.02 + 0.012;

function maxInfluenceFactor(params: CraterParams): number {
  return (1 + Math.max(params.rimWidth, MIN_EJECTA_EXTENT)) * (1 + MAX_HARMONIC_SUM);
}

interface CraterBand {
  gridX: number;
  gridZ: number;
  chunkWidth: number;
  chunkDepth: number;
  params: CraterParams;
  bandName: string;
  bandMin: number;
  bandMax: number;
}
/**
 * Generate one size band [bandMin, bandMax) of the craters centered in a
 * chunk cell. Each (cell, band) pair has its own RNG stream.
 */

function generateBand({
  gridX,
  gridZ,
  chunkWidth,
  chunkDepth,
  params,
  bandName,
  bandMin,
  bandMax,
}: CraterBand): Crater[] {
  const craters: Crater[] = [];
  if (!(bandMax > bandMin) || !(params.density > 0)) return craters;

  const random = alea(hashString(`crater:${params.seed}:${bandName}:${gridX},${gridZ}`));

  const chunkAreaKm2 = (chunkWidth * chunkDepth) / 1_000_000;
  const densityAtMin = cumulativeCraterDensity(bandMin, params);
  const densityAtMax = cumulativeCraterDensity(bandMax, params);
  const count = samplePoissonCount((densityAtMin - densityAtMax) * chunkAreaKm2, random);

  const ageExponent = 3 / (params.freshnessExponent ?? DEFAULT_FRESHNESS_EXPONENT);
  const degradedRatio = params.degradedDepthRatio ?? DEFAULT_DEGRADED_DEPTH_RATIO;
  const breakRadius = params.breakRadius ?? Infinity;

  for (let i = 0; i < count; i++) {
    const centerX = (gridX + random() - 0.5) * chunkWidth;
    const centerZ = (gridZ + random() - 0.5) * chunkDepth;
    // Inverse CDF of the cumulative size-frequency distribution
    const radius = radiusForCumulativeDensity(
      densityAtMin + random() * (densityAtMax - densityAtMin),
      params
    );

    // In equilibrium the mix of degradation states is the same at every
    // size. Craters above the break are younger than their lifetime, so the
    // larger they are the fresher the oldest of them is.
    const oldest = radius > breakRadius ? (breakRadius / radius) ** 1.2 : 1;
    const freshRatio = freshDepthRatio(radius, params);
    const freshness = freshnessForAge(oldest * random() ** ageExponent, freshRatio, degradedRatio);
    const depthScale = 0.85 + 0.3 * random();

    // Outline: slight ellipticity for some craters (squared draw keeps most
    // nearly round) plus gentle 3-5 lobed irregularity
    const ellipticity = 0.08 * random() ** 2;
    const phase2 = 2 * Math.PI * random();
    const amp3 = 0.025 * random();
    const phase3 = 2 * Math.PI * random();
    const amp4 = 0.02 * random();
    const phase4 = 2 * Math.PI * random();
    const amp5 = 0.012 * random();
    const phase5 = 2 * Math.PI * random();

    craters.push(
      createCrater(
        {
          centerX,
          centerZ,
          radius,
          freshness,
          depthScale,
          freshDepthRatio: freshRatio,
          harmonics: [
            ellipticity * Math.cos(phase2),
            ellipticity * Math.sin(phase2),
            amp3 * Math.cos(phase3),
            amp3 * Math.sin(phase3),
            amp4 * Math.cos(phase4),
            amp4 * Math.sin(phase4),
            amp5 * Math.cos(phase5),
            amp5 * Math.sin(phase5),
          ],
        },
        params
      )
    );
  }

  return craters;
}

// Per-(params, cell, band) cache. Neighboring chunks share 6 of their 9
// cells, so workers and the main-thread sampler regenerate very little.
const CELL_CACHE_LIMIT = 768;
const cellCache = new Map<string, Crater[]>();

function cachedBand(request: CraterBand, paramsKey: string): Crater[] {
  const { gridX, gridZ, bandName } = request;
  const key = `${paramsKey}|${bandName}|${gridX},${gridZ}`;
  let band = cellCache.get(key);
  if (band === undefined) {
    band = generateBand(request);
    if (cellCache.size >= CELL_CACHE_LIMIT) {
      // Map iterates in insertion order: drop the oldest entry
      for (const oldest of cellCache.keys()) {
        cellCache.delete(oldest);
        break;
      }
    }
    cellCache.set(key, band);
  }
  return band;
}

/** Drop all cached crater cells (tests / benchmarks that need cold timings). */
export function clearCraterCellCache(): void {
  cellCache.clear();
}

/** Smallest radius of the sparse "large" band of a cell (see populationSplitRadius). */
function largeBandMinRadius(chunkWidth: number, chunkDepth: number, params: CraterParams): number {
  const cutoff = 1 + Math.max(params.rimWidth, MIN_EJECTA_EXTENT);
  return Math.min(
    Math.max(populationSplitRadius(chunkWidth, chunkDepth, cutoff), params.minRadius),
    params.maxRadius
  );
}

type SizeBand = [name: string, bandMin: number, bandMax: number];

/**
 * Size bands of a cell, each with its own RNG stream and scan window: 'S'
 * (reaches only the 3x3 neighbour cells), 'L' (reaches at most one chunk) and
 * the very sparse 'XL', which is scanned over as many cell rings as its
 * largest crater can bridge.
 */
function sizeBands(chunkWidth: number, chunkDepth: number, params: CraterParams): SizeBand[] {
  const split = largeBandMinRadius(chunkWidth, chunkDepth, params);
  const giant = Math.min(
    Math.max(Math.min(chunkWidth, chunkDepth) / maxInfluenceFactor(params), split),
    params.maxRadius
  );
  return [
    ['S', params.minRadius, split],
    ['L', split, giant],
    ['XL', giant, params.maxRadius],
  ];
}

/** World-space rectangle. */
export interface CraterBounds {
  minX: number;
  minZ: number;
  maxX: number;
  maxZ: number;
}

/**
 * The large craters (radius >= minRadius) that can affect a rectangle of any
 * size, in canonical order. They are the same craters, from the same RNG
 * streams, that generateCratersForRegion gives the chunks, so distant
 * terrain built from this list lines up with the chunk meshes.
 *
 * Only the sparse large band of each cell is generated, which keeps this
 * cheap over thousands of cells; minRadius below that band's lower bound is
 * raised to it. Cells are not cached.
 */
export function generateLargeCratersInBounds(
  bounds: CraterBounds,
  chunkWidth: number,
  chunkDepth: number,
  params: CraterParams,
  minRadius: number
): Crater[] {
  const result: Crater[] = [];
  if (!(params.density > 0)) return result;

  const bands = sizeBands(chunkWidth, chunkDepth, params).slice(1);
  for (const [bandName, bandMin, bandMax] of bands) {
    if (!(bandMax > bandMin) || bandMax <= minRadius) continue;

    const reach = bandMax * maxInfluenceFactor(params);
    const gridX0 = Math.round((bounds.minX - reach) / chunkWidth);
    const gridX1 = Math.round((bounds.maxX + reach) / chunkWidth);
    const gridZ0 = Math.round((bounds.minZ - reach) / chunkDepth);
    const gridZ1 = Math.round((bounds.maxZ + reach) / chunkDepth);

    for (let gridX = gridX0; gridX <= gridX1; gridX++) {
      for (let gridZ = gridZ0; gridZ <= gridZ1; gridZ++) {
        const band = generateBand({
          gridX,
          gridZ,
          chunkWidth,
          chunkDepth,
          params,
          bandName,
          bandMin,
          bandMax,
        });
        for (let i = 0; i < band.length; i++) {
          const crater = band[i];
          const reachRadius = crater.influenceRadius;
          if (
            crater.radius >= minRadius &&
            crater.centerX + reachRadius >= bounds.minX &&
            crater.centerX - reachRadius <= bounds.maxX &&
            crater.centerZ + reachRadius >= bounds.minZ &&
            crater.centerZ - reachRadius <= bounds.maxZ
          ) {
            result.push(crater);
          }
        }
      }
    }
  }

  return result.sort(compareCraters);
}

/**
 * All craters that can affect a chunk (plus an optional margin around it),
 * in canonical order.
 *
 * Small craters come from the 3x3 neighbor cells; large ones (whose influence
 * can exceed a chunk) from as many cell rings as their reach requires, so no
 * crater is ever missing on one side of a chunk border.
 *
 * @param gridKey - Chunk grid key "x,z"
 * @param chunkWidth - Chunk width in meters
 * @param chunkDepth - Chunk depth in meters
 * @param params - Crater generation parameters
 * @param margin - Extra reach around the chunk bounds in meters (mesh skirt,
 *   rock probes slightly outside the chunk)
 */
export function generateCratersForRegion(
  gridKey: string,
  chunkWidth: number,
  chunkDepth: number,
  params: CraterParams,
  margin: number = 0
): Crater[] {
  const [gridX, gridZ] = parseGridKey(gridKey);
  const result: Crater[] = [];
  if (!(params.density > 0)) return result;

  const minX = (gridX - 0.5) * chunkWidth - margin;
  const maxX = (gridX + 0.5) * chunkWidth + margin;
  const minZ = (gridZ - 0.5) * chunkDepth - margin;
  const maxZ = (gridZ + 0.5) * chunkDepth + margin;

  const influenceFactor = maxInfluenceFactor(params);
  const minRadius = params.minRadius;
  const maxRadius = params.maxRadius;
  const paramsKey = [
    params.seed,
    params.density,
    minRadius,
    maxRadius,
    params.powerLawExponent,
    params.depthRatio,
    params.rimHeight,
    params.rimWidth,
    params.floorFlatness,
    params.degradedDepthRatio ?? DEFAULT_DEGRADED_DEPTH_RATIO,
    params.freshnessExponent ?? DEFAULT_FRESHNESS_EXPONENT,
    params.breakRadius ?? Infinity,
    params.steepExponent ?? DEFAULT_STEEP_EXPONENT,
    chunkWidth,
    chunkDepth,
  ].join(':');

  for (const [bandName, bandMin, bandMax] of sizeBands(chunkWidth, chunkDepth, params)) {
    if (!(bandMax > bandMin)) continue;
    // A crater centered n cells away is at least (n - 1) chunks from this
    // chunk's bounds, so scan every ring its reach can bridge.
    const reach = bandMax * influenceFactor + margin;
    const ringsX = Math.max(1, Math.ceil(reach / chunkWidth));
    const ringsZ = Math.max(1, Math.ceil(reach / chunkDepth));

    for (let dx = -ringsX; dx <= ringsX; dx++) {
      for (let dz = -ringsZ; dz <= ringsZ; dz++) {
        const band = cachedBand(
          {
            gridX: gridX + dx,
            gridZ: gridZ + dz,
            chunkWidth,
            chunkDepth,
            params,
            bandName,
            bandMin,
            bandMax,
          },
          paramsKey
        );
        for (let i = 0; i < band.length; i++) {
          const crater = band[i];
          const reachRadius = crater.influenceRadius;
          if (
            crater.centerX + reachRadius >= minX &&
            crater.centerX - reachRadius <= maxX &&
            crater.centerZ + reachRadius >= minZ &&
            crater.centerZ - reachRadius <= maxZ
          ) {
            result.push(crater);
          }
        }
      }
    }
  }

  return result.sort(compareCraters);
}
