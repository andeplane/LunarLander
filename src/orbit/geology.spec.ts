import { DataUtils, HalfFloatType, LinearFilter, RepeatWrapping } from 'three';
import { describe, expect, it } from 'vitest';
import {
  createGeologyTexture,
  TERRAIN_MAX_HEIGHT,
  TERRAIN_MAX_SLOPE,
  TERRAIN_MIN_HEIGHT,
  terrainHeight,
} from './geology';

function measureTerrainChannels(texture: ReturnType<typeof createGeologyTexture>) {
  const { data, width: n } = texture.image;
  const words = data as Uint16Array;
  const val = (x: number, y: number, channel = 0) =>
    DataUtils.fromHalfFloat(words[4 * ((y % n) * n + (x % n)) + channel]);
  let low = 1,
    high = -1,
    steepest = 0,
    dark = 2,
    bright = 0;
  for (let y = 0; y < n; y++)
    for (let x = 0; x < n; x++) {
      const a = val(x, y),
        b = val(x + 1, y),
        c = val(x, y + 1),
        d = val(x + 1, y + 1);
      low = Math.min(low, a);
      high = Math.max(high, a);
      steepest = Math.max(
        steepest,
        n *
          Math.hypot(
            Math.max(Math.abs(b - a), Math.abs(d - c)),
            Math.max(Math.abs(c - a), Math.abs(d - b))
          )
      );
      dark = Math.min(dark, val(x, y, 3));
      bright = Math.max(bright, val(x, y, 3));
    }

  return { steepest, low, high, dark, bright, val };
}

describe('the orbital lunar surface', () => {
  it('ships slope-limited, periodic half-float height, normal and reflectance channels', () => {
    const texture = createGeologyTexture();
    expect(texture.type).toBe(HalfFloatType);
    expect(texture.wrapS).toBe(RepeatWrapping);
    expect(texture.wrapT).toBe(RepeatWrapping);
    expect(texture.magFilter).toBe(LinearFilter);
    const { steepest, low, high, dark, bright, val } = measureTerrainChannels(texture);
    expect(steepest).toBeLessThan(0.97);
    expect(low).toBeGreaterThan(-0.018);
    expect(low).toBeLessThan(-0.015);
    expect(high).toBeGreaterThan(0.008);
    expect(high).toBeLessThan(0.012);
    expect(dark).toBeLessThan(0.85);
    expect(bright).toBeGreaterThan(1.25);
    // The large rayed basin has both a central uplift and a crest outside its floor.
    expect(val(76, 122)).toBeGreaterThan(val(76, 110));
    expect(val(116, 122)).toBeGreaterThan(val(100, 122));
    texture.dispose();
  });
  it('remains continuous across projection boundaries, either pole and the antimeridian', () => {
    const height = (x: number, y: number, z: number) => {
      const inv = 1 / Math.hypot(x, y, z);
      return terrainHeight(x * inv, y * inv, z * inv);
    };
    const epsilon = 1e-7;
    for (const [x, y, z] of [
      [-1, 0, 0],
      [1, 0, 0],
      [0, 1, 0],
      [0, -1, 0],
      [0, 0, -1],
      [1, 1, 0],
      [1, 1, 1],
    ]) {
      const estimate = height(x, y, z);
      expect(Number.isFinite(estimate)).toBe(true);
      expect(Math.abs(height(x + epsilon, y, z - epsilon) - estimate)).toBeLessThan(1);
    }
  });
  it('has kilometre-scale relief and respects the flight solver height and slope bounds', () => {
    let min = Infinity,
      max = -Infinity;
    const metres = 0.5,
      step = metres / 1_737_400;
    for (let i = 0; i < 2000; i++) {
      const y = 1 - (2 * (i + 0.5)) / 2000,
        r = Math.sqrt(1 - y * y),
        phase = i * 2.39996323;
      const x = r * Math.cos(phase),
        z = r * Math.sin(phase);
      const h = terrainHeight(x, y, z);
      min = Math.min(min, h);
      max = Math.max(max, h);
      // An eastward great-circle step of exactly half a metre.
      const hh = terrainHeight(
        x * Math.cos(step) - (z / r) * Math.sin(step),
        y * Math.cos(step),
        z * Math.cos(step) + (x / r) * Math.sin(step)
      );
      expect(Math.abs(hh - h)).toBeLessThan(TERRAIN_MAX_SLOPE * metres);
    }
    expect(min).toBeGreaterThan(TERRAIN_MIN_HEIGHT);
    expect(max).toBeLessThan(TERRAIN_MAX_HEIGHT);
    expect(max - min).toBeGreaterThan(5000);
  });
});
