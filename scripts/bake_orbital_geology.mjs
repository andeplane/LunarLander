// Rebuild with Node 22.18+ from the repository root: node scripts/bake_orbital_geology.mjs
// The tile wraps in both axes. Height and slope are in tile-width units, independent
// of the physical span chosen by the renderer. All geology is in lunar coordinates.
import { writeFileSync } from 'node:fs';
import alea from 'alea';
import { DataUtils } from 'three';
import { craterHeight, createCrater } from '../src/terrain/craters.ts';

const size = 256;
const height = new Float64Array(size * size);
const tint = new Float64Array(size * size);
const rng = alea('orbital geology / highlands and maria / 3');
const tau = Math.PI * 2;
const index = (x, y) => (y & (size - 1)) * size + (x & (size - 1));
const clamp = (v, low, high) => Math.min(high, Math.max(low, v));
const fade = (v) => v * v * (3 - 2 * v);
const mix = (a, b, t) => a + (b - a) * t;

// Continuous periodic bedrock. A long fold marks the edge of a massif; the
// older, low-lying mare has smoother relief and darker basalt.
function noiseGrid(cells) {
  const values = Float64Array.from({ length: cells * cells }, () => rng() * 2 - 1);
  const sample = (x, y) =>
    values[(((y % cells) + cells) % cells) * cells + (((x % cells) + cells) % cells)];
  return (u, v) => {
    const x = u * cells,
      y = v * cells,
      i = Math.floor(x),
      j = Math.floor(y);
    const a = fade(x - i),
      b = fade(y - j);
    return mix(
      mix(sample(i, j), sample(i + 1, j), a),
      mix(sample(i, j + 1), sample(i + 1, j + 1), a),
      b
    );
  };
}
const province = noiseGrid(3),
  warp = noiseGrid(5),
  folds = noiseGrid(8),
  debris = noiseGrid(24);
for (let y = 0; y < size; y++)
  for (let x = 0; x < size; x++) {
    const u = (x + 0.5) / size,
      v = (y + 0.5) / size,
      i = index(x, y);
    const mare = province(u, v),
      twist = warp(u, v);
    const edge = Math.sin(tau * (2 * u + v + 0.18 * twist));
    const ridge = Math.exp(-12 * edge * edge);
    const highland = fade(clamp(0.48 + 0.8 * mare, 0, 1));
    const texture = folds(u + 0.045 * twist, v - 0.04 * twist);
    height[i] =
      0.009 * mare + highland * (0.01 * ridge + 0.0035 * texture + 0.00075 * debris(u, v));
    tint[i] = 0.88 + 0.23 * highland + 0.055 * ridge + 0.035 * texture;
  }

const params = {
  depthRatio: 0.18,
  rimHeight: 0.042,
  rimWidth: 1.6,
  floorFlatness: 0.24,
  degradedDepthRatio: 0.042,
};
function impact(u, v, radius, freshness, complex = false) {
  const r = radius * size;
  const h = Array.from({ length: 8 }, (_, i) => (rng() - 0.5) * (0.075 / (1 + (i >> 1))));
  const shape = createCrater(
    {
      centerX: u * size,
      centerZ: v * size,
      radius: r,
      freshness,
      freshDepthRatio: complex ? 0.12 : 0.18,
      harmonics: h,
    },
    params
  );
  const angle = tau * rng(),
    ax = Math.cos(angle),
    ay = Math.sin(angle);
  const rays = 5 + Math.floor(rng() * 4),
    rayPhase = rng() * tau;
  const reach = Math.ceil(shape.influenceRadius);
  const cx = shape.centerX,
    cy = shape.centerZ;
  for (let y = Math.floor(cy) - reach; y <= Math.ceil(cy) + reach; y++) {
    for (let x = Math.floor(cx) - reach; x <= Math.ceil(cx) + reach; x++) {
      const dx = x + 0.5 - cx,
        dy = y + 0.5 - cy,
        rel = Math.hypot(dx, dy) / r;
      if (rel > shape.influenceRadius / r) continue;
      const i = index(x, y),
        direction = (dx * ax + dy * ay) / (rel * r || 1);
      let cut = craterHeight(shape, dx, dy) / size;
      // An oblique impact casts more ejecta downrange. Rayed material has an
      // albedo signature with the same azimuth as the raised apron.
      const radial = Math.atan2(dy, dx);
      const ray =
        (0.5 + 0.5 * Math.cos(rays * radial + rayPhase + 0.45 * Math.sin(3 * radial))) ** 7;
      const apron = Math.max(0, 1 - Math.abs(rel - 1.22) / 1.22);
      cut += Math.max(0, cut) * (0.52 * direction + 0.3 * ray);
      if (complex && rel < 1) {
        const peakRadius = Math.hypot(dx / r + 0.09 * ax, dy / r + 0.09 * ay);
        cut += radius * 0.067 * Math.exp(-42 * peakRadius * peakRadius);
        cut += radius * 0.009 * Math.exp(-((rel - 0.76) ** 2) / 0.003);
      }
      height[i] += cut;
      const floor = Math.max(0, 1 - rel * rel);
      tint[i] += (0.26 * ray + 0.12 + 0.12 * direction) * apron * freshness - 0.13 * floor;
    }
  }
}
// A few old flooded basins and larger complex craters, followed by younger
// overprints. Small overlapping bowls interrupt the smooth floors of older ones.
impact(0.3, 0.48, 0.164, 0.91, true);
impact(0.79, 0.24, 0.116, 0.76, true);
impact(0.54, 0.87, 0.1, 0.28, true);
impact(0.92, 0.68, 0.076, 0.96);
for (const [count, minR, maxR] of [
  [13, 0.035, 0.072],
  [66, 0.014, 0.041],
  [280, 0.006, 0.02],
]) {
  for (let i = 0; i < count; i++) {
    const r = 1 / Math.sqrt(mix(1 / (maxR * maxR), 1 / (minR * minR), rng()));
    impact(rng(), rng(), r, 0.14 + 0.86 * rng() ** 1.3, r > 0.058);
  }
}

// Limit the maximum bilinear-cell slope (both directional differences may
// achieve their individual maxima at the same corner). Worldspace CCD uses
// this Lipschitz bound. Quantize height first, then derive the stored normals.
let steepest = 0;
for (let y = 0; y < size; y++)
  for (let x = 0; x < size; x++) {
    const a = height[index(x, y)],
      b = height[index(x + 1, y)],
      c = height[index(x, y + 1)],
      d = height[index(x + 1, y + 1)];
    steepest = Math.max(
      steepest,
      size *
        Math.hypot(
          Math.max(Math.abs(b - a), Math.abs(d - c)),
          Math.max(Math.abs(c - a), Math.abs(d - b))
        )
    );
  }
const verticalScale = Math.min(1, 0.96 / steepest);
for (let i = 0; i < height.length; i++)
  height[i] = DataUtils.fromHalfFloat(DataUtils.toHalfFloat(height[i] * verticalScale));
const out = Buffer.alloc(size * size * 8);
for (let y = 0; y < size; y++)
  for (let x = 0; x < size; x++) {
    const i = index(x, y),
      dx = ((height[index(x + 1, y)] - height[index(x - 1, y)]) * size) / 2,
      dy = ((height[index(x, y + 1)] - height[index(x, y - 1)]) * size) / 2;
    [height[i], dx, dy, clamp(tint[i], 0.58, 1.44)].forEach((value, channel) => {
      out.writeUInt16LE(DataUtils.toHalfFloat(value), 8 * i + 2 * channel);
    });
  }
const target = new URL('../src/orbit/geology-atlas.bin', import.meta.url);
writeFileSync(target, out);
console.log('Orbital geology baked:', out.length, 'bytes; height scale', verticalScale.toFixed(3));
