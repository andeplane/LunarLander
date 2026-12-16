import { RockBuilder } from '../environment/RockBuilder';
import { hashToUnit, rockHeightRatio } from '../environment/rockPrototypes';
import type { PebbleStamp } from '../shaders/regolithDetail';
import { FINE_PEBBLE_FREQUENCY, MEDIUM_PEBBLE_FREQUENCY } from '../shaders/regolithTiling';
import { PEBBLE_TILE_SIZE, type PebbleView, pebbleInWindow } from './pebbleLod';
import { MIN_FINE_RADIUS, PebbleAtlas, type PlacedPebble } from './pebblePlacement';

export const PEBBLE_SHAPES = 8;
export const PEBBLE_DETAILS = [0, 1, 4, 11] as const;
// Four interleaved instance attributes, followed by a CPU-only shape index.
export const INSTANCE_STRIDE = 15;
export const FIELD_STRIDE = INSTANCE_STRIDE + 1;

// Four interleaved GPU attributes. The worker temporarily stores the previous
// draw-list index in the arrival-time slot until the renderer restores it.
export const FIELD = {
  x: 0,
  y: 1,
  z: 2,
  radius: 3,
  height: 4,
  cosine: 5,
  sine: 6,
  arrival: 7,
  slopeX: 8,
  slopeZ: 9,
  tone: 10,
  burial: 11,
  widthX: 12,
  widthZ: 13,
  variation: 14,
  shape: INSTANCE_STRIDE,
} as const;
const POSITION_SCALE = 512;
const POSITION_HASH = 0x8da6b343;
const TILE_PAD = PEBBLE_TILE_SIZE * 1.5;
const BAND_RADII = [0.0048, 0.008, Infinity];
const BAND_SIZE = { fine: 2, medium: 10 };
const HALF_CELL = 0.5;

function prototype(key: number) {
  const shape = key % PEBBLE_SHAPES;
  const wear = hashToUnit(shape + 53);
  const source = RockBuilder.generate(shape, {
    archetype: 'fragment',
    detail: PEBBLE_DETAILS[Math.floor(key / PEBBLE_SHAPES)],
    roughness: 1.7 + 1.3 * wear,
    bevel: 1.05 + 1.45 * wear,
    edgeSnap: 0.12,
    creaseAngle: 52 + 14 * wear,
  });
  source.scale(2, 1 / rockHeightRatio(shape), 2);
  return {
    position: source.getAttribute('position').array as Float32Array,
    normal: source.getAttribute('normal').array as Float32Array,
    index: source.getIndex()?.array as Uint16Array | Uint32Array,
  };
}
export type ChipPrototype = ReturnType<typeof prototype>;

export interface PebbleWindow {
  stones: Float32Array;
  shapes?: ChipPrototype[];
}

export interface PebbleRequest {
  view: PebbleView;
  /** Sent once, when opening the worker. */
  stamps?: readonly PebbleStamp[];
}

function pack(stones: PlacedPebble[]) {
  const data = new Float32Array(stones.length * FIELD_STRIDE);
  for (let i = 0; i < stones.length; i++) {
    writeStone(data, i * FIELD_STRIDE, stones[i]);
  }
  return data;
}

function writeStone(data: Float32Array, at: number, p: PlacedPebble) {
  data[at + FIELD.x] = p.x;
  data[at + FIELD.z] = p.z;
  data[at + FIELD.radius] = p.radius;
  data[at + FIELD.height] = p.height;
  data[at + FIELD.cosine] = Math.cos(p.angle);
  data[at + FIELD.sine] = Math.sin(p.angle);
  data[at + FIELD.y] = NaN; // The renderer samples the displayed terrain.
  data[at + FIELD.tone] = Math.min(1, Math.max(0, p.stamp.tone * 2.2 + 0.55));
  data[at + FIELD.burial] = p.burial;
  const r = p.stamp.outline;
  data[at + FIELD.widthX] = (r[0] + r[3]) / 2;
  data[at + FIELD.widthZ] = (r[1] + r[2] + r[4] + r[5]) / 4;
  // Adjacent marks have similar atlas coordinates. Choose the actual fragment
  // and its mineral exposure independently at each world-space position.
  const seed =
    Math.imul(Math.round(p.x * POSITION_SCALE), POSITION_HASH) ^ Math.round(p.z * POSITION_SCALE);
  const variety = hashToUnit(seed) * PEBBLE_SHAPES;
  const shape = Math.floor(variety);
  data[at + FIELD.variation] = variety - shape;
  data[at + FIELD.shape] = shape;
}

interface CachedTile {
  stones: Float32Array;
  // Previous draw-list slot plus one, zero if the stone was outside that window.
  slots: Uint32Array;
}

interface StoneBand {
  atlas: PebbleAtlas;
  fine: boolean;
  maxRadius: number;
  tileSize: number;
  tiles: Map<string, CachedTile>;
}

/** Cache immutable placements in size bands. Only the larger marks need distant tiles. */
export class PebbleField {
  private readonly bands: StoneBand[] = [];
  private builtShapes = false;

  constructor(stamps: readonly PebbleStamp[]) {
    for (const fine of [true, false]) {
      const frequency = fine ? FINE_PEBBLE_FREQUENCY : MEDIUM_PEBBLE_FREQUENCY;
      let lower = 0;
      for (const upper of BAND_RADII) {
        const group = stamps.filter(
          (s) =>
            s.radius >= lower &&
            s.radius < upper &&
            (!fine || s.radius / frequency >= MIN_FINE_RADIUS)
        );
        lower = upper;
        if (!group.length) continue;
        this.bands.push({
          atlas: new PebbleAtlas(group),
          fine,
          tileSize: fine ? BAND_SIZE.fine : BAND_SIZE.medium,
          maxRadius: Math.max(...group.map((s) => s.radius)) / frequency,
          tiles: new Map(),
        });
      }
    }
  }

  window(view: PebbleView): PebbleWindow {
    const search = createSearch(view);
    const chunks: StoneChunk[] = [];
    let count = 0;
    for (const band of this.bands) count = collectBand(band, search, chunks, count);
    const data = new Float32Array(count * FIELD_STRIDE);
    let out = 0;
    for (const { tile, indices, previous } of chunks)
      for (const at of indices) {
        for (let j = 0; j < FIELD_STRIDE; j++) data[out + j] = tile[at + j];
        data[out + FIELD.arrival] = (previous[at / FIELD_STRIDE] ?? 0) - 1;
        out += FIELD_STRIDE;
      }
    const result: PebbleWindow = { stones: data };
    if (count > 0 && !this.builtShapes) {
      result.shapes = Array.from({ length: PEBBLE_SHAPES * PEBBLE_DETAILS.length }, (_, i) =>
        prototype(i)
      );
      this.builtShapes = true;
    }
    return result;
  }
}

interface StoneChunk {
  tile: Float32Array;
  indices: number[];
  previous: Uint32Array;
}

function createSearch(view: PebbleView) {
  const cx = (view.x + HALF_CELL) * PEBBLE_TILE_SIZE;
  const cz = (view.z + HALF_CELL) * PEBBLE_TILE_SIZE;
  // A steep viewing angle can end the search before the maximum optical distance.
  const groundLimit =
    view.up < 0
      ? (view.floor - TILE_PAD) / view.up
      : view.down < 0
        ? (view.ceiling + TILE_PAD) / -view.down
        : Infinity;
  return { view, cx, cz, groundLimit };
}
type Search = ReturnType<typeof createSearch>;

function collectBand(band: StoneBand, search: Search, chunks: StoneChunk[], start: number) {
  const { view, cx, cz, groundLimit } = search;
  const { tileSize, maxRadius } = band;
  if (!pebbleInWindow(view, 0, 0, maxRadius, TILE_PAD)) {
    band.tiles.clear();
    return start;
  }
  const radius = Math.min(maxRadius, Math.max(0, groundLimit));
  const reach = maxRadius * view.range;
  const extent = (support: number) => Math.min(reach, radius * support) + TILE_PAD;
  const [east, south, west, north] = view.support;
  const keep = new Map<string, CachedTile>();
  const window = { band, search, radius, keep, chunks };
  let count = start;
  for (
    let z = Math.floor((cz - extent(north)) / tileSize);
    z <= Math.floor((cz + extent(south)) / tileSize);
    z++
  ) {
    for (
      let x = Math.floor((cx - extent(west)) / tileSize);
      x <= Math.floor((cx + extent(east)) / tileSize);
      x++
    ) {
      count += collectTile(window, { x, z }, count);
    }
  }
  band.tiles = keep;
  return count;
}

interface BandWindow {
  band: StoneBand;
  search: Search;
  radius: number;
  keep: Map<string, CachedTile>;
  chunks: StoneChunk[];
}

function collectTile(
  { band, search, radius, keep, chunks }: BandWindow,
  { x, z }: { x: number; z: number },
  start: number
) {
  const { view, cx, cz } = search;
  const { tileSize, maxRadius } = band;
  const dx = (x + HALF_CELL) * tileSize - cx,
    dz = (z + HALF_CELL) * tileSize - cz;
  if (!pebbleInWindow(view, dx, dz, maxRadius, TILE_PAD + tileSize * Math.SQRT1_2, radius))
    return 0;
  const key = `${x},${z}`;
  const cached = band.tiles.get(key);
  const tile = cached?.stones ?? pack(band.atlas.tile({ x, z, fine: band.fine, tileSize }));
  const slots = new Uint32Array(tile.length / FIELD_STRIDE);
  keep.set(key, { stones: tile, slots });
  const indices: number[] = [];
  for (let at = 0; at < tile.length; at += FIELD_STRIDE) {
    const width =
      tile[at + FIELD.radius] * Math.max(tile[at + FIELD.widthX], tile[at + FIELD.widthZ]);
    if (
      pebbleInWindow(
        view,
        tile[at + FIELD.x] - cx,
        tile[at + FIELD.z] - cz,
        width,
        TILE_PAD,
        radius
      )
    ) {
      slots[at / FIELD_STRIDE] = start + indices.length + 1;
      indices.push(at);
    }
  }
  if (indices.length) chunks.push({ tile, indices, previous: cached?.slots ?? new Uint32Array(0) });
  return indices.length;
}
