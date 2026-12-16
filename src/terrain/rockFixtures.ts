import type { RockGenerationConfig } from '../types';
import { forEachRock, type RockChunk } from './rockPlacement';

/** The production configuration (see src/main.ts). */
export const config: RockGenerationConfig = {
  minDiameter: 0.33,
  maxDiameter: 12,
  densityConstant: 0.00048,
  powerLawExponent: -2.1,
  lodMinDiameterScale: [1, 1.5, 2.5, 4.5, 9, 18, 40],
};

export function chunkAt(gridX: number, gridZ: number, seed = 42): RockChunk {
  return { seed, width: 400, depth: 400, posX: gridX * 400, posZ: gridZ * 400 };
}

export interface Rock {
  x: number;
  z: number;
  diameter: number;
}

export function population(chunk: RockChunk, rockConfig: RockGenerationConfig = config): Rock[] {
  const rocks: Rock[] = [];
  forEachRock(chunk, rockConfig, (x, z, diameter) => {
    rocks.push({ x, z, diameter });
  });
  return rocks;
}
