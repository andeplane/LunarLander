import { describe, expect, it, vi } from 'vitest';
import {
  advanceFlight,
  altitude,
  groundClearance,
  LUNAR_MU,
  launch,
  MOON_RADIUS,
  predictPath,
} from './flight';

// A narrow surveyed ridge on an otherwise smooth test Moon. Its height law
// gives an independent first-contact point strictly inside one 0.1 s step.
vi.mock('./geology', () => ({
  TERRAIN_MIN_HEIGHT: -120,
  TERRAIN_MAX_HEIGHT: 135,
  TERRAIN_MAX_SLOPE: 1.1,
  terrainHeight(x: number, _y: number, z: number) {
    const offset = (1_737_400 * Math.atan2(z, x) - 82) / 22;
    const ridge = Math.abs(offset) < 1 ? 7.5 * (1 + Math.cos(Math.PI * offset)) : 0;
    return 120 * x + ridge;
  },
}));

const coast = { attitude: 'inertial', lever: 0 } as const;
describe('terrain contact and osculating map', () => {
  it('finds a ridge between clear endpoints of a near-horizontal integration step', () => {
    const s = launch();
    s.x = MOON_RADIUS + 125;
    s.vz = Math.sqrt(LUNAR_MU / s.x) * 1.0002;
    const path = predictPath(s);
    const endpointAngle = (s.vz * 0.1) / s.x;
    expect(groundClearance(s)).toBeCloseTo(5, 6);
    expect(
      groundClearance({ x: s.x * Math.cos(endpointAngle), y: 0, z: s.x * Math.sin(endpointAngle) })
    ).toBeGreaterThan(4.9);
    expect(path.impact).toBeTruthy();
    if (!path.impact) throw new Error('ridge impact expected');
    expect(path.apoapsis).toBeNull();
    expect(path.periAltitude).toBeCloseTo(125, 5);
    expect(path.points[path.points.length - 1]).toEqual(path.impact);
    advanceFlight(s, coast, 0.1);
    const expected = 82 - (22 / Math.PI) * Math.acos(5 / 7.5 - 1);
    expect(MOON_RADIUS * Math.atan2(s.z, s.x)).toBeCloseTo(expected, 2);
    expect(s.elapsed).toBeLessThan(0.05);
    expect(s.status).toBe('crashed');
    expect(altitude(s)).toBeGreaterThan(124.99);
    expect(groundClearance(s)).toBeCloseTo(0, 5);
    expect(Math.hypot(s.x - path.impact.x, s.z - path.impact.z)).toBeLessThan(0.02);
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

  it('permits flight below mean radius and plots a vertical landing on the basin floor', () => {
    const s = launch();
    s.x = -(MOON_RADIUS - 100);
    s.vx = 3;
    s.vz = 0;
    const path = predictPath(s);
    expect(groundClearance(s)).toBe(20);
    expect(altitude(s)).toBe(-100);
    expect(path.impact?.x).toBe(-(MOON_RADIUS - 120));
    advanceFlight(s, coast, 0.1);
    expect(s.status).toBe('flying');
    advanceFlight(s, coast, 10);
    expect(s.x).toBeCloseTo(-(MOON_RADIUS - 120), 5);
    expect(groundClearance(s)).toBeCloseTo(0, 5);
  });
});
