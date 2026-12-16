import type { NoiseFunction3D } from 'simplex-noise';
import type { Vector3 } from 'three';
import { type CutBody, randomDirection, range } from './rockBody';

/** Hermite smoothstep of x between edge0 and edge1. */
function smoothstep(edge0: number, edge1: number, x: number): number {
  const t = Math.min(1, Math.max(0, (x - edge0) / (edge1 - edge0)));
  return t * t * (3 - 2 * t);
}

/** Integer hash to [0, 1) of a 3D lattice cell and a salt. */
function cellHash(ix: number, iy: number, iz: number, salt: number): number {
  let h = Math.imul(ix, 0x8da6b343) ^ Math.imul(iy, 0xd8163841) ^ Math.imul(iz, 0xcb1ab31f);
  h = Math.imul(h ^ salt ^ (h >>> 15), 0x2c1b3c6d);
  h = Math.imul(h ^ (h >>> 12), 0x297a2d39);
  h ^= h >>> 15;
  return (h >>> 0) / 4294967296;
}

/** One layer of scattered bowl-shaped dents (cellular noise). */
interface DentLayer {
  /** Cells per prototype unit. */
  readonly frequency: number;
  /** Dent radius as a fraction of the cell size (at most 0.5). */
  readonly radius: number;
  /** Deepest dent, prototype units. */
  readonly depth: number;
  /** Share of cells that hold a dent. */
  readonly coverage: number;
  readonly salt: number;
}

/**
 * Sum of the dents of one layer at a point: cells of 1 / frequency each
 * hold at most one spherical-cap-like bowl (depth·(1 - (d/R)²)²) whose
 * center is jittered inside the cell, so only the 2×2×2 nearest cells can
 * reach the point.
 */
function dentDepth(layer: DentLayer, { x, y, z }: Vector3): number {
  const fx = x * layer.frequency;
  const fy = y * layer.frequency;
  const fz = z * layer.frequency;
  const bx = Math.floor(fx - 0.5);
  const by = Math.floor(fy - 0.5);
  const bz = Math.floor(fz - 0.5);
  const radius = layer.radius;
  const jitter = 0.5 - radius;
  let total = 0;
  for (let cx = bx; cx <= bx + 1; cx++) {
    for (let cy = by; cy <= by + 1; cy++) {
      for (let cz = bz; cz <= bz + 1; cz++) {
        const pick = cellHash(cx, cy, cz, layer.salt);
        if (pick >= layer.coverage) {
          continue;
        }
        const dx = fx - (cx + 0.5 + jitter * (cellHash(cx, cy, cz, layer.salt + 1) * 2 - 1));
        const dy = fy - (cy + 0.5 + jitter * (cellHash(cx, cy, cz, layer.salt + 2) * 2 - 1));
        const dz = fz - (cz + 0.5 + jitter * (cellHash(cx, cy, cz, layer.salt + 3) * 2 - 1));
        // Each dent has its own size, from half to the full radius
        const size = radius * (0.5 + 0.5 * (pick / layer.coverage));
        const t = (dx * dx + dy * dy + dz * dz) / (size * size);
        if (t < 1) {
          const bowl = 1 - t;
          total += layer.depth * (0.4 + 0.6 * (pick / layer.coverage)) * bowl * bowl;
        }
      }
    }
  }
  return total;
}

/**
 * Edge rounding width, in prototype units (the stretched body spans about
 * one unit). Scaled per point by BEVEL_SPREAD, so some edges stay crisp and
 * others are worn round.
 */
const BEVEL_RANGE: readonly [number, number] = [0.014, 0.028];
/** Per-point bevel width factor: [crisp, worn]. */
const BEVEL_SPREAD: readonly [number, number] = [0.12, 2.2];
/** Width of the rounded strip of an edge, in bevel widths. */
export const BEVEL_STRIP = 3;
/**
 * Edges are snapped (kept on the sharp body's edge line) unless their
 * rounded strip spans this many vertex spacings: narrower roundings would
 * only be sampled as a zig-zag.
 */
export const SNAP_STRIP_RATIO = 2.5;

/**
 * The natural surface of a rock in stretched space (the body's proportions,
 * before the resting rotation and normalization):
 *
 * - shape: the cut body with its edges and corners rounded by an
 *   exponential smooth-min over the radial hit distances of its planes (and
 *   of the stretched sphere they cut), with a rounding width that varies
 *   over the surface;
 * - relief, pushed radially so the surface stays star-shaped: broad face
 *   undulation, fracture ledges (a soft sawtooth across a random direction,
 *   in patches), spall scars and zap pits (cellular dents), joint cracks
 *   and fine grain.
 *
 * Relief layers too fine for a mesh's vertex spacing fade out (band
 * limiting), so a coarse tier is a smoothed sampling of the same surface
 * instead of an aliased one. Everything is seeded per shape and independent
 * of the detail.
 */
export class RockSurface {
  /** Stretched-space planes, flat [nx, ny, nz, d]. */
  private readonly planes: Float64Array;
  private readonly hits: Float64Array;
  private readonly inverseStretch: [number, number, number];
  private readonly bevel: number;
  private readonly noise: NoiseFunction3D;
  private readonly roughness: number;
  /** Fracture ledges: unit direction and ledges per unit. */
  private readonly ledgeDirection: [number, number, number] = [0, 1, 0];
  private readonly ledgeFrequency: number;
  private readonly dents: readonly DentLayer[];
  /** Joint cracks, flat [nx, ny, nz, offset, half width] per crack. */
  private readonly cracks: number[] = [];
  /** Band-limiting weights of the relief layers for the current mesh spacing. */
  private broadWeight = 1;
  private broadFineWeight = 1;
  private ledgeWeight = 1;
  private crackWeight = 1;
  private grainWeight = 1;
  private grainFineWeight = 1;
  private readonly dentWeights: number[];

  constructor(
    body: CutBody,
    noise: NoiseFunction3D,
    random: () => number,
    options: { roughness: number; bevel: number }
  ) {
    const [sx, sy, sz] = body.stretch;
    this.inverseStretch = [1 / sx, 1 / sy, 1 / sz];
    const source = body.getPlanes();
    this.planes = new Float64Array(source.length);
    for (let i = 0; i < source.length; i += 4) {
      // n·p <= d in unit space is (n / s)·q <= d in stretched space q = s·p
      const nx = source[i] / sx;
      const ny = source[i + 1] / sy;
      const nz = source[i + 2] / sz;
      const length = Math.hypot(nx, ny, nz);
      this.planes[i] = nx / length;
      this.planes[i + 1] = ny / length;
      this.planes[i + 2] = nz / length;
      this.planes[i + 3] = source[i + 3] / length;
    }
    this.hits = new Float64Array(source.length / 4);
    this.noise = noise;
    this.roughness = options.roughness;
    this.bevel = options.bevel * range(random, BEVEL_RANGE[0], BEVEL_RANGE[1]);
    randomDirection(random, this.ledgeDirection);
    this.ledgeFrequency = range(random, 6, 9);
    const crackCount = 1 + Math.floor(random() * 3);
    const crackDirection: [number, number, number] = [0, 0, 0];
    for (let i = 0; i < crackCount; i++) {
      randomDirection(random, crackDirection);
      this.cracks.push(
        crackDirection[0],
        crackDirection[1],
        crackDirection[2],
        range(random, -0.25, 0.25),
        range(random, 0.005, 0.009)
      );
    }
    const salt = Math.floor(random() * 0x7fffffff);
    this.dents = [
      // Spall scars
      { frequency: 3.2, radius: 0.42, depth: 0.02, coverage: 0.5, salt },
      // Smaller chips
      { frequency: 7.5, radius: 0.38, depth: 0.0055, coverage: 0.3, salt: salt + 101 },
      // Zap pits
      { frequency: 19, radius: 0.3, depth: 0.0022, coverage: 0.35, salt: salt + 202 },
    ];
    this.dentWeights = this.dents.map(() => 1);
  }

  /**
   * Fade out relief finer than a mesh can carry. `spacing` is the vertex
   * spacing in prototype units; a layer of wavelength λ is kept fully when
   * λ >= 4·spacing and dropped when λ <= 2·spacing.
   */
  setSpacing(spacing: number): void {
    const weight = (wavelength: number): number => smoothstep(2 * spacing, 4 * spacing, wavelength);
    this.broadWeight = weight(1 / 1.7);
    this.broadFineWeight = weight(1 / 3.6);
    this.ledgeWeight = weight(1 / this.ledgeFrequency);
    this.crackWeight = weight(0.04);
    this.grainWeight = weight(1 / 22);
    this.grainFineWeight = weight(1 / 47);
    for (let i = 0; i < this.dents.length; i++) {
      // A bowl is about as wide as its radius
      const layer = this.dents[i];
      this.dentWeights[i] = weight((2 * layer.radius) / layer.frequency);
    }
  }

  /** Rounding width at a stretched-space unit direction. */
  bevelAt({ x: vx, y: vy, z: vz }: Vector3): number {
    if (this.bevel <= 0) {
      return 0;
    }
    const n = this.noise(vx * 1.9 + 41.7, vy * 1.9 - 13.1, vz * 1.9 + 7.9);
    const t = smoothstep(-0.55, 0.65, n);
    return this.bevel * (BEVEL_SPREAD[0] + (BEVEL_SPREAD[1] - BEVEL_SPREAD[0]) * t);
  }

  /**
   * Distance from the center to the rounded body along a stretched-space unit
   * direction: -k·ln Σ exp(-hᵢ / k) over the plane and sphere hits hᵢ, which
   * equals the nearest hit away from edges and blends neighbouring faces
   * over a width of about k where they meet.
   */
  shapeRadius({ x: vx, y: vy, z: vz }: Vector3, k: number): number {
    const planes = this.planes;
    const hits = this.hits;
    const [ix, iy, iz] = this.inverseStretch;
    const sphere = 1 / Math.hypot(vx * ix, vy * iy, vz * iz);
    let nearest = sphere;
    for (let i = 0, p = 0; i < planes.length; i += 4, p++) {
      const along = planes[i] * vx + planes[i + 1] * vy + planes[i + 2] * vz;
      const hit = along > 1e-9 ? planes[i + 3] / along : Number.POSITIVE_INFINITY;
      hits[p] = hit;
      if (hit < nearest) {
        nearest = hit;
      }
    }
    if (k <= 0) {
      return nearest;
    }
    const reach = nearest + 12 * k;
    let sum = sphere < reach ? Math.exp((nearest - sphere) / k) : 0;
    for (let p = 0; p < hits.length; p++) {
      if (hits[p] < reach) {
        sum += Math.exp((nearest - hits[p]) / k);
      }
    }
    return nearest - k * Math.log(sum);
  }

  /** Radial relief (prototype units, + outwards) at a stretched-space surface point. */
  relief(point: Vector3): number {
    const { x, y, z } = point;
    if (this.roughness === 0) {
      return 0;
    }
    const noise = this.noise;
    let height = 0;

    // Broad, gentle undulation of the faces
    height += this.broadWeight * 0.021 * noise(x * 1.7, y * 1.7, z * 1.7);
    height += this.broadFineWeight * 0.008 * noise(x * 3.6 + 11.3, y * 3.6 - 5.2, z * 3.6 + 2.9);

    // Fracture ledges: a soft sawtooth across the ledge direction (gentle
    // tread, steep riser), warped and present only in patches
    if (this.ledgeWeight > 0) {
      const [lx, ly, lz] = this.ledgeDirection;
      const warp = 0.55 * noise(x * 2.3 - 7.7, y * 2.3 + 3.1, z * 2.3 + 19.4);
      const t = (x * lx + y * ly + z * lz) * this.ledgeFrequency + warp;
      const fraction = t - Math.floor(t);
      const sawtooth = smoothstep(0.82, 1, fraction) - fraction;
      const patch = smoothstep(-0.15, 0.45, noise(x * 1.3 + 29.1, y * 1.3 - 31.7, z * 1.3 + 3.3));
      height += this.ledgeWeight * 0.011 * patch * sawtooth;
    }

    // Spall scars, chips and zap pits
    for (let i = 0; i < this.dents.length; i++) {
      if (this.dentWeights[i] > 0) {
        height -= this.dentWeights[i] * dentDepth(this.dents[i], point);
      }
    }

    // Joint cracks: narrow V-grooves along a few slightly wavy planes
    // through the rock, each running out somewhere along its length
    if (this.crackWeight > 0) {
      const cracks = this.cracks;
      for (let i = 0; i < cracks.length; i += 5) {
        const wobble = 0.025 * noise(x * 4.1 + i, y * 4.1 - i, z * 4.1 + 2 * i);
        const offset = Math.abs(
          x * cracks[i] + y * cracks[i + 1] + z * cracks[i + 2] - cracks[i + 3] + wobble
        );
        if (offset < cracks[i + 4]) {
          const fade = smoothstep(-0.2, 0.25, noise(x * 1.6 - 3 * i, y * 1.6 + i, z * 1.6 + 7));
          const v = 1 - offset / cracks[i + 4];
          height -= this.crackWeight * 0.006 * fade * v * v;
        }
      }
    }

    // Fine grain
    if (this.grainWeight > 0) {
      height += this.grainWeight * 0.0022 * noise(x * 22 + 5.5, y * 22 + 5.5, z * 22 + 5.5);
    }
    if (this.grainFineWeight > 0) {
      height += this.grainFineWeight * 0.0011 * noise(x * 47 - 8.1, y * 47 - 8.1, z * 47 - 8.1);
    }
    return this.roughness * height;
  }
}
