import { Vector3 } from 'three';
import { expect, it } from 'vitest';
import {
  advanceFlight,
  fullThrustAcceleration,
  groundClearance,
  groundFrame,
  LUNAR_MU,
  launch,
  velocities,
} from './flight';

it('flies from the default parking orbit to procedural terrain using throttle and digital RCS pulses', () => {
  const craft = launch();
  const step = 0.1;
  const direction = new Vector3();
  let minimumClearance = Infinity;
  let firedRcs = false;
  for (let t = 0; t < 1600 && craft.status === 'flying'; t += step) {
    const h = groundClearance(craft);
    minimumClearance = Math.min(minimumClearance, h);
    const { radial: verticalSpeed, tangent: horizontalSpeed } = velocities(craft);
    const { radial, downrange } = groundFrame(craft);
    const radius = Math.hypot(craft.x, craft.y, craft.z);
    const available = fullThrustAcceleration(craft);
    // Test pilot: bleed orbital speed, limit sink to 34 m/s in the braking
    // phase and taper to a 0.8 m/s descent for the last few metres.
    const sink = Math.min(34, Math.max(0.8, Math.sqrt(Math.max(0, h)) * 0.53));
    const neededLift =
      LUNAR_MU / radius ** 2 - horizontalSpeed ** 2 / radius + (-sink - verticalSpeed) * 0.5;
    const lift = Math.min(available, Math.max(0, neededLift));
    const brake = Math.min(
      Math.sqrt(Math.max(0, available ** 2 - lift ** 2)),
      horizontalSpeed * 0.5
    );
    direction.copy(radial).multiplyScalar(lift).addScaledVector(downrange, -brake);
    const throttle = Math.round((100 * direction.length()) / available) / 100;
    direction.normalize().applyQuaternion(craft.orientation.clone().invert());

    // Steer by tapping the same digital axes as the flight controls, with a
    // deadband so the pilot can coast with every RCS valve closed.
    const pitchError = Math.atan2(direction.z, direction.y);
    const yawError = Math.atan2(direction.x, direction.y);
    const pulse = (angle: number, rate: number) => {
      const wantedRate = Math.abs(angle) < 0.009 ? 0 : Math.max(-0.4, Math.min(0.4, angle));
      const error = wantedRate - rate;
      return Math.abs(error) > 0.035 ? Math.sign(error) : 0;
    };
    const pitchInput = pulse(pitchError, craft.angularVelocity.x);
    const yawInput = pulse(yawError, -craft.angularVelocity.z);
    const rollInput = pulse(0, craft.angularVelocity.y);
    firedRcs ||= Boolean(pitchInput || yawInput || rollInput);
    advanceFlight(
      craft,
      { attitude: 'inertial', lever: throttle, pitchInput, yawInput, rollInput },
      step
    );
  }
  expect(firedRcs).toBe(true);
  expect(minimumClearance).toBeGreaterThanOrEqual(-0.00001);
  expect(craft.status).toBe('landed');
  expect(groundClearance(craft)).toBeCloseTo(0, 5);
  expect(Math.abs(velocities(craft).radial)).toBeLessThan(3);
  expect(velocities(craft).tangent).toBeLessThan(1.5);
  expect(craft.fuel).toBeGreaterThan(0);
  expect(craft.rcsFuel).toBeGreaterThan(0);
});
