import { Quaternion, Vector3 } from 'three';
import { describe, expect, it } from 'vitest';
import { advanceFlight, launch } from './flight';
import { headingDegrees, instrumentFrame } from './Navball';

const initial = {
  x: 1,
  y: 0,
  z: 0,
  vx: 0,
  vy: 3,
  vz: 4,
  orientation: new Quaternion(),
};

describe('navball projection', () => {
  it('uses geographic east, north and up at the prime meridian', () => {
    const frame = instrumentFrame(initial);
    expect(frame.up.toArray()).toEqual([1, 0, 0]);
    expect(frame.east.distanceTo(new Vector3(0, -1, 0))).toBeCloseTo(0);
    expect(frame.north.distanceTo(new Vector3(0, 0, 1))).toBeCloseTo(0);
    expect(frame.prograde?.y).toBeCloseTo(0.8);
    expect(frame.prograde?.z).toBeCloseTo(0.6);
  });

  it('increases geographic heading when the level launch vehicle yaws right', () => {
    const state = launch();
    expect(headingDegrees(instrumentFrame(state))).toBe(90);
    advanceFlight(state, { attitude: 'inertial', lever: 0, yawInput: 1 }, 0.8);
    const frame = instrumentFrame(state);
    expect(Math.abs(frame.up.z)).toBeLessThan(0.01);
    expect(headingDegrees(frame)).toBeGreaterThan(90);
    expect(headingDegrees(frame)).toBeLessThan(180);
  });

  it('keeps velocity aligned with the nose through arbitrary pitch, yaw and roll', () => {
    const orientation = new Quaternion().setFromAxisAngle(new Vector3(1, 2, -3).normalize(), 2.1);
    const velocity = new Vector3(0, 100, 0).applyQuaternion(orientation);
    for (const sign of [-1, 1]) {
      const frame = instrumentFrame({
        ...initial,
        orientation,
        vx: velocity.x * sign,
        vy: velocity.y * sign,
        vz: velocity.z * sign,
      });
      expect(frame.prograde?.distanceTo(new Vector3(0, 0, sign))).toBeCloseTo(0);
    }
  });

  it('roll moves the hemisphere and velocity marks around the fixed thrust axis', () => {
    const orientation = new Quaternion().setFromAxisAngle(new Vector3(0, 1, 0), Math.PI / 2);
    const frame = instrumentFrame({ ...initial, orientation });
    expect(frame.up.distanceTo(new Vector3(0, 1, 0))).toBeCloseTo(0);
    expect(frame.east.distanceTo(new Vector3(1, 0, 0))).toBeCloseTo(0);
    expect(frame.prograde?.x).toBeCloseTo(-0.8);
    expect(frame.prograde?.z).toBeCloseTo(0.6);
  });

  it('keeps an orthogonal prime-meridian reference at either pole and omits markers at rest', () => {
    for (const y of [-1, 1]) {
      const frame = instrumentFrame({ ...initial, x: 0, y, vy: 0, vz: 0 });
      expect(frame.east.distanceTo(new Vector3(0, -1, 0))).toBeCloseTo(0);
      expect(frame.north.length()).toBeCloseTo(1);
      expect(frame.east.dot(frame.north)).toBeCloseTo(0);
      expect(frame.east.dot(frame.up)).toBeCloseTo(0);
      expect(frame.north.dot(frame.up)).toBeCloseTo(0);
      expect(frame.prograde).toBeNull();
    }
  });
});
