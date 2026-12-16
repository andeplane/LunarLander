import { Vector3 } from 'three';
import { describe, expect, it } from 'vitest';
import { killRotation } from './attitude';
import {
  advanceFlight,
  deltaV,
  type FlightState,
  FUEL_CAPACITY,
  fullThrustAcceleration,
  groundClearance,
  launch,
  START_ALTITUDE,
  safeWarp,
} from './flight';
import { terrainHeight } from './geology';
import { altitude, groundFrame, LUNAR_MU, MOON_RADIUS, velocities } from './orbitalFrame';
import { predictPath } from './predictPath';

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
  it('carries the mass of both propellants while burning only the commanded engine', () => {
    const full = launch();
    const empty = launch();
    empty.rcsFuel = 0;
    expect(fullThrustAcceleration(full)).toBeLessThan(fullThrustAcceleration(empty));
    expect(deltaV(full.fuel, full.rcsFuel)).toBeLessThan(deltaV(empty.fuel, empty.rcsFuel));
    const expectedRcsFuel = full.rcsFuel;
    const burn = { attitude: 'inertial', lever: 1 } as const;
    advanceFlight(full, burn, 1);
    advanceFlight(empty, burn, 1);
    expect(full.fuel).toBe(empty.fuel);
    expect(full.rcsFuel).toBe(expectedRcsFuel);
    expect(velocities(full).tangent).toBeGreaterThan(velocities(empty).tangent);
  });
  it('a real retrograde burn lowers periapsis and its coasting impact matches the map', () => {
    const s = launch();
    advanceFlight(s, { attitude: 'retrograde', lever: 1 }, 15);
    const path = predictPath(s);
    expect(path.periAltitude).toBeLessThan(0);
    expect(path.impact).toBeTruthy();
    expect(path.points[path.points.length - 1]).toEqual(path.impact);
    for (const p of path.points) expect(groundClearance(p)).toBeGreaterThan(-0.00001);
    advanceFlight(s, coast, 8000);
    expect(s.status).toBe('crashed');
    expect(Math.hypot(s.x - (path.impact?.x ?? 0), s.z - (path.impact?.z ?? 0))).toBeLessThan(5);
    expect(groundClearance(s)).toBeCloseTo(0, 5);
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
  it('ends an outbound escape with a stationary chart marker and no engine activity', () => {
    const s = launch();
    s.x = MOON_RADIUS * 5;
    s.vx = 3000;
    s.vz = 0;
    advanceFlight(s, { attitude: 'inertial', lever: 1, pitchInput: 1 }, 1);
    expect(s.status).toBe('escaped');
    expect(s.throttle).toBe(0);
    expect(s.rcsFiring.every((duty) => duty === 0)).toBe(true);
    expect(predictPath(s).points).toEqual([{ x: s.x, y: s.y, z: s.z }]);
  });

  it('blends braking and lift with a manual pitch burn in the local surface frame', () => {
    const s = launch();
    s.x = 0;
    s.z = MOON_RADIUS + terrainHeight(0, 0, 1) + 500;
    s.vx = -20;
    s.vz = -3;
    // The low-altitude fixture starts upright in its new local frame.
    s.orientation.setFromUnitVectors(new Vector3(0, 1, 0), new Vector3(0, 0, 1));
    // Give the finite RCS couple time to accelerate and brake into this hold.
    advanceFlight(s, { attitude: 'pitch', pitchDeg: -35, lever: 1 }, 3);
    expect(s.thrustX).toBeGreaterThan(0.55);
    expect(s.thrustZ).toBeGreaterThan(0.8);
    expect(velocities(s).radial).toBeGreaterThan(-3);
    expect(velocities(s).tangent).toBeLessThan(20);
  });
  it('unlocks all nine warp rates by radar clearance and respects slower pilot selections', () => {
    const s = launch();
    const surfaceRadius = MOON_RADIUS + terrainHeight(1, 0, 0);
    const thresholds = [
      [50, 2],
      [150, 4],
      [400, 8],
      [1000, 16],
      [2500, 32],
      [5000, 64],
      [7500, 96],
      [10000, 256],
    ];
    let previousRate = 1;
    for (const [height, rate] of thresholds) {
      s.x = surfaceRadius + height - 0.01;
      expect(safeWarp(s, 256)).toBe(previousRate);
      s.x += 0.02;
      expect(safeWarp(s, 256)).toBe(rate);
      expect(safeWarp(s, previousRate)).toBe(previousRate);
      previousRate = rate;
    }
    const orbital = launch();
    advanceFlight(orbital, coast, 0.1, 256);
    expect(orbital.elapsed).toBeCloseTo(25.6, 6);
  });
  it('drops warp as the craft crosses into final approach within a frame', () => {
    const s = launch();
    s.x = MOON_RADIUS + terrainHeight(1, 0, 0) + 1001;
    s.vx = -40;
    s.vz = 0;
    advanceFlight(s, coast, 0.2, 96);
    expect(groundClearance(s)).toBeGreaterThan(900);
    expect(groundClearance(s)).toBeLessThan(1000);
  });
  it('exhausts the tank within a step, slows warp on approach, and rejects horizontal touchdown', () => {
    const s = launch();
    s.x = MOON_RADIUS + terrainHeight(1, 0, 0) + 0.8;
    s.vx = -1;
    s.vz = 20;
    s.fuel = 0.002;
    expect(safeWarp(s, 96)).toBe(1);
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
    expect(p.impact?.x).toBe(MOON_RADIUS + terrainHeight(1, 0, 0));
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

const free = { attitude: 'inertial', lever: 0 } as const;

function checkCircularPath(s: FlightState) {
  const initialRadius = s.x;
  const position = new Vector3(s.x, s.y, s.z);
  const velocity = new Vector3(s.vx, s.vy, s.vz);
  const normal = position.clone().cross(velocity).normalize();
  const period = 2 * Math.PI * Math.sqrt(initialRadius ** 3 / LUNAR_MU);
  const path = predictPath(s);
  for (const p of path.points) {
    const chartPoint = new Vector3(p.x, p.y, p.z);
    expect(chartPoint.length()).toBeCloseTo(initialRadius, 5);
    expect(chartPoint.dot(normal)).toBeCloseTo(0, 5);
  }
  return { initialRadius, velocity, position, normal, period, path };
}

function checkCoastingAndBraking(s: FlightState) {
  const released = s.orientation.clone();
  const rate = s.angularVelocity.length();
  advanceFlight(s, free, 1);
  expect(released.angleTo(s.orientation)).toBeCloseTo(rate, 7);
  killRotation(s);
  const braking = s.orientation.clone();
  advanceFlight(s, free, 1);
  expect(braking.angleTo(s.orientation)).toBeCloseTo(rate / 2, 7);
  expect(s.angularVelocity.length()).toBeLessThan(1e-7);
}

describe('inclined trajectories and body-axis attitude control', () => {
  it.each([
    36, -74, 90, 143,
  ])('projects and flies an orbit inclined at %d degrees', (inclination) => {
    const s = launch(inclination);
    const { initialRadius, velocity, position, normal, period, path } = checkCircularPath(s);
    advanceFlight(s, free, period / 4);
    const predicted = path.points[(path.points.length - 1) / 4];
    expect(
      position.set(s.x, s.y, s.z).distanceTo(new Vector3(predicted.x, predicted.y, predicted.z))
    ).toBeLessThan(0.2);
    expect(position.dot(normal)).toBeCloseTo(0, 6);
    expect(Math.abs(s.y)).toBeGreaterThan(initialRadius * 0.5);
    expect(velocities(s).tangent).toBeCloseTo(velocity.length(), 4);
  });

  it('uses geographic east for a vertical trajectory and a finite tangent at a pole', () => {
    const s = launch();
    s.vz = 0;
    s.vx = -2;
    expect(groundFrame(s).downrange.z).toBe(-1);
    s.y = s.x;
    s.x = 0;
    s.vx = 0;
    s.vy = -2;
    const { radial, downrange, normal } = groundFrame(s);
    expect(downrange.dot(radial)).toBeCloseTo(0);
    expect(normal.length()).toBeCloseTo(1);
  });
  it('terminates the inclined deorbit track at its first physical contact', () => {
    const s = launch(52);
    advanceFlight(s, { attitude: 'retrograde', lever: 1 }, 30);
    const path = predictPath(s);
    const impact = path.impact;
    expect(impact).toBeTruthy();
    if (!impact) throw new Error('Expected a surface intersection');
    expect(Math.abs(impact.y)).toBeGreaterThan(1000);
    expect(groundClearance(impact)).toBeCloseTo(0, 5);
    expect(path.points[path.points.length - 1]).toEqual(impact);
    for (const point of path.points) expect(groundClearance(point)).toBeGreaterThan(-0.00001);
    advanceFlight(s, free, 8000);
    expect(s.status).toBe('crashed');
    expect(Math.hypot(s.x - impact.x, s.y - impact.y, s.z - impact.z)).toBeLessThan(1);
  });

  it.each([
    ['pitchInput', 1, 0, 0],
    ['rollInput', 0, 1, 0],
    ['yawInput', 0, 0, -1],
  ] as const)('applies %s in body axes, coasts with spin, then holds its inertial attitude', (axis, x, y, z) => {
    const s = launch(45);
    const baseline = launch(45);
    const initialOrientation = s.orientation.clone();
    advanceFlight(s, { ...free, [axis]: 1 }, 1);
    const expectedAxis = new Vector3(x, y, z);
    expect(s.angularVelocity.clone().normalize().dot(expectedAxis)).toBeCloseTo(1, 8);
    const orientationDelta = initialOrientation.clone().invert().multiply(s.orientation);
    expect(
      new Vector3(orientationDelta.x, orientationDelta.y, orientationDelta.z)
        .normalize()
        .dot(expectedAxis)
    ).toBeCloseTo(1, 8);
    checkCoastingAndBraking(s);
    advanceFlight(baseline, free, 3);
    expect(s.y).toBeCloseTo(baseline.y, 8);
    expect(s.vz).toBeCloseTo(baseline.vz, 8);
    expect(s.fuel).toBe(baseline.fuel);
    expect(s.orientation.length()).toBeCloseTo(1, 12);
  });

  it('gates descent assistance while slewing from prograde', () => {
    const s = launch();
    const prior = s.orientation.clone();
    advanceFlight(s, { attitude: 'prograde', lever: 0 }, 0.5);
    expect(prior.angleTo(s.orientation)).toBeGreaterThan(0.05);
    expect(prior.angleTo(s.orientation)).toBeLessThan(0.1);
    advanceFlight(s, { attitude: 'prograde', lever: 0 }, 6);
    advanceFlight(s, { attitude: 'guided', lever: 1 }, 0.1);
    expect(s.throttle).toBe(0);
    expect(s.fuel).toBe(FUEL_CAPACITY);
  });

  it('retains roll when already aligned', () => {
    const rolled = launch();
    advanceFlight(rolled, { ...free, rollInput: 1 }, 1.3);
    killRotation(rolled);
    advanceFlight(rolled, free, 1.4);
    const rolledOrientation = rolled.orientation.clone();
    advanceFlight(rolled, { attitude: 'retrograde', lever: 0 }, 0.2);
    expect(rolledOrientation.angleTo(rolled.orientation)).toBeLessThan(0.01);
  });

  it('changes orbital plane with a manual burn and lands using three-dimensional guidance', () => {
    const s = launch();
    advanceFlight(s, { ...free, yawInput: 1 }, 1.2);
    killRotation(s);
    advanceFlight(s, { ...free, lever: 1 }, 15);
    expect(s.vy).toBeLessThan(-10);
    expect(Math.abs(s.y)).toBeGreaterThan(100);
    const outgoing = predictPath(s);
    expect(outgoing.impact?.y).toBeLessThan(-1000);
    advanceFlight(s, { attitude: 'guided', lever: 0 }, 3000);
    expect(s.status).toBe('landed');
    expect(s.fuel).toBeGreaterThan(0);
    expect(velocities(s).tangent).toBeLessThan(1);
  });

  it('rejects a slow upright touchdown with too much cross-track drift', () => {
    const s = launch();
    s.x = MOON_RADIUS + terrainHeight(1, 0, 0) + 0.6;
    s.vx = -1;
    s.vy = 12;
    s.vz = 0;
    s.orientation.setFromUnitVectors(new Vector3(0, 1, 0), new Vector3(1, 0, 0));
    advanceFlight(s, free, 2);
    expect(s.status).toBe('crashed');
    expect(Math.abs(velocities(s).radial)).toBeLessThan(3);
    expect(velocities(s).tangent).toBeGreaterThan(11);
  });
});
