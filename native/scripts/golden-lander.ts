import alea from 'alea';
import { Quaternion, Vector3 } from 'three';
import { AttitudeController } from '../../src/lander/attitudeControl';
import { EngineModel } from '../../src/lander/engineModel';
import { fuelCapacityForMission, missionParamsForIndex } from '../../src/lander/mission';
import { findLandingPad } from '../../src/lander/padSearch';
import { rocksInArea } from '../../src/lander/rockQuery';
import { scoreLanding } from '../../src/lander/scoring';

import type { HeightSamplerConfig, TerrainHeightSampler } from '../../src/terrain/heightSampler';
import type { RockGenerationConfig } from '../../src/types';

function attitudeFixture() {
  const ctl = new AttitudeController();
  ctl.reset(0.3);
  const q = new Quaternion().setFromAxisAngle(new Vector3(0, 1, 0), 0.1);
  const w = new Vector3(0.05, -0.02, 0.01);
  const att: number[][] = [];
  for (let i = 0; i < 5; i++) {
    const r = ctl.update(1 / 60, { tiltX: 0.5, tiltY: -1, yaw: 0.25 }, q, w);
    att.push([r.angularAcceleration.x, r.angularAcceleration.y, r.angularAcceleration.z]);
  }
  return {
    initialYaw: 0.3,
    quat: [q.x, q.y, q.z, q.w],
    angVel: [w.x, w.y, w.z],
    cmd: [0.5, -1, 0.25],
    outputs: att,
  };
}

function engineFixture() {
  const eng = new EngineModel(900);
  const engOut: number[][] = [];
  const inputs = [
    { throttleHeld: 1, throttleAbsolute: null, fullThrust: false, cut: false },
    { throttleHeld: 0, throttleAbsolute: null, fullThrust: true, cut: false },
    { throttleHeld: -1, throttleAbsolute: null, fullThrust: false, cut: false },
  ];
  for (const inp of inputs) {
    const r = eng.step(1 / 60, inp, 4900, 0.95, -3);
    engOut.push([r.thrustN, r.burnedKg, r.effectiveThrottle, eng.getFuelKg()]);
  }
  eng.toggleHoverHold();
  const hh = eng.step(
    1 / 60,
    { throttleHeld: 0, throttleAbsolute: null, fullThrust: false, cut: false },
    4900,
    0.95,
    -3
  );
  engOut.push([hh.thrustN, hh.burnedKg, hh.effectiveThrottle, eng.getFuelKg()]);
  return engOut;
}

/** Reference flight controls, mission scoring and landing-pad search for the Swift port. */
export function landerFixtures(
  base: HeightSamplerConfig,
  sampler: TerrainHeightSampler,
  rockConfig: RockGenerationConfig
) {
  const missions = [0, 1, 2, 7].map((i) => {
    const m = missionParamsForIndex(i);
    return { ...m, fuel: fuelCapacityForMission(m) };
  });

  const attitude = attitudeFixture();
  const engine = engineFixture();
  const m0 = missionParamsForIndex(0);
  const score = scoreLanding(
    {
      maxVerticalSpeed: 0.8,
      maxDriftSpeed: 0.3,
      maxTiltDeg: 3,
      slopeDeg: 2,
      distanceToPadCenter: 2.5,
      onPad: true,
      siteQuality: 0.9,
      fuelFraction: 0.4,
      usedHoverHold: false,
      usedBellyCam: false,
      bodyContact: false,
      tippedOver: false,
    },
    m0
  );

  // Landing area and pad search for mission 0, including the local rock population.
  const rng = alea('lander-area', m0.seed);
  const areaAngle = rng() * Math.PI * 2;
  const cx = Math.cos(areaAngle) * 3000,
    cz = Math.sin(areaAngle) * 3000;
  const padRocks = rocksInArea(base, rockConfig, 30, cx - 400, cx + 400, cz - 400, cz + 400);
  const pad = findLandingPad({
    sampler,
    centerX: cx,
    centerZ: cz,
    searchRadius: 350,
    padRadius: m0.padRadius,
    maxSlopeDeg: 6,
    maxHeightSpread: 2.5,
    rocks: padRocks,
    rng: alea('lander-pad', m0.seed),
  });
  const pad0 = {
    centerX: cx,
    centerZ: cz,
    pad,
    rockCount: padRocks.length,
    blockingRocks: padRocks.filter((r) => r.diameter >= 1).length,
  };

  return { missions, attitude, engine, score, pad0 };
}
