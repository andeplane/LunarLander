/**
 * Generates golden values from the TypeScript (web) engine that the Swift
 * port must reproduce. Run from the repository root:
 *
 *   npx tsx native/scripts/golden.ts
 *
 * Output: native/Tests/QuietMoonCoreTests/Fixtures/golden.json
 */
import { writeFileSync } from 'node:fs';
import alea from 'alea';
import { createNoise2D } from 'simplex-noise';
import { Quaternion, Vector3 } from 'three';
import { createHeightSampler } from '../../src/terrain/heightSampler';
import { craterParamsFromTerrainArgs, generateCratersForRegion } from '../../src/terrain/craters';
import { buildChunkMesh } from '../../src/terrain/chunkMesh';
import { chunkSkirtDepth } from '../../src/terrain/chunkSkirt';
import type { TerrainArgs } from '../../src/terrain/terrain';
import { placeRocks } from '../../src/terrain/rockPlacement';
import { PerspectiveCamera } from 'three';
import { generateRegolithDetail } from '../../src/shaders/regolithDetail';
import { FIELD_STRIDE, PebbleField } from '../../src/terrain/pebbleField';
import { paddedPebbleView, pebbleView, PEBBLE_TILE_SIZE } from '../../src/terrain/pebbleLod';
import { rocksInArea } from '../../src/lander/rockQuery';
import { getLodLevelForScreenSize, DEFAULT_LOD_LEVELS } from '../../src/terrain/LodUtils';
import { missionParamsForIndex, fuelCapacityForMission } from '../../src/lander/mission';
import { AttitudeController } from '../../src/lander/attitudeControl';
import { EngineModel } from '../../src/lander/engineModel';
import { scoreLanding } from '../../src/lander/scoring';
import { findLandingPad } from '../../src/lander/padSearch';

// Must match QuietMoonCore.TerrainConfig.default (ChunkManager + main.ts in the web build)
const base: Omit<TerrainArgs, 'resolution' | 'posX' | 'posZ'> = {
  seed: 0, gain: 0.4, lacunarity: 2, frequency: 0.015, amplitude: 0.4, altitude: 0.1, octaves: 4,
  smoothLowerPlanes: 0, width: 400, depth: 400, renderDistance: 10,
  craterSeed: 42, craterDensity: 8400, craterMinRadius: 1, craterMaxRadius: 1000,
  craterPowerLawExponent: -2, craterBreakRadius: 150, craterSteepExponent: -3.2,
  craterDepthRatio: 0.2, craterRimHeight: 0.036, craterRimWidth: 1.5, craterFloorFlatness: 0,
  craterDegradedDepthRatio: 0.05, craterFreshnessExponent: 3,
};

const out: Record<string, unknown> = {};

const aleaSeqs: { seed: (string | number)[]; values: number[] }[] = [];
for (const seed of [[0], [5], [42], [-123456], ['lander-mission', 3], [104]] as (string | number)[][]) {
  const r = alea(...seed);
  aleaSeqs.push({ seed: seed.map(String), values: Array.from({ length: 6 }, () => r()) });
}
out.alea = aleaSeqs;

const n2 = createNoise2D(alea(7));
out.simplex = { seed: 7, samples: [[0.1, 0.2], [13.7, -4.2], [-100.25, 55.5], [0, 0], [3.3, 3.3]].map(([x, y]) => [x, y, n2(x, y)]) };

const ROCK_CONFIG = { minDiameter: 0.33, maxDiameter: 12.0, densityConstant: 0.00048, powerLawExponent: -2.1, lodMinDiameterScale: [1.0, 1.5, 2.5, 4.5, 9.0, 18.0, 40.0] };
const sampler = createHeightSampler(base);
const pts: [number, number][] = [[0, 0], [12.5, -7.25], [199.9, 200.1], [-850, 433], [3000, -2500], [-6100.5, 1234.75], [57, 57]];
out.heights = pts.map(([x, z]) => [x, z, sampler.heightAt(x, z), sampler.slopeAt(x, z)]);

const craters = generateCratersForRegion('0,0', 400, 400, craterParamsFromTerrainArgs(base));
out.cratersRegion00 = { count: craters.length, first: craters.slice(0, 12).map(c => [c.centerX, c.centerZ, c.radius, c.depth, c.rimHeight, c.freshness]) };

const meshArgs: TerrainArgs = { ...base, resolution: 8, posX: 400, posZ: -800 };
const mesh = buildChunkMesh(meshArgs, generateCratersForRegion('1,-2', 400, 400, craterParamsFromTerrainArgs(base), 400 / 8 + 4), chunkSkirtDepth(50));
out.chunkMesh = { gridX: 1, gridZ: -2, resolution: 8, positions: Array.from(mesh.positions), normals: Array.from(mesh.normals), heightRange: mesh.heightRange };

out.lod = [5, 50, 200, 800, 2000, 4000].map(d => [d, getLodLevelForScreenSize(d, DEFAULT_LOD_LEVELS, 400, (70 * Math.PI) / 180, 1080, 4)]);

out.missions = [0, 1, 2, 7].map(i => {
  const m = missionParamsForIndex(i);
  return { ...m, fuel: fuelCapacityForMission(m) };
});

const ctl = new AttitudeController();
ctl.reset(0.3);
const q = new Quaternion().setFromAxisAngle(new Vector3(0, 1, 0), 0.1);
const w = new Vector3(0.05, -0.02, 0.01);
const att: number[][] = [];
for (let i = 0; i < 5; i++) {
  const r = ctl.update(1 / 60, { tiltX: 0.5, tiltY: -1, yaw: 0.25 }, q, w);
  att.push([r.angularAcceleration.x, r.angularAcceleration.y, r.angularAcceleration.z]);
}
out.attitude = { initialYaw: 0.3, quat: [q.x, q.y, q.z, q.w], angVel: [w.x, w.y, w.z], cmd: [0.5, -1, 0.25], outputs: att };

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
const hh = eng.step(1 / 60, { throttleHeld: 0, throttleAbsolute: null, fullThrust: false, cut: false }, 4900, 0.95, -3);
engOut.push([hh.thrustN, hh.burnedKg, hh.effectiveThrottle, eng.getFuelKg()]);
out.engine = engOut;

const m0 = missionParamsForIndex(0);
out.score = scoreLanding({
  maxVerticalSpeed: 0.8, maxDriftSpeed: 0.3, maxTiltDeg: 3, slopeDeg: 2, distanceToPadCenter: 2.5, onPad: true,
  siteQuality: 0.9, fuelFraction: 0.4, usedHoverHold: false, usedBellyCam: false, bodyContact: false, tippedOver: false,
}, m0);

// Landing-area + pad search for mission 0, without rocks (the Swift M1 has no rocks yet)
const rng = alea('lander-area', m0.seed);
const areaAngle = rng() * Math.PI * 2;
const cx = Math.cos(areaAngle) * 3000, cz = Math.sin(areaAngle) * 3000;
const padRocks = rocksInArea(base, ROCK_CONFIG, 30, cx - 400, cx + 400, cz - 400, cz + 400);
const pad = findLandingPad({ sampler, centerX: cx, centerZ: cz, searchRadius: 350, padRadius: m0.padRadius, maxSlopeDeg: 6, maxHeightSpread: 2.5, rocks: padRocks, rng: alea('lander-pad', m0.seed) });
out.pad0 = { centerX: cx, centerZ: cz, pad, rockCount: padRocks.length, blockingRocks: padRocks.filter(r => r.diameter >= 1).length };

const rockConfig = ROCK_CONFIG;
out.rocks = ([[0, 0, 0], [1, -2, 0], [1, -2, 2], [-3, 5, 1]] as const).map(([gx, gz, lod]) => {
  const chunk = { seed: base.seed, width: base.width, depth: base.depth, posX: gx * base.width, posZ: gz * base.depth };
  const groups = placeRocks(chunk, lod, 30, rockConfig, (x, z) => sampler.heightAt(chunk.posX + x, chunk.posZ + z));
  const rocks: number[][] = [];
  for (const g of groups) for (let i = 0; i < g.colors.length / 3; i++) rocks.push([g.tier, g.prototypeId, ...Array.from(g.matrices.slice(i * 16, i * 16 + 16)), ...Array.from(g.colors.slice(i * 3, i * 3 + 3))]);
  return { gridX: gx, gridZ: gz, lod, count: rocks.length, first: rocks.slice(0, 20) };
});

// Raised pebbles: the stones of one camera window (PebbleField.window)
{
  const { pebbles } = generateRegolithDetail({ size: 1024, seed: 1969 });
  const cam = new PerspectiveCamera(70, 1.6, 0.05, 1000);
  cam.position.set(612.3, 4.1, -2771.8);
  cam.lookAt(620, 0, -2760);
  cam.updateMatrixWorld();
  const focal = 1080 / Math.tan((70 * Math.PI) / 360);
  const view = paddedPebbleView(pebbleView(Math.floor(cam.position.x / PEBBLE_TILE_SIZE), Math.floor(cam.position.z / PEBBLE_TILE_SIZE),
    focal, cam, -6 - cam.position.y, 2 - cam.position.y));
  const stones = new PebbleField(pebbles).window(view).stones;
  const rows: number[][] = [];
  for (let at = 0; at < stones.length && rows.length < 12; at += FIELD_STRIDE * 97) rows.push(Array.from(stones.slice(at, at + FIELD_STRIDE)).map(v => (Number.isNaN(v) ? 0 : v)));
  let sumX = 0, sumR = 0;
  for (let at = 0; at < stones.length; at += FIELD_STRIDE) { sumX += stones[at]; sumR += stones[at + 3]; }
  out.pebbles = {
    camera: [cam.position.x, cam.position.y, cam.position.z], focal,
    right: [cam.matrixWorld.elements[0], cam.matrixWorld.elements[1], cam.matrixWorld.elements[2]],
    up: [cam.matrixWorld.elements[4], cam.matrixWorld.elements[5], cam.matrixWorld.elements[6]],
    back: [cam.matrixWorld.elements[8], cam.matrixWorld.elements[9], cam.matrixWorld.elements[10]],
    tanX: 1 / cam.projectionMatrix.elements[0], tanY: 1 / cam.projectionMatrix.elements[5],
    floor: -6 - cam.position.y, ceiling: 2 - cam.position.y,
    view, count: stones.length / FIELD_STRIDE, sumX, sumR, every97: rows,
  };
}

writeFileSync(new URL('../Tests/QuietMoonCoreTests/Fixtures/golden.json', import.meta.url), JSON.stringify(out, null, 1));
console.log('wrote golden.json');
