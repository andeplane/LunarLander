import { Vector3 } from 'three';
import { describe, expect, it } from 'vitest';
import { HOLD_RATE } from './attitude';
import {
  advanceFlight,
  type FlightControls,
  type FlightState,
  killRotation,
  launch,
} from './flight';
import { RCS_CAPACITY } from './RCS';
import { RCSJets } from './RCSJets';

const free: FlightControls = { attitude: 'inertial', lever: 0 };

function expectBalancedThrust(jets: RCSJets, bodyAxis: Vector3, sign: number) {
  const net = new Vector3();
  const torque = new Vector3();
  let fired = 0;
  for (const nozzle of jets.group.children) {
    if (!nozzle.visible) continue;
    fired++;
    const force = new Vector3(0, -1, 0).applyQuaternion(nozzle.quaternion);
    net.add(force);
    torque.add(nozzle.position.clone().cross(force));
  }
  expect(fired).toBe(4);
  expect(net.length()).toBeLessThan(1e-10);
  expect(torque.normalize().dot(bodyAxis) * sign).toBeGreaterThan(0.99);
}

function accelerateAndCoast(s: FlightState) {
  const initialMain = s.fuel;
  advanceFlight(s, { ...free, pitchInput: 1 }, 0.6);
  const accelerating = s.rcsFiring.slice();
  const spent = RCS_CAPACITY - s.rcsFuel;
  advanceFlight(s, free, 0.4);
  expect(s.rcsFiring.every((duty) => duty === 0)).toBe(true);
  expect(s.rcsFuel).toBe(RCS_CAPACITY - spent);
  return { initialMain, accelerating, spent };
}

describe('reaction control system', () => {
  it.each([
    ['pitchInput', new Vector3(1, 0, 0)],
    ['rollInput', new Vector3(0, 1, 0)],
    ['yawInput', new Vector3(0, 0, -1)],
  ] as const)('fires force-balanced physical nozzles for %s in either direction', (axis, bodyAxis) => {
    for (const sign of [-1, 1]) {
      const s = launch();
      const jets = new RCSJets();
      advanceFlight(s, { ...free, [axis]: sign }, 0.1);
      jets.update(s);
      expectBalancedThrust(jets, bodyAxis, sign);
      expect(s.angularVelocity.dot(bodyAxis) * sign).toBeCloseTo(0.055, 8);
      expect(s.rcsFuel).toBeLessThan(RCS_CAPACITY);
      advanceFlight(s, free, 0.1);
      jets.update(s);
      expect(jets.group.children.some((jet) => jet.visible)).toBe(false);
      jets.dispose();
    }
  });

  it('coasts without consumption and brakes with the opposite jets and separate propellant', () => {
    const s = launch();
    const { initialMain, accelerating, spent } = accelerateAndCoast(s);
    killRotation(s);
    expect(s.arrestingSpin).toBe(true);
    advanceFlight(s, free, 0.1);
    expect(s.angularVelocity.x).toBeCloseTo(0.275);
    expect(s.rcsFiring.filter((duty) => duty > 0)).toHaveLength(4);
    expect(s.rcsFiring.every((duty, i) => duty * accelerating[i] === 0)).toBe(true);
    advanceFlight(s, free, 0.6);
    expect(s.angularVelocity.length()).toBe(0);
    expect(s.arrestingSpin).toBe(false);
    expect(RCS_CAPACITY - s.rcsFuel).toBeCloseTo(spent * 2, 8);
    expect(s.fuel).toBe(initialMain);
  });

  it('limits the last impulse to available fuel and preserves spin after the tank empties', () => {
    const s = launch();
    s.rcsFuel = 0.01;
    advanceFlight(s, { ...free, rollInput: 1 }, 0.1);
    expect(s.rcsFuel).toBe(0);
    const spin = s.angularVelocity.y;
    expect(spin).toBeGreaterThan(0);
    expect(spin).toBeLessThan(0.055);
    killRotation(s);
    const attitude = s.orientation.clone();
    advanceFlight(s, { attitude: 'upright', lever: 0 }, 2);
    expect(s.angularVelocity.y).toBe(spin);
    expect(s.rcsFiring.every((duty) => duty === 0)).toBe(true);
    expect(attitude.angleTo(s.orientation)).toBeCloseTo(spin * 2, 8);
    expect(s.arrestingSpin).toBe(false);
  });

  it('charges attitude tracking to RCS, and an engine burn can run with empty RCS', () => {
    const s = launch();
    const initialMain = s.fuel;
    advanceFlight(s, { attitude: 'upright', lever: 0 }, 0.6);
    expect(s.rcsFuel).toBeLessThan(RCS_CAPACITY);
    expect(s.fuel).toBe(initialMain);
    s.rcsFuel = 0;
    advanceFlight(s, { ...free, lever: 0.5 }, 0.5);
    expect(s.throttle).toBe(0.5);
    expect(s.fuel).toBeLessThan(initialMain);
  });

  describe('attitude hold', () => {
    const hold: FlightControls = { ...free, hold: true };

    it('turns at a fixed rate while a key is held and stops at the release angle', () => {
      const s = launch();
      advanceFlight(s, { ...hold, pitchInput: 1 }, 3);
      expect(s.angularVelocity.x).toBeCloseTo(HOLD_RATE, 8);
      expect(Math.hypot(s.angularVelocity.y, s.angularVelocity.z)).toBeLessThan(1e-12);
      advanceFlight(s, hold, 1);
      expect(s.angularVelocity.length()).toBe(0);
      const stopped = s.orientation.clone();
      const fuel = s.rcsFuel;
      advanceFlight(s, hold, 5);
      expect(stopped.angleTo(s.orientation)).toBeLessThan(1e-12);
      expect(s.rcsFuel).toBe(fuel);
      expect(s.rcsFiring.every((duty) => duty === 0)).toBe(true);
    });

    it('damps an existing tumble on every axis and pays for it from the RCS tank', () => {
      const s = launch();
      s.angularVelocity.set(0.3, -0.2, 0.4);
      advanceFlight(s, hold, 3);
      expect(s.angularVelocity.length()).toBe(0);
      expect(s.rcsFuel).toBeLessThan(RCS_CAPACITY);
    });

    it('cancels cross-axis drift while turning on one axis', () => {
      const s = launch();
      s.angularVelocity.set(0, 0.2, 0);
      advanceFlight(s, { ...hold, yawInput: 1 }, 3);
      expect(s.angularVelocity.z).toBeCloseTo(-HOLD_RATE, 8);
      expect(Math.abs(s.angularVelocity.y)).toBeLessThan(1e-12);
    });
  });
});
