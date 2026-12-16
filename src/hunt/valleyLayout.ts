import alea from 'alea';
import { findLandingPad, type RockNearby } from '../lander/padSearch';
import { rocksInArea } from '../lander/rockQuery';
import type { ChunkManager } from '../terrain/ChunkManager';
import type { DigSite } from '../terrain/Excavations';
import { createHeightSampler, type TerrainHeightSampler } from '../terrain/heightSampler';
import type { RockGenerationConfig } from '../types';
import { Expedition, survey } from './Expedition';

// The field station is a place on the persistent Moon. The camera can enter the hunt
// from anywhere, and the safe parking search can choose a slightly different bay.
export const valleyBase = { x: -3, z: 8 };

const VALLEY = {
  station: { x: 67, z: -119 },
  stationRadius: 4.5,
  halfWidth: 2.8,
  offsetZ: 1.6,
  deposit: { x: 120, z: -178 },
  depositRadius: 3,
  searchRadius: 14,
  maxSlopeDeg: 22,
  blockingRockDiameter: 0.55,
};

export function valleyLandmarks(sampler: TerrainHeightSampler, rocks: RockNearby[]) {
  const rng = alea('lost-expedition/valley');
  function clearing({ x, z }: DigSite, radius: number) {
    const pad = findLandingPad({
      sampler,
      rocks,
      rng,
      centerX: x,
      centerZ: z,
      searchRadius: VALLEY.searchRadius,
      padRadius: radius,
      maxSlopeDeg: VALLEY.maxSlopeDeg,
      maxHeightSpread: 2,
      blockingRockDiameter: VALLEY.blockingRockDiameter,
    });
    return pad ? { x: pad.x, z: pad.z } : { x, z };
  }
  const centre = clearing(VALLEY.station, VALLEY.stationRadius);
  return {
    cable: { x: centre.x - VALLEY.halfWidth, z: centre.z + VALLEY.offsetZ },
    hatch: { x: centre.x + VALLEY.halfWidth, z: centre.z - VALLEY.offsetZ },
    destination: clearing(VALLEY.deposit, VALLEY.depositRadius),
  };
}

const SURVEY_RADIUS = 215;
const SURVEY_PAD = {
  searchRadius: 12,
  padRadius: 2,
  maxSlopeDeg: 25,
  maxHeightSpread: 1.4,
  blockingRockDiameter: 0.5,
};

/** Reuse the same rock population for the initial survey and subsequent rotations. */
export function openValley(chunks: ChunkManager, config: RockGenerationConfig) {
  const args = chunks.getBaseTerrainArgs();
  const sampler = createHeightSampler(args);
  const { x, z } = valleyBase;
  const rocks = rocksInArea(
    args,
    config,
    0,
    x - SURVEY_RADIUS,
    x + SURVEY_RADIUS,
    z - SURVEY_RADIUS,
    z + SURVEY_RADIUS
  );
  const landmarks = valleyLandmarks(sampler, rocks);
  function findSite(point: DigSite) {
    return (
      findLandingPad({
        ...SURVEY_PAD,
        sampler,
        rocks,
        centerX: point.x,
        centerZ: point.z,
        rng: Math.random,
      }) ?? point
    );
  }
  function ordinarySurvey(rotation = 0) {
    const sites = survey(valleyBase, findSite, rotation);
    sites[0].mineral = 'xenotime';
    return sites;
  }
  const mission = Expedition.open(
    valleyBase,
    () => [
      ...ordinarySurvey(),
      { ...landmarks.destination, mineral: 'glass', strokes: 0, location: 'ground' },
    ],
    () => landmarks
  );
  return { mission, sampler, ordinarySurvey };
}
