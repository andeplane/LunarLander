import { Quaternion, Vector3 } from 'three';
import type { FlightControls, FlightState } from './flight';

const UP = new Vector3(0, 1, 0);
const RIGHT = new Vector3(1, 0, 0);
const spin = new Quaternion();
const localAxis = new Vector3();
const worldAxis = new Vector3();
const current = new Vector3();
const RCS_ACCELERATION = 0.55; // rad/s² at full stick
const MAX_RATE = 1.2; // rad/s
const PRESET_SLEW = 0.65; // rad/s

export function killRotation(state: FlightState) {
  state.angularVelocity.set(0, 0, 0);
}

/** Body axes are X right, Y thrust/nose and Z instrument top. Body rates persist in free flight. */
export function rotateCraft(
  state: FlightState,
  controls: FlightControls,
  target: Vector3,
  dt: number
) {
  const orientation = state.orientation;
  const rates = state.angularVelocity;
  if (controls.attitude === 'inertial') {
    const oldX = rates.x,
      oldY = rates.y,
      oldZ = rates.z;
    rates.x += (controls.pitchInput ?? 0) * RCS_ACCELERATION * dt;
    rates.y += (controls.rollInput ?? 0) * RCS_ACCELERATION * dt;
    rates.z -= (controls.yawInput ?? 0) * RCS_ACCELERATION * dt;
    rates.clampLength(0, MAX_RATE);
    localAxis.set(oldX + rates.x, oldY + rates.y, oldZ + rates.z).multiplyScalar(0.5);
    const rate = localAxis.length();
    if (rate > 0) {
      spin.setFromAxisAngle(localAxis.multiplyScalar(1 / rate), rate * dt);
      orientation.multiply(spin).normalize();
    }
  } else {
    // Minimal rotation of the thrust axis transports the existing roll into the
    // commanded attitude. Rebuilding a look-at quaternion here would discard that roll.
    current.copy(UP).applyQuaternion(orientation);
    worldAxis.crossVectors(current, target);
    const sine = worldAxis.length();
    const angle = Math.atan2(sine, current.dot(target));
    if (angle > 1e-9) {
      if (sine < 1e-8) worldAxis.copy(RIGHT).applyQuaternion(orientation);
      else worldAxis.multiplyScalar(1 / sine);
      const step = Math.min(angle, PRESET_SLEW * dt);
      localAxis.copy(worldAxis).applyQuaternion(spin.copy(orientation).invert());
      orientation.premultiply(spin.setFromAxisAngle(worldAxis, step)).normalize();
      if (angle <= step) rates.set(0, 0, 0);
      else rates.copy(localAxis).multiplyScalar(step / dt);
    } else rates.set(0, 0, 0);
  }

  return updateThrustAxis(state).dot(target);
}

export function updateThrustAxis(state: FlightState) {
  current.copy(UP).applyQuaternion(state.orientation);
  state.thrustX = current.x;
  state.thrustY = current.y;
  state.thrustZ = current.z;
  return current;
}
