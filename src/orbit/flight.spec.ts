import { describe, expect, it } from 'vitest';
import {
  advanceFlight,
  altitude,
  deltaV,
  FUEL_CAPACITY,
  LUNAR_MU,
  launch,
  MOON_RADIUS,
  predictPath,
  START_ALTITUDE,
  safeWarp,
  velocities,
} from './flight';

const coast = { attitude: 'upright', lever: 0 } as const;
describe('orbit-to-surface flight', () => {
  it('coasts one circular revolution without energy drift or fuel use', () => {
    const state = launch(),
      r = state.x;
    const period = 2 * Math.PI * Math.sqrt(r ** 3 / LUNAR_MU);
    expect(period / 60).toBeGreaterThan(108);
    expect(period / 60).toBeLessThan(112);
    expect(predictPath(state).impact).toBeNull();
    advanceFlight(state, coast, period);
    expect(altitude(state)).toBeCloseTo(START_ALTITUDE, 3);
    expect(Math.abs(state.z)).toBeLessThan(1);
    expect(state.fuel).toBe(FUEL_CAPACITY);
  });
  it('a real retrograde burn lowers periapsis and its coasting impact matches the map', () => {
    const s = launch();
    advanceFlight(s, { attitude: 'retrograde', lever: 1 }, 15);
    const path = predictPath(s);
    expect(path.periAltitude).toBeLessThan(0);
    expect(path.impact).toBeTruthy();
    expect(path.points[path.points.length - 1]).toEqual(path.impact);
    for (const p of path.points) expect(altitude(p)).toBeGreaterThan(-0.00001);
    advanceFlight(s, coast, 8000);
    expect(s.status).toBe('crashed');
    expect(Math.hypot(s.x - (path.impact?.x ?? 0), s.z - (path.impact?.z ?? 0))).toBeLessThan(5);
    expect(altitude(s)).toBeCloseTo(0, 5);
    const frozen = { ...s };
    advanceFlight(s, coast, 1);
    expect(s).toEqual(frozen);
  });
  it('flies the complete braking and touchdown profile with live thrust and remaining propellant', () => {
    const s = launch();
    expect(deltaV(s.fuel)).toBeGreaterThan(2500);
    for (let i = 0; i < 3000 && s.status === 'flying'; i++)
      advanceFlight(s, { attitude: 'guided', lever: 0 }, 1);
    expect(s.status).toBe('landed');
    expect(s.fuel).toBeGreaterThan(0);
    const speed = velocities(s);
    expect(Math.abs(speed.tangent)).toBeLessThan(1.5);
    expect(Math.abs(speed.radial)).toBeLessThan(3);
    expect(s.elapsed).toBeGreaterThan(300);
  });
  it('blends braking and lift with a manual pitch burn in the local surface frame', () => {
    const s = launch();
    s.x = 0;
    s.z = MOON_RADIUS + 500;
    s.vx = -20;
    s.vz = -3;
    advanceFlight(s, { attitude: 'pitch', pitchDeg: -35, lever: 1 }, 1);
    expect(s.thrustX).toBeGreaterThan(0.55);
    expect(s.thrustZ).toBeGreaterThan(0.8);
    expect(velocities(s).radial).toBeGreaterThan(-3);
    expect(velocities(s).tangent).toBeLessThan(20);
  });
  it('drops warp as the craft crosses into final approach within a frame', () => {
    const s = launch();
    s.x = MOON_RADIUS + 1001;
    s.vx = -40;
    s.vz = 0;
    advanceFlight(s, coast, 0.2, 96);
    expect(altitude(s)).toBeGreaterThan(900);
    expect(altitude(s)).toBeLessThan(1000);
  });
  it('exhausts the tank within a step, slows warp on approach, and rejects horizontal touchdown', () => {
    const s = launch();
    s.x = MOON_RADIUS + 0.8;
    s.vx = -1;
    s.vz = 20;
    s.fuel = 0.002;
    expect(safeWarp(s, 96)).toBe(2);
    advanceFlight(s, { attitude: 'upright', lever: 1 }, 3);
    expect(s.fuel).toBe(0);
    expect(s.throttle).toBe(0);
    expect(s.status).toBe('crashed');
  });
  it('predicts vertical and escaping trajectories without spikes or a path inside the moon', () => {
    const s = launch();
    s.vx = 5;
    s.vz = 0;
    const p = predictPath(s);
    expect(p.apoapsis?.x).toBeGreaterThan(s.x);
    expect(p.impact?.x).toBe(MOON_RADIUS);
    s.vx = 0;
    s.vz = 2800;
    const outbound = predictPath(s);
    expect(outbound.impact).toBeNull();
    expect(outbound.apoAltitude).toBeNull();
    expect(
      Math.hypot(
        outbound.points[outbound.points.length - 1].x,
        outbound.points[outbound.points.length - 1].z
      )
    ).toBeCloseTo(MOON_RADIUS * 5, 2);
  });
});
