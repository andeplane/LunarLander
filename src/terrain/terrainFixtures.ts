import type { TerrainArgs, TerrainFieldArgs } from './terrain';

export const CHUNK_SIZE = 400;

/** Match the production noise settings with crater density set to zero for relief tests. */
export const terrainSettings: TerrainFieldArgs = {
  seed: 0,
  gain: 0.4,
  lacunarity: 2,
  frequency: 0.015,
  amplitude: 0.4,
  altitude: 0.1,
  octaves: 4,
  smoothLowerPlanes: 0,
  width: CHUNK_SIZE,
  depth: CHUNK_SIZE,
  renderDistance: 10,
  craterSeed: 42,
  craterDensity: 0,
  craterMinRadius: 1,
  craterMaxRadius: 250,
  craterPowerLawExponent: -2,
  craterDepthRatio: 0.2,
  craterRimHeight: 0.04,
  craterRimWidth: 1.5,
  craterFloorFlatness: 0,
};

export const craterAging = {
  craterDegradedDepthRatio: 0.04,
  craterFreshnessExponent: 3,
};

export function productionArgs([gridX, gridZ]: [number, number], resolution = 64): TerrainArgs {
  return { ...terrainSettings, resolution, posX: gridX * CHUNK_SIZE, posZ: gridZ * CHUNK_SIZE };
}
