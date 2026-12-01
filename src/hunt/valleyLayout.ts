import alea from 'alea';
import { findLandingPad, type RockNearby } from '../lander/padSearch';
import type { TerrainHeightSampler } from '../terrain/heightSampler';

// The field station is a place on the persistent Moon. The camera can enter the hunt
// from anywhere, and the safe parking search can choose a slightly different bay.
export const valleyBase = { x: -3, z: 8 };

export function valleyLandmarks(sampler: TerrainHeightSampler, rocks: RockNearby[]) {
  const rng = alea('lost-expedition/valley');
  function clearing(x: number, z: number, radius: number) {
    const pad = findLandingPad({
      sampler,
      rocks,
      rng,
      centerX: x,
      centerZ: z,
      searchRadius: 14,
      padRadius: radius,
      maxSlopeDeg: 22,
      maxHeightSpread: 2,
      blockingRockDiameter: 0.55,
    });
    return pad ? { x: pad.x, z: pad.z } : { x, z };
  }
  const centre = clearing(67, -119, 4.5);
  return {
    cable: { x: centre.x - 2.8, z: centre.z + 1.6 },
    hatch: { x: centre.x + 2.8, z: centre.z - 1.6 },
    destination: clearing(120, -178, 3),
  };
}
