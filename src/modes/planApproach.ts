import alea from 'alea';
import * as THREE from 'three';
import { fuelCapacityForMission } from '../lander/mission';
import { findLandingPad, type PadSearchResult } from '../lander/padSearch';
import { rocksInArea } from '../lander/rockQuery';
import type { MissionParams } from '../lander/types';
import type { TerrainHeightSampler } from '../terrain/heightSampler';
import type { LanderOptions } from './LanderOptions';

export function planApproach(
  index: number,
  mission: MissionParams,
  sampler: TerrainHeightSampler,
  options: Pick<LanderOptions, 'rockLibrarySize' | 'rockConfig'> & {
    chunkManager: Pick<LanderOptions['chunkManager'], 'getBaseTerrainArgs'>;
  }
) {
  // Mission area: deterministic location per index, away from the origin
  const rng = alea('lander-area', mission.seed);
  const areaAngle = rng() * Math.PI * 2;
  const areaDist = 3000 + index * 900;
  const centerX = Math.cos(areaAngle) * areaDist;
  const centerZ = Math.sin(areaAngle) * areaDist;

  // Pad search with rock exclusion (ADR-0004 §1); progressively relax
  // constraints — infinite terrain always offers something landable
  const rocks = rocksInArea(
    options.chunkManager.getBaseTerrainArgs(),
    options.rockConfig,
    options.rockLibrarySize,
    centerX - 400,
    centerX + 400,
    centerZ - 400,
    centerZ + 400
  );
  let pad: PadSearchResult | null = null;
  for (const relax of [1, 1.5, 2.5]) {
    pad = findLandingPad({
      sampler,
      centerX,
      centerZ,
      searchRadius: 350,
      padRadius: mission.padRadius,
      maxSlopeDeg: 6 * relax,
      maxHeightSpread: 2.5 * relax,
      rocks,
      rng: alea('lander-pad', mission.seed),
    });
    if (pad) break;
  }
  if (!pad) {
    // Degenerate terrain config — land-anywhere fallback at the center
    pad = {
      x: centerX,
      z: centerZ,
      y: sampler.heightAt(centerX, centerZ),
      maxSlopeDeg: 0,
      heightSpread: 0,
      quality: 0,
    };
  }
  // Spawn upwind of the pad with the mission's approach state
  const approach = rng() * Math.PI * 2;
  const spawnX = pad.x + Math.cos(approach) * mission.spawnDistance;
  const spawnZ = pad.z + Math.sin(approach) * mission.spawnDistance;
  const spawnY = pad.y + mission.spawnAltitudeAGL;
  // Velocity roughly toward the pad, rotated by the bearing error
  const toPad = approach + Math.PI + mission.spawnBearingError;
  const velocity = new THREE.Vector3(
    Math.cos(toPad) * mission.spawnHorizontalSpeed,
    -mission.spawnDescentRate,
    Math.sin(toPad) * mission.spawnHorizontalSpeed
  );
  // Face the direction of travel: local forward after yaw ψ is
  // (-sin ψ, 0, -cos ψ), so ψ = atan2(-vx, -vz) aligns forward with v
  const yawHeading = Math.atan2(-velocity.x, -velocity.z);

  return {
    pad,
    spawnX,
    spawnY,
    spawnZ,
    velocity,
    yawHeading,
    fuelKg: fuelCapacityForMission(mission),
  };
}
