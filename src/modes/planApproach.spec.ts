import { describe, expect, it } from 'vitest';
import { fuelCapacityForMission, missionParamsForIndex } from '../lander/mission';
import { config as rockConfig } from '../terrain/rockFixtures';
import { terrainSettings } from '../terrain/terrainFixtures';
import { planApproach } from './planApproach';

const field = {
  chunkManager: { getBaseTerrainArgs: () => terrainSettings },
  rockConfig,
  rockLibrarySize: 30,
};
const flatGround = { heightAt: () => 0, slopeAt: () => 0 };

describe(planApproach.name, () => {
  it.each([0, 4])('repeats the same pad and approach on retrying mission %i', (index) => {
    const mission = missionParamsForIndex(index);
    const approach = planApproach(index, mission, flatGround, field);
    const { pad, spawnX, spawnY, spawnZ, velocity, yawHeading, fuelKg } = approach;
    expect(planApproach(index, mission, flatGround, field)).toEqual(approach);
    expect(Math.hypot(spawnX - pad.x, spawnZ - pad.z)).toBeCloseTo(mission.spawnDistance);
    expect(spawnY - pad.y).toBeCloseTo(mission.spawnAltitudeAGL);
    expect(velocity.y).toBe(-mission.spawnDescentRate);
    expect(-Math.sin(yawHeading) * mission.spawnHorizontalSpeed).toBeCloseTo(velocity.x);
    expect(-Math.cos(yawHeading) * mission.spawnHorizontalSpeed).toBeCloseTo(velocity.z);
    expect(fuelKg).toBe(fuelCapacityForMission(mission));
  });
});
