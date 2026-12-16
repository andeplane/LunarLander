import { Vector3 } from 'three';
import type { FlightState } from './flight';

// Apollo LM-class bipropellant jets: 445 N each, about 284 s specific impulse.
export const RCS_CAPACITY = 287; // kg
const MIN_DELTA_SQUARED = 1e-24;
const FLOW_PER_JET = 445 / (284 * 9.80665); // kg/s
export const RCS_ACCELERATION = 0.55; // rad/s² from a full four-jet couple

export const RCS_QUADS = [
  { x: -1, z: -1 },
  { x: -1, z: 1 },
  { x: 1, z: -1 },
  { x: 1, z: 1 },
] as const;

// Each quad has upward, downward and two outward-facing nozzle exits.
const NOZZLE = { up: 0, down: 1, outwardX: 2, outwardZ: 3 } as const;
export const RCS_NOZZLES = RCS_QUADS.flatMap(({ x, z }) => [
  new Vector3(0, 1, 0),
  new Vector3(0, -1, 0),
  new Vector3(x, 0, 0),
  new Vector3(0, 0, z),
]);

const NOZZLES_PER_QUAD = RCS_NOZZLES.length / RCS_QUADS.length;

/** Mix a requested body rate change into physical jet couples, limited by
 * valve duty and available impulse. Perpendicular couples have zero net force. */
export function fireRCS(s: FlightState, delta: Vector3, dt: number) {
  s.rcsFiring.fill(0);
  if (s.rcsFuel <= 0 || delta.lengthSq() < MIN_DELTA_SQUARED) return;
  const maxChange = RCS_ACCELERATION * dt;
  const verticalScale = 1 / Math.max(maxChange, Math.abs(delta.x) + Math.abs(delta.z));
  const pitch = delta.x * verticalScale;
  const yaw = delta.z * verticalScale;
  const roll = Math.max(-1, Math.min(1, delta.y / maxChange));
  let dutySum = 0;
  for (let i = 0; i < RCS_QUADS.length; i++) {
    const base = i * NOZZLES_PER_QUAD;
    const { x, z } = RCS_QUADS[i];
    // Positive X torque pushes down on the +Z pair, positive Z pushes up on +X.
    const upForce = x * yaw - z * pitch;
    s.rcsFiring[base + (upForce > 0 ? NOZZLE.down : NOZZLE.up)] = Math.abs(upForce);
    // Horizontal nozzles exhaust outward; choose the one giving the desired Y torque.
    s.rcsFiring[base + (x * z * roll > 0 ? NOZZLE.outwardZ : NOZZLE.outwardX)] = Math.abs(roll);
    dutySum += Math.abs(upForce) + Math.abs(roll);
  }
  const demand = dutySum * FLOW_PER_JET * dt;
  const used = Math.min(s.rcsFuel, demand);
  const fraction = used / demand;
  if (fraction < 1) {
    for (let i = 0; i < s.rcsFiring.length; i++) s.rcsFiring[i] *= fraction;
  }
  s.rcsFuel -= used;
  s.angularVelocity.x += pitch * maxChange * fraction;
  s.angularVelocity.y += roll * maxChange * fraction;
  s.angularVelocity.z += yaw * maxChange * fraction;
}
