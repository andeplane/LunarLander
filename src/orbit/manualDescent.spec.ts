import type { Vector3 } from 'three';
import { expect, it } from 'vitest';
import {
  advanceFlight,
  type FlightState,
  fullThrustAcceleration,
  groundClearance,
  groundFrame,
  LUNAR_MU,
  launch,
  velocities,
} from './flight';

const STEP_SECONDS = 0.1;
const MAX_DESCENT_SECONDS = 1600;
const MAX_SINK_SPEED = 34;
const FINAL_SINK_SPEED = 0.8;
const SINK_GAIN = 0.53;
const THROTTLE_STEPS = 100;
const ANGLE_DEADBAND = 0.009;
const RATE_DEADBAND = 0.035;
const MAX_RATE = 0.4;

// Test pilot: bleed orbital speed while tapering the sink rate near the ground.
function thrustDemand(craft: FlightState, height: number) {
  const { radial: verticalSpeed, tangent: horizontalSpeed } = velocities(craft);
  const { radial, downrange } = groundFrame(craft);
  const radius = Math.hypot(craft.x, craft.y, craft.z);
  const available = fullThrustAcceleration(craft);
  const sink = Math.min(
    MAX_SINK_SPEED,
    Math.max(FINAL_SINK_SPEED, Math.sqrt(Math.max(0, height)) * SINK_GAIN)
  );
  const neededLift =
    LUNAR_MU / radius ** 2 - horizontalSpeed ** 2 / radius + (-sink - verticalSpeed) / 2;
  const lift = Math.min(available, Math.max(0, neededLift));
  const brake = Math.min(Math.sqrt(Math.max(0, available ** 2 - lift ** 2)), horizontalSpeed / 2);
  const direction = radial.multiplyScalar(lift).addScaledVector(downrange, -brake);
  const lever = Math.round((THROTTLE_STEPS * direction.length()) / available) / THROTTLE_STEPS;
  direction.normalize().applyQuaternion(craft.orientation.clone().invert());
  return { lever, direction };
}

// Tap the same digital axes as the flight controls, with a deadband so the
// pilot can coast with every RCS valve closed.
function pulse({ angle, rate }: { angle: number; rate: number }) {
  const wantedRate =
    Math.abs(angle) < ANGLE_DEADBAND ? 0 : Math.max(-MAX_RATE, Math.min(MAX_RATE, angle));
  const error = wantedRate - rate;
  return Math.abs(error) > RATE_DEADBAND ? Math.sign(error) : 0;
}

function steering(direction: Vector3, rates: Vector3) {
  return {
    pitchInput: pulse({ angle: Math.atan2(direction.z, direction.y), rate: rates.x }),
    yawInput: pulse({ angle: Math.atan2(direction.x, direction.y), rate: -rates.z }),
    rollInput: pulse({ angle: 0, rate: rates.y }),
  };
}

function flyDescent(craft: FlightState) {
  let minimumClearance = Infinity;
  let firedRcs = false;
  for (let t = 0; t < MAX_DESCENT_SECONDS && craft.status === 'flying'; t += STEP_SECONDS) {
    const height = groundClearance(craft);
    minimumClearance = Math.min(minimumClearance, height);
    const { lever, direction } = thrustDemand(craft, height);
    const axes = steering(direction, craft.angularVelocity);
    firedRcs ||= Boolean(axes.pitchInput || axes.yawInput || axes.rollInput);
    advanceFlight(craft, { attitude: 'inertial', lever, ...axes }, STEP_SECONDS);
  }
  return { minimumClearance, firedRcs };
}

it('flies from the default parking orbit to procedural terrain using throttle and digital RCS pulses', () => {
  const craft = launch();
  const { minimumClearance, firedRcs } = flyDescent(craft);
  expect(firedRcs).toBe(true);
  expect(minimumClearance).toBeGreaterThanOrEqual(-0.00001);
  expect(craft.status).toBe('landed');
  expect(groundClearance(craft)).toBeCloseTo(0, 5);
  expect(Math.abs(velocities(craft).radial)).toBeLessThan(3);
  expect(velocities(craft).tangent).toBeLessThan(1.5);
  expect(craft.fuel).toBeGreaterThan(0);
  expect(craft.rcsFuel).toBeGreaterThan(0);
});
