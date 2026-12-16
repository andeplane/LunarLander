import { describe, expect, it } from 'vitest';
import { ROCK_TIERS, rockTriangleBudget, sizeTierForDiameter } from '../environment/rockPrototypes';
import type { RockGenerationConfig } from '../types';
import { chunkAt, config, population } from './rockFixtures';
import {
  expectedRockCount,
  forEachRock,
  ROCK_FIELD_DEFAULTS,
  type RockChunk,
  rockDensityMultiplier,
  rockFieldMask,
  rockMinDiameterForLod,
} from './rockPlacement';

describe(rockFieldMask.name, () => {
  it('stays in [0, 1], with open plains and saturated fields both present', () => {
    let zeros = 0;
    let ones = 0;
    let sum = 0;
    const samples = 200 * 200;
    for (let i = 0; i < 200; i++) {
      for (let j = 0; j < 200; j++) {
        const value = rockFieldMask(42, i * 61.3 - 6000, j * 57.1 - 6000, 450);
        expect(value).toBeGreaterThanOrEqual(0);
        expect(value).toBeLessThanOrEqual(1);
        sum += value;
        if (value === 0) zeros++;
        if (value > 0.95) ones++;
      }
    }
    expect(zeros / samples).toBeGreaterThan(0.3);
    expect(ones / samples).toBeGreaterThan(0.01);
    // The mean the density normalization relies on
    expect(sum / samples).toBeGreaterThan(0.18);
    expect(sum / samples).toBeLessThan(0.29);
  });

  it('is a deterministic function of seed and world position', () => {
    const a = rockFieldMask(1, 123.4, -567.8, 450);
    const other = rockFieldMask(2, 123.4, -567.8, 450);
    expect(rockFieldMask(1, 123.4, -567.8, 450)).toBe(a);
    // Switching seeds and back rebuilds the same noise
    expect(rockFieldMask(1, 123.4, -567.8, 450)).toBe(a);
    let differs = other !== a;
    for (let i = 0; i < 50 && !differs; i++) {
      differs = rockFieldMask(1, i * 97, i * 31, 450) !== rockFieldMask(2, i * 97, i * 31, 450);
    }
    expect(differs).toBe(true);
  });

  it('varies slowly: fields are hundreds of meters across', () => {
    let largestStep = 0;
    for (let i = 0; i < 2000; i++) {
      const x = i * 13.7 - 9000;
      largestStep = Math.max(
        largestStep,
        Math.abs(rockFieldMask(42, x + 5, 77, 450) - rockFieldMask(42, x, 77, 450))
      );
    }
    expect(largestStep).toBeLessThan(0.2);
  });
});

describe(rockDensityMultiplier.name, () => {
  it('averages to one and spans the plains / field contrast', () => {
    let sum = 0;
    let min = Infinity;
    let max = -Infinity;
    const n = 300;
    for (let i = 0; i < n; i++) {
      for (let j = 0; j < n; j++) {
        const value = rockDensityMultiplier(42, config, i * 53.3 - 8000, j * 47.9 - 8000);
        sum += value;
        min = Math.min(min, value);
        max = Math.max(max, value);
      }
    }
    expect(sum / (n * n)).toBeGreaterThan(0.85);
    expect(sum / (n * n)).toBeLessThan(1.15);
    const { fieldPeakDensity, plainsDensity } = ROCK_FIELD_DEFAULTS;
    expect(max / min).toBeCloseTo(fieldPeakDensity / plainsDensity, 5);
  });

  it('is uniform when plains and fields have the same weight', () => {
    const uniform: RockGenerationConfig = { ...config, fieldPeakDensity: 2, plainsDensity: 2 };
    expect(rockDensityMultiplier(42, uniform, 10, 20)).toBeCloseTo(1, 10);
    expect(rockDensityMultiplier(42, uniform, -900, 3000)).toBeCloseTo(1, 10);
  });

  it('clamps the plains weight to the peak weight', () => {
    const inverted: RockGenerationConfig = { ...config, fieldPeakDensity: 1, plainsDensity: 5 };
    expect(rockDensityMultiplier(42, inverted, 10, 20)).toBeCloseTo(1, 10);
  });
});

describe(rockMinDiameterForLod.name, () => {
  it('scales the minimum diameter per LOD and reuses the last entry beyond the list', () => {
    expect(rockMinDiameterForLod(config, 0)).toBeCloseTo(0.33, 10);
    expect(rockMinDiameterForLod(config, 3)).toBeCloseTo(0.33 * 4.5, 10);
    expect(rockMinDiameterForLod(config, 12)).toBeCloseTo(0.33 * 40, 10);
    expect(rockMinDiameterForLod(config, -2)).toBeCloseTo(0.33, 10);
  });

  it('falls back to the configured minimum without a scale list', () => {
    expect(rockMinDiameterForLod({ ...config, lodMinDiameterScale: [] }, 4)).toBe(0.33);
  });
});

describe(expectedRockCount.name, () => {
  it('follows the truncated power law', () => {
    const area = 400 * 400;
    expect(expectedRockCount(config, area)).toBeCloseTo(
      0.00048 * area * (0.33 ** -2.1 - 12 ** -2.1),
      6
    );
    expect(expectedRockCount(config, area, 1)).toBeCloseTo(0.00048 * area * (1 - 12 ** -2.1), 6);
    // Diameters below the minimum count from the minimum
    expect(expectedRockCount(config, area, 0.1)).toBe(expectedRockCount(config, area));
    expect(expectedRockCount(config, area, 12)).toBe(0);
    expect(expectedRockCount(config, area, 50)).toBe(0);
  });
});

function expectPowerLawCounts() {
  const counts: number[] = [];
  let aboveOneMeter = 0;
  let aboveThreeMeters = 0;
  for (let gx = -8; gx < 8; gx++) {
    for (let gz = -8; gz < 8; gz++) {
      const rocks = population(chunkAt(gx, gz));
      counts.push(rocks.length);
      aboveOneMeter += rocks.filter((rock) => rock.diameter >= 1).length;
      aboveThreeMeters += rocks.filter((rock) => rock.diameter >= 3).length;
    }
  }
  const chunks = counts.length;
  const mean = counts.reduce((sum, count) => sum + count, 0) / chunks;
  const area = 400 * 400;
  expect(mean).toBeGreaterThan(600);
  expect(mean).toBeLessThan(1200);
  expect(mean / expectedRockCount(config, area)).toBeGreaterThan(0.8);
  expect(mean / expectedRockCount(config, area)).toBeLessThan(1.2);
  expect(aboveOneMeter / chunks / expectedRockCount(config, area, 1)).toBeGreaterThan(0.75);
  expect(aboveOneMeter / chunks / expectedRockCount(config, area, 1)).toBeLessThan(1.25);
  expect(aboveThreeMeters / chunks / expectedRockCount(config, area, 3)).toBeGreaterThan(0.7);
  expect(aboveThreeMeters / chunks / expectedRockCount(config, area, 3)).toBeLessThan(1.3);
  // Clustering: boulder fields hold several times more rocks than the plains
  expect(Math.max(...counts) / Math.min(...counts)).toBeGreaterThan(3);
}

function expectCorrelatedNeighborFields() {
  // Rocks within 30 m of the border shared by horizontally adjacent chunks:
  // the counts on both sides rise and fall together
  const left: number[] = [];
  const right: number[] = [];
  for (let gx = -10; gx < 10; gx++) {
    for (let gz = -6; gz < 6; gz++) {
      left.push(population(chunkAt(gx, gz)).filter((rock) => rock.x > 170).length);
      right.push(population(chunkAt(gx + 1, gz)).filter((rock) => rock.x < -170).length);
    }
  }
  const mean = (values: number[]): number =>
    values.reduce((sum, value) => sum + value, 0) / values.length;
  const meanLeft = mean(left);
  const meanRight = mean(right);
  let covariance = 0;
  let varianceLeft = 0;
  let varianceRight = 0;
  for (let i = 0; i < left.length; i++) {
    covariance += (left[i] - meanLeft) * (right[i] - meanRight);
    varianceLeft += (left[i] - meanLeft) ** 2;
    varianceRight += (right[i] - meanRight) ** 2;
  }
  const correlation = covariance / Math.sqrt(varianceLeft * varianceRight);
  expect(correlation).toBeGreaterThan(0.8);
  expect(meanLeft / meanRight).toBeGreaterThan(0.85);
  expect(meanLeft / meanRight).toBeLessThan(1.15);
}

function measureFieldDensity(chunk: RockChunk) {
  let inFields = 0,
    onPlains = 0,
    fieldArea = 0,
    plainsArea = 0;
  for (const rock of population(chunk)) {
    const mask = rockFieldMask(chunk.seed, rock.x + chunk.posX, rock.z + chunk.posZ, 450);
    if (mask > 0.7) inFields++;
    if (mask < 0.05) onPlains++;
  }
  for (let i = 0; i < 40; i++) {
    for (let j = 0; j < 40; j++) {
      const mask = rockFieldMask(
        chunk.seed,
        chunk.posX - 195 + i * 10,
        chunk.posZ - 195 + j * 10,
        450
      );
      if (mask > 0.7) fieldArea++;
      if (mask < 0.05) plainsArea++;
    }
  }
  return { inFields, onPlains, fieldArea, plainsArea };
}
describe(forEachRock.name, () => {
  it('is deterministic and independent of what was enumerated before', () => {
    const first = population(chunkAt(3, -2));
    population(chunkAt(0, 0));
    population(chunkAt(3, -2, 7));
    expect(population(chunkAt(3, -2))).toEqual(first);
    expect(first.length).toBeGreaterThan(100);
  });

  it('depends on the terrain seed and the chunk', () => {
    const base = population(chunkAt(1, 1));
    expect(population(chunkAt(1, 1, 43))).not.toEqual(base);
    expect(population(chunkAt(1, 2))).not.toEqual(base);
  });

  it('keeps every rock inside its chunk and inside the diameter range', () => {
    for (const rock of population(chunkAt(-4, 5))) {
      expect(Math.abs(rock.x)).toBeLessThanOrEqual(200);
      expect(Math.abs(rock.z)).toBeLessThanOrEqual(200);
      expect(rock.diameter).toBeGreaterThanOrEqual(config.minDiameter);
      expect(rock.diameter).toBeLessThanOrEqual(config.maxDiameter);
    }
  });

  it(
    'averages 600-1200 rocks per chunk, matching the power law, with sparse and dense chunks',
    expectPowerLawCounts
  );

  it('follows the boulder-field density inside a chunk', () => {
    let inFields = 0;
    let onPlains = 0;
    let fieldArea = 0;
    let plainsArea = 0;
    for (let gx = 0; gx < 6; gx++) {
      for (let gz = 0; gz < 6; gz++) {
        const chunk = chunkAt(gx, gz);
        const sample = measureFieldDensity(chunk);
        inFields += sample.inFields;
        onPlains += sample.onPlains;
        fieldArea += sample.fieldArea;
        plainsArea += sample.plainsArea;
      }
    }
    expect(fieldArea).toBeGreaterThan(0);
    expect(plainsArea).toBeGreaterThan(0);
    const contrast = inFields / fieldArea / (onPlains / plainsArea);
    expect(contrast).toBeGreaterThan(8);
  });

  it('continues boulder fields across chunk borders', expectCorrelatedNeighborFields);

  it('stops at the triangle budget of the chunk', () => {
    const budget = 20000;
    const limited: RockGenerationConfig = { ...config, maxTrianglesPerChunk: budget };
    const chunk = chunkAt(2, 2);
    const all = population(chunk);
    const kept = population(chunk, limited);
    expect(kept.length).toBeLessThan(all.length);
    expect(kept).toEqual(all.slice(0, kept.length));
    const triangles = kept.reduce(
      (sum, rock) =>
        sum + rockTriangleBudget(ROCK_TIERS[sizeTierForDiameter(rock.diameter)].detail),
      0
    );
    expect(triangles).toBeLessThanOrEqual(budget);
    expect(triangles).toBeGreaterThan(budget - rockTriangleBudget(ROCK_TIERS[0].detail));
  });

  it('yields nothing for an empty diameter range, zero density or zero weights', () => {
    const chunk = chunkAt(0, 0);
    expect(population(chunk, { ...config, maxDiameter: 0.33 })).toEqual([]);
    expect(population(chunk, { ...config, densityConstant: 0 })).toEqual([]);
    expect(population({ ...chunk, width: 0.01, depth: 0.01 }, config)).toEqual([]);
  });
});
