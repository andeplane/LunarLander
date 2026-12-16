import type { TerrainArgs } from './terrain';

/**
 * Configuration for crater generation (passed via TerrainArgs)
 */
export interface CraterParams {
  seed: number;
  /** Craters per km² with radius >= 1 m (reference size of the power law) */
  density: number;
  /** Minimum crater radius in meters */
  minRadius: number;
  /** Maximum crater radius in meters */
  maxRadius: number;
  /** Cumulative size-frequency exponent (negative; -2 = equilibrium) */
  powerLawExponent: number;
  /** Depth / diameter of a perfectly fresh crater (~0.2) */
  depthRatio: number;
  /** Rim height / diameter of a perfectly fresh crater (~0.04) */
  rimHeight: number;
  /** Ejecta blanket extent beyond the rim, in crater radii (1.5 = out to 2.5 R) */
  rimWidth: number;
  /** Extra floor flattening for all craters, 0..1 (large craters flatten on their own) */
  floorFlatness: number;
  /** Depth / diameter of the most degraded craters (default 0.04) */
  degradedDepthRatio?: number;
  /** Age skew: 3 = ages spread evenly up to erasure, higher = more degraded (default 3) */
  freshnessExponent?: number;
  /**
   * Radius where the equilibrium population ends: larger craters follow the
   * steeper production slope and are fresher. Default none (no break).
   */
  breakRadius?: number;
  /** Cumulative size-frequency exponent above breakRadius (default -3.2) */
  steepExponent?: number;
}

export const DEFAULT_DEGRADED_DEPTH_RATIO = 0.04;
export const DEFAULT_FRESHNESS_EXPONENT = 3;
export const DEFAULT_STEEP_EXPONENT = -3.2;

/**
 * A single crater. All fields are derived once at creation so the per-point
 * evaluation is a handful of multiplications.
 */
export interface Crater {
  /** World X of the center */
  centerX: number;
  /** World Z of the center */
  centerZ: number;
  /** Nominal rim-crest radius in meters */
  radius: number;
  /** 0 = fully degraded, 1 = perfectly fresh */
  freshness: number;
  /** Floor depth below the surrounding surface, meters */
  depth: number;
  /** Nominal rim crest height above the surrounding surface, meters */
  rimHeight: number;
  /** Smooth-min blend width between bowl and ejecta, meters */
  blend: number;
  /** Bowl shape: 1 = parabola, lower = flatter floor (quartic share) */
  floorMix: number;
  /** Normalized radius (r / R) where the profile reaches exactly 0 */
  cutoff: number;
  /** World-space radius beyond which the crater contributes nothing */
  influenceRadius: number;
  /** Angular harmonics (n = 2..5) of the radius scale: cos / sin coefficients */
  h2c: number;
  h2s: number;
  h3c: number;
  h3s: number;
  h4c: number;
  h4s: number;
  h5c: number;
  h5s: number;
  // Precomputed for the hot path
  invRadius: number;
  influenceSq: number;
  invCutoffSpan: number;
}

/** Fully specified shape used to build a Crater (tests, tools). */
export interface CraterShape {
  centerX: number;
  centerZ: number;
  radius: number;
  freshness: number;
  /** Multiplier on the depth (natural variation), default 1 */
  depthScale?: number;
  /**
   * Rim-to-floor depth / diameter this crater had when fresh, default
   * params.depthRatio. Small craters form shallower (see freshDepthRatio).
   */
  freshDepthRatio?: number;
  /** Harmonic coefficients [h2c, h2s, h3c, h3s, h4c, h4s, h5c, h5s], default none */
  harmonics?: readonly number[];
}

/** Blend width as a fraction of depth: wide rounded shoulder -> crisp crest. */
const BLEND_DEGRADED = 0.6;
const BLEND_FRESH = 0.2;
/** The ejecta window must end beyond the bowl/ejecta blend zone (see craterHeight). */
export const MIN_EJECTA_EXTENT = 0.5;
/** Craters at least this large (radius, m) start to get flatter floors. */
const FLAT_FLOOR_START_RADIUS = 30;
const FLAT_FLOOR_FULL_RADIUS = 120;

export function clamp01(value: number): number {
  return value <= 0 ? 0 : value >= 1 ? 1 : value;
}

export function smoothstep01(t: number): number {
  const c = clamp01(t);
  return c * c * (3 - 2 * c);
}

/**
 * Collect the crater parameters from flattened TerrainArgs. Single source of
 * truth for the worker, the height sampler and the benchmark.
 */
export function craterParamsFromTerrainArgs(
  args: Pick<
    TerrainArgs,
    | 'craterSeed'
    | 'craterDensity'
    | 'craterMinRadius'
    | 'craterMaxRadius'
    | 'craterPowerLawExponent'
    | 'craterDepthRatio'
    | 'craterRimHeight'
    | 'craterRimWidth'
    | 'craterFloorFlatness'
    | 'craterDegradedDepthRatio'
    | 'craterFreshnessExponent'
    | 'craterBreakRadius'
    | 'craterSteepExponent'
  >
): CraterParams {
  return {
    seed: args.craterSeed,
    density: args.craterDensity,
    minRadius: args.craterMinRadius,
    maxRadius: args.craterMaxRadius,
    powerLawExponent: args.craterPowerLawExponent,
    depthRatio: args.craterDepthRatio,
    rimHeight: args.craterRimHeight,
    rimWidth: args.craterRimWidth,
    floorFlatness: args.craterFloorFlatness,
    degradedDepthRatio: args.craterDegradedDepthRatio,
    freshnessExponent: args.craterFreshnessExponent,
    breakRadius: args.craterBreakRadius,
    steepExponent: args.craterSteepExponent,
  };
}

/**
 * Build a crater from an explicit shape.
 *
 * Fresh (freshness 1): rim-to-floor depth / diameter = the fresh depth ratio,
 * rim = rimHeight * diameter (scaled down with the fresh depth ratio for
 * craters that form shallow), narrow crest blend, full ejecta blanket.
 * Degraded (freshness 0): depth/diameter = degradedDepthRatio, no rim, wide
 * rounded shoulder.
 */
export function createCrater(shape: CraterShape, params: CraterParams): Crater {
  const { radius } = shape;
  const freshness = clamp01(shape.freshness);
  const degradedDepthRatio = params.degradedDepthRatio ?? DEFAULT_DEGRADED_DEPTH_RATIO;
  const diameter = 2 * radius;

  const freshRatio = shape.freshDepthRatio ?? params.depthRatio;
  const depthOverDiameter = degradedDepthRatio + (freshRatio - degradedDepthRatio) * freshness;
  // Rims erode faster than bowls fill in
  const rimScale = params.depthRatio > 0 ? freshRatio / params.depthRatio : 1;
  const rimHeight = diameter * params.rimHeight * rimScale * freshness * Math.sqrt(freshness);
  // Depth ratios are measured from the rim crest; the floor lies that far
  // below the crest, not below the surrounding surface
  const depth = diameter * depthOverDiameter * (shape.depthScale ?? 1) - rimHeight;
  const blend = depth * (BLEND_DEGRADED + (BLEND_FRESH - BLEND_DEGRADED) * freshness);

  const sizeFlatness = smoothstep01(
    (radius - FLAT_FLOOR_START_RADIUS) / (FLAT_FLOOR_FULL_RADIUS - FLAT_FLOOR_START_RADIUS)
  );
  const flatness = clamp01(params.floorFlatness + 0.6 * sizeFlatness);
  const floorMix = 1 - 0.75 * flatness;

  const cutoff = 1 + Math.max(params.rimWidth, MIN_EJECTA_EXTENT);

  const h = shape.harmonics ?? [];
  const h2c = h[0] ?? 0;
  const h2s = h[1] ?? 0;
  const h3c = h[2] ?? 0;
  const h3s = h[3] ?? 0;
  const h4c = h[4] ?? 0;
  const h4s = h[5] ?? 0;
  const h5c = h[6] ?? 0;
  const h5s = h[7] ?? 0;
  // Upper bound of the radius scale 1 + sum(harmonics) over all angles
  const maxScale =
    1 + Math.hypot(h2c, h2s) + Math.hypot(h3c, h3s) + Math.hypot(h4c, h4s) + Math.hypot(h5c, h5s);
  const influenceRadius = cutoff * radius * maxScale;

  return {
    centerX: shape.centerX,
    centerZ: shape.centerZ,
    radius,
    freshness,
    depth,
    rimHeight,
    blend,
    floorMix,
    cutoff,
    influenceRadius,
    h2c,
    h2s,
    h3c,
    h3s,
    h4c,
    h4s,
    h5c,
    h5s,
    invRadius: 1 / radius,
    influenceSq: influenceRadius * influenceRadius,
    invCutoffSpan: 1 / (cutoff - 1),
  };
}

/**
 * Height contribution of one crater at an offset (dx, dz) from its center.
 *
 * With s = r / (R * angularScale):
 *   bowl(s)   = (depth + rim) * s² * (mix + (1 - mix) * s²) - depth
 *   ejecta(s) = rim * s^-3 * window(s),  window = (1 - u²)², u = (s-1)/(cutoff-1)
 *   height    = smoothMin(bowl, ejecta, blend)        for s < cutoff, else 0
 *
 * The bowl rises through the rim while the ejecta falls, so their smooth
 * minimum is a rounded crest whose width grows with `blend`. The window has
 * zero value and slope at the cutoff and zero slope at s = 1, and the bowl is
 * always more than `blend` above the ejecta by s = 1.5 (the minimum cutoff),
 * so the profile is C1 everywhere and exactly 0 from the cutoff outward.
 */
export function craterHeight(crater: Crater, dx: number, dz: number): number {
  const distanceSq = dx * dx + dz * dz;
  if (distanceSq >= crater.influenceSq) return 0;

  let s = 0;
  if (distanceSq > 1e-18) {
    const distance = Math.sqrt(distanceSq);
    const invDistance = 1 / distance;
    // cos/sin of n * angle by angle-addition recurrence (no atan2)
    const c1 = dx * invDistance;
    const s1 = dz * invDistance;
    const c2 = c1 * c1 - s1 * s1;
    const s2 = 2 * c1 * s1;
    const c3 = c2 * c1 - s2 * s1;
    const s3 = s2 * c1 + c2 * s1;
    const c4 = c2 * c2 - s2 * s2;
    const s4 = 2 * c2 * s2;
    const c5 = c4 * c1 - s4 * s1;
    const s5 = s4 * c1 + c4 * s1;
    const scale =
      1 +
      crater.h2c * c2 +
      crater.h2s * s2 +
      crater.h3c * c3 +
      crater.h3s * s3 +
      crater.h4c * c4 +
      crater.h4s * s4 +
      crater.h5c * c5 +
      crater.h5s * s5;
    s = (distance * crater.invRadius) / scale;
    if (s >= crater.cutoff) return 0;
  }

  const ss = s * s;
  const mix = crater.floorMix;
  const bowl = (crater.depth + crater.rimHeight) * ss * (mix + (1 - mix) * ss) - crater.depth;
  // Inside half the radius the ejecta curve is far more than `blend` above
  // the bowl (blend <= 0.6 * depth), so the smooth-min is just the bowl.
  if (ss < 0.25) return bowl;

  let ejecta = crater.rimHeight / (s * ss);
  if (s > 1) {
    const u = (s - 1) * crater.invCutoffSpan;
    const window = 1 - u * u;
    ejecta *= window * window;
  }

  const blend = crater.blend;
  const diff = bowl - ejecta;
  if (diff >= blend) return ejecta;
  if (diff <= -blend) return bowl;
  // Cubic polynomial smooth-min (C2 in its inputs)
  const t = 1 - Math.abs(diff) / blend;
  return (diff < 0 ? bowl : ejecta) - (t * t * t * blend) / 6;
}

/**
 * Radial profile of a crater in polar form (distance + angle around the
 * center). Convenience wrapper around craterHeight.
 */
export function craterHeightProfile(distance: number, angle: number, crater: Crater): number {
  return craterHeight(crater, distance * Math.cos(angle), distance * Math.sin(angle));
}

/**
 * Canonical evaluation order: largest first, ties broken by position. Every
 * consumer sums contributions in this order, so two chunks that share a
 * vertex add the same numbers in the same sequence and agree exactly.
 */
export function compareCraters(a: Crater, b: Crater): number {
  return b.radius - a.radius || a.centerX - b.centerX || a.centerZ - b.centerZ;
}
