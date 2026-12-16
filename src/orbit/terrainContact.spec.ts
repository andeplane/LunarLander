import { describe, expect, it, vi } from 'vitest';
import {
  advanceFlight,
  altitude,
  type FlightState,
  groundClearance,
  LUNAR_MU,
  launch,
  MOON_RADIUS,
  predictPath,
} from './flight';

// A narrow surveyed ridge on an otherwise smooth test Moon. Its height law
// gives an independent first-contact point strictly inside one 0.1 s step.
const ridge = vi.hoisted(() => ({
  floor: 120,
  centre: 82,
  halfWidth: 22,
  amplitude: 7.5,
  maxSlope: 1.1,
}));

vi.mock('./geology', () => ({
  TERRAIN_MIN_HEIGHT: -ridge.floor,
  TERRAIN_MAX_HEIGHT: ridge.floor + 2 * ridge.amplitude,
  TERRAIN_MAX_SLOPE: ridge.maxSlope,
  terrainHeight(...[x, , z]: Parameters<typeof import('./geology').terrainHeight>) {
    const offset = (MOON_RADIUS * Math.atan2(z, x) - ridge.centre) / ridge.halfWidth;
    const relief = Math.abs(offset) < 1 ? ridge.amplitude * (1 + Math.cos(Math.PI * offset)) : 0;
    return ridge.floor * x + relief;
  },
}));

const STEP_SECONDS = 0.1;
const initialClearance = 5;

function predictRidgeImpact(s: FlightState) {
  const path = predictPath(s);
  const endpointAngle = (s.vz * STEP_SECONDS) / s.x;
  expect(groundClearance(s)).toBeCloseTo(initialClearance, 6);
  expect(
    groundClearance({ x: s.x * Math.cos(endpointAngle), y: 0, z: s.x * Math.sin(endpointAngle) })
  ).toBeGreaterThan(4.9);
  expect(path.impact).toBeTruthy();
  if (!path.impact) throw new Error('ridge impact expected');
  expect(path.apoapsis).toBeNull();
  expect(path.periAltitude).toBeCloseTo(ridge.floor + initialClearance, 5);
  expect(path.points[path.points.length - 1]).toEqual(path.impact);
  return path.impact;
}

const coast = { attitude: 'inertial', lever: 0 } as const;
describe('terrain contact and osculating map', () => {
  it('finds a ridge between clear endpoints of a near-horizontal integration step', () => {
    const s = launch();
    s.x = MOON_RADIUS + ridge.floor + initialClearance;
    s.vz = Math.sqrt(LUNAR_MU / s.x) * 1.0002;
    const impact = predictRidgeImpact(s);
    advanceFlight(s, coast, STEP_SECONDS);
    const expected =
      ridge.centre -
      (ridge.halfWidth / Math.PI) * Math.acos(initialClearance / ridge.amplitude - 1);
    expect(MOON_RADIUS * Math.atan2(s.z, s.x)).toBeCloseTo(expected, 2);
    expect(s.elapsed).toBeLessThan(STEP_SECONDS / 2);
    expect(s.status).toBe('crashed');
    expect(altitude(s)).toBeGreaterThan(124.99);
    expect(groundClearance(s)).toBeCloseTo(0, 5);
    expect(Math.hypot(s.x - impact.x, s.z - impact.z)).toBeLessThan(0.02);
  });

  it('retains the small but measurable downrange travel of a nearly vertical descent', () => {
    const s = launch();
    s.vx = -30;
    s.vz = 0.01;
    const { impact } = predictPath(s);
    if (!impact) throw new Error('vertical descent should intersect the ground');
    expect(impact.z).toBeGreaterThan(1);
    advanceFlight(s, coast, 400);
    expect(Math.hypot(s.x - impact.x, s.y - impact.y, s.z - impact.z)).toBeLessThan(0.05);
  });

  it('does not spend time, fuel or angular impulse when a step starts in contact', () => {
    const s = launch();
    s.x = MOON_RADIUS + ridge.floor;
    s.vx = -1;
    s.vz = 0;
    const start = s.orientation.clone();
    const initialFuel = s.rcsFuel;
    advanceFlight(s, { ...coast, pitchInput: 1 }, STEP_SECONDS);
    expect(s.elapsed).toBe(0);
    expect(s.rcsFuel).toBe(initialFuel);
    expect(s.orientation).toEqual(start);
    expect(s.rcsFiring.every((duty) => duty === 0)).toBe(true);
  });

  it('permits flight below mean radius and plots a vertical landing on the basin floor', () => {
    const s = launch();
    s.x = -(MOON_RADIUS - 100);
    s.vx = 3;
    s.vz = 0;
    const path = predictPath(s);
    expect(groundClearance(s)).toBe(20);
    expect(altitude(s)).toBe(-100);
    expect(path.impact?.x).toBe(-(MOON_RADIUS - ridge.floor));
    advanceFlight(s, coast, STEP_SECONDS);
    expect(s.status).toBe('flying');
    advanceFlight(s, coast, 10);
    expect(s.x).toBeCloseTo(-(MOON_RADIUS - ridge.floor), 5);
    expect(groundClearance(s)).toBeCloseTo(0, 5);
  });
});
