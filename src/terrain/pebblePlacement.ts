import alea from 'alea';
import { createNoise2D } from 'simplex-noise';
import type { PebbleStamp } from '../shaders/regolithDetail';
import {
  FINE_PEBBLE_FREQUENCY,
  MEDIUM_PEBBLE_FREQUENCY,
  patchTransform,
} from '../shaders/regolithTiling';

import { PEBBLE_TILE_SIZE } from './pebbleLod';

export interface PlacedPebble {
  x: number;
  z: number;
  radius: number;
  height: number;
  burial: number;
  angle: number;
  stamp: PebbleStamp;
}

const BINS = 16;
const PATCH_MARGIN = 1.001;
const MIN_WEIGHT = 0.23;
export const MIN_FINE_RADIUS = 0.017;
const MEDIUM_OFFSET = { u: 0.37, v: 0.11 };
const BURIAL = { base: 0.32, variation: 0.3, edge: 0.13, noise: 0.17, scale: 0.21 };
const SIZE = {
  radius: 0.79,
  blend: 0.21,
  height: 0.86,
  variation: 0.94,
  frequency: 17.19,
  exponent: 0.75,
};

interface Cell {
  x: number;
  z: number;
}
interface Tile extends Cell {
  fine: boolean;
  tileSize?: number;
}
interface TileBounds {
  fine: boolean;
  frequency: number;
  offsetU: number;
  offsetV: number;
  x0: number;
  z0: number;
  x1: number;
  z1: number;
  u0: number;
  v0: number;
  extent: number;
}

// Keep some patches dusty and others more exposed without moving their stones.
const exposure = createNoise2D(alea('regolith burial'));
const SKEW = 0.57735027;
const STRETCH = 1.15470054;
const SCALE = 3.464;

/** The cubed barycentric weight used by moonPatchWeights at this stone's centre. */
function patchWeight({ u, v }: { u: number; v: number }, { x: vx, z: vz }: Cell) {
  const qx = (u - SKEW * v) * SCALE,
    qz = v * STRETCH * SCALE;
  const bx = Math.floor(qx),
    bz = Math.floor(qz);
  const fx = qx - bx,
    fz = qz - bz,
    top = 1 - fx - fz;
  const a = Math.abs(top) ** 3,
    // b weighs vertex (bx, bz+1), c vertex (bx+1, bz); in the upper triangle those are 1 - fx
    // and 1 - fz, matching moonPatchWeights in regolithTiling.ts
    b = (top > 0 ? fz : 1 - fx) ** 3,
    c = (top > 0 ? fx : 1 - fz) ** 3;
  if (vx === bx && vz === bz + 1) return b / (a + b + c);
  if (vx === bx + 1 && vz === bz) return c / (a + b + c);
  const diagonal = top > 0 ? 0 : 1;
  return vx === bx + diagonal && vz === bz + diagonal ? a / (a + b + c) : 0;
}

function tileBounds({ x: tx, z: tz, fine, tileSize = PEBBLE_TILE_SIZE }: Tile): TileBounds {
  const frequency = fine ? FINE_PEBBLE_FREQUENCY : MEDIUM_PEBBLE_FREQUENCY;
  const offsetU = fine ? 0 : MEDIUM_OFFSET.u,
    offsetV = fine ? 0 : MEDIUM_OFFSET.v;
  const x0 = tx * tileSize,
    z0 = tz * tileSize;
  const x1 = x0 + tileSize,
    z1 = z0 + tileSize;
  const extent = tileSize * frequency;
  const u0 = x0 * frequency + offsetU,
    v0 = z0 * frequency + offsetV;
  return { fine, frequency, offsetU, offsetV, x0, z0, x1, z1, u0, v0, extent };
}

function atlasBounds({ x: px, z: pz }: Cell, { u0, v0, extent }: TileBounds) {
  // Clip to the hexagon's bounding box before looking up atlas bins. A fine
  // world tile spans many transformed patches, each covering only a fraction of it.
  const patchV = pz / (STRETCH * SCALE),
    patchU = px / SCALE + SKEW * patchV;
  const loU = Math.max(u0, patchU - PATCH_MARGIN / SCALE),
    hiU = Math.min(u0 + extent, patchU + PATCH_MARGIN / SCALE);
  const loV = Math.max(v0, patchV - PATCH_MARGIN / (STRETCH * SCALE)),
    hiV = Math.min(v0 + extent, patchV + PATCH_MARGIN / (STRETCH * SCALE));
  if (loU >= hiU || loV >= hiV) return;
  const t = patchTransform(px, pz);
  const centerU = (loU + hiU) / 2,
    centerV = (loV + hiV) / 2;
  const halfU = (hiU - loU) / 2,
    halfV = (hiV - loV) / 2;
  const midU = t.c * centerU - t.s * centerV + t.u,
    midV = t.s * centerU + t.c * centerV + t.v;
  const spanU = Math.abs(t.c) * halfU + Math.abs(t.s) * halfV;
  const spanV = Math.abs(t.s) * halfU + Math.abs(t.c) * halfV;
  return {
    t,
    minX: Math.floor((midU - spanU) * BINS),
    maxX: Math.floor((midU + spanU) * BINS),
    minZ: Math.floor((midV - spanV) * BINS),
    maxZ: Math.floor((midV + spanV) * BINS),
  };
}

interface Placement {
  tile: TileBounds;
  cell: Cell;
  t: ReturnType<typeof patchTransform>;
  output: PlacedPebble[];
}

function placeStamp({ tile, cell, t, output }: Placement, bin: Cell, stamp: PebbleStamp) {
  const { fine, frequency, offsetU, offsetV, x0, z0, x1, z1 } = tile;
  const { x: bx, z: bz } = bin;
  const radius = stamp.radius / frequency;
  // The smallest grains stay in the normal map.
  if (fine && radius < MIN_FINE_RADIUS) return;
  const du = stamp.u + Math.floor(bx / BINS) - t.u;
  const dv = stamp.v + Math.floor(bz / BINS) - t.v;
  const u = t.c * du + t.s * dv,
    v = -t.s * du + t.c * dv;
  const x = (u - offsetU) / frequency,
    z = (v - offsetV) / frequency;
  if (x < x0 || x >= x1 || z < z0 || z >= z1) return;
  const weight = patchWeight({ u, v }, cell);
  if (weight < MIN_WEIGHT) return;
  output.push({
    x,
    z,
    burial:
      BURIAL.base +
      BURIAL.variation * stamp.u +
      BURIAL.edge * (1 - weight) +
      BURIAL.noise * exposure(x * BURIAL.scale, z * BURIAL.scale),
    radius: radius * (SIZE.radius + SIZE.blend * weight),
    height:
      (stamp.height / frequency) *
      (SIZE.height + SIZE.variation * ((stamp.u * SIZE.frequency) % 1)) *
      weight ** SIZE.exponent,
    angle: stamp.angle - t.angle,
    stamp,
  });
}

/** Invert each overlapping material patch to find the *actual* stamped rocks in a world tile. */
export class PebbleAtlas {
  private readonly bins: PebbleStamp[][] = Array.from({ length: BINS ** 2 }, () => []);

  constructor(stamps: readonly PebbleStamp[]) {
    for (const stamp of stamps)
      this.bins[Math.floor(stamp.v * BINS) * BINS + Math.floor(stamp.u * BINS)].push(stamp);
  }

  tile(request: Tile): PlacedPebble[] {
    const tile = tileBounds(request);
    const { u0, v0, extent } = tile;
    const output: PlacedPebble[] = [];
    const minX = Math.floor((u0 - SKEW * (v0 + extent)) * SCALE);
    const maxX = Math.ceil((u0 + extent - SKEW * v0) * SCALE);
    const minZ = Math.floor(v0 * STRETCH * SCALE);
    const maxZ = Math.ceil((v0 + extent) * STRETCH * SCALE);
    for (let z = minZ; z <= maxZ; z++) {
      for (let x = minX; x <= maxX; x++) this.collectPatch({ x, z }, tile, output);
    }
    return output;
  }

  private collectPatch(cell: Cell, tile: TileBounds, output: PlacedPebble[]) {
    const patch = atlasBounds(cell, tile);
    if (!patch) return;
    const placement = { tile, cell, output, t: patch.t };
    for (let z = patch.minZ; z <= patch.maxZ; z++) {
      for (let x = patch.minX; x <= patch.maxX; x++) {
        const bin = (z & (BINS - 1)) * BINS + (x & (BINS - 1));
        const location = { x, z };
        for (const stamp of this.bins[bin]) placeStamp(placement, location, stamp);
      }
    }
  }
}
