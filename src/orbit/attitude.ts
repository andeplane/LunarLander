import { Quaternion, Vector3 } from 'three';
import type { FlightControls, FlightState } from './flight';
import { fireRCS, RCS_ACCELERATION } from './RCS';

const UP = new Vector3(0, 1, 0);
const RIGHT = new Vector3(1, 0, 0);
const spin = new Quaternion();
const oldRate = new Vector3();
const requested = new Vector3();
const current = new Vector3();
const MAX_RATE = 1.2; // rad/s
const PRESET_SLEW = 0.65; // rad/s
/** Body rate commanded by a held key while attitude hold is on (about 23°/s). */
export const HOLD_RATE = 0.4; // rad/s

/** Request opposing jet thrust until the body comes to rest. */
export function killRotation(state: FlightState) {
  state.arrestingSpin = state.rcsFuel > 0 && state.angularVelocity.lengthSq() > 1e-16;
}

/** Body axes are X right, Y thrust/nose and Z instrument top. */
export function rotateCraft(
  state: FlightState,
  controls: FlightControls,
  target: Vector3,
  dt: number
) {
  const orientation = state.orientation;
  const rates = state.angularVelocity;
  oldRate.copy(rates);
  if (controls.attitude === 'inertial' && controls.hold) {
    // Stability assist: keys command a body rate, and every axis without input
    // is driven to rest, so the craft stops at the angle where a key is released.
    // The RCS jets pay for this, so corrections draw from the RCS tank.
    state.arrestingSpin = false;
    requested
      .set(controls.pitchInput ?? 0, controls.rollInput ?? 0, -(controls.yawInput ?? 0))
      .multiplyScalar(HOLD_RATE)
      .sub(rates);
  } else if (controls.attitude === 'inertial') {
    requested.set(controls.pitchInput ?? 0, controls.rollInput ?? 0, -(controls.yawInput ?? 0));
    if (requested.lengthSq() > 0) {
      state.arrestingSpin = false;
      requested
        .multiplyScalar(RCS_ACCELERATION * dt)
        .add(rates)
        .clampLength(0, MAX_RATE)
        .sub(rates);
    } else if (state.arrestingSpin) requested.copy(rates).negate();
  } else {
    state.arrestingSpin = false;
    // Aim the thrust axis by the shortest turn. Leave the current roll intact.
    current.copy(UP).applyQuaternion(orientation);
    requested.crossVectors(current, target);
    const sine = requested.length();
    const angle = Math.atan2(sine, current.dot(target));
    if (sine < 1e-8)
      requested.copy(RIGHT); // ambiguous 180-degree turn, in body axes
    else requested.divideScalar(sine).applyQuaternion(spin.copy(orientation).invert());
    // Reserve room to brake. The proportional term damps small tracking errors.
    const speed = Math.min(PRESET_SLEW, Math.sqrt(RCS_ACCELERATION * angle), 2 * angle);
    requested.multiplyScalar(speed).sub(rates);
  }
  fireRCS(state, requested, dt);
  if (state.arrestingSpin && rates.lengthSq() < 1e-16) {
    rates.set(0, 0, 0);
    state.arrestingSpin = false;
  }
  if (state.rcsFuel <= 0) state.arrestingSpin = false;
  // Angular velocity integrates through the step, even when no jet can fire.
  oldRate.add(rates).multiplyScalar(0.5);
  const rate = oldRate.length();
  if (rate > 0) {
    spin.setFromAxisAngle(oldRate.divideScalar(rate), rate * dt);
    orientation.multiply(spin).normalize();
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
