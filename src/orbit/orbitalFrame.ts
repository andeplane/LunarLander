import { Vector3 } from 'three';
import type { FlightState, OrbitPoint } from './flight';

// Flight in a nonrotating Moon-centred inertial frame. Distances are metres, velocities m/s.
export const MOON_RADIUS = 1_737_400;
export const LUNAR_MU = 4.9048695e12;
export const CHART_RADIUS = MOON_RADIUS * 5;
export const MIN_DIRECTION_SQUARED = 1e-14;

/** Elevation above the mean lunar radius, in metres. */
export function altitude(s: OrbitPoint) {
  return Math.hypot(s.x, s.y, s.z) - MOON_RADIUS;
}

export function velocities(s: FlightState) {
  const r = Math.hypot(s.x, s.y, s.z);
  const radial = (s.x * s.vx + s.y * s.vy + s.z * s.vz) / r;
  const tangent = Math.hypot(
    s.vx - (radial * s.x) / r,
    s.vy - (radial * s.y) / r,
    s.vz - (radial * s.z) / r
  );
  return { radial, tangent };
}

export function newFrame() {
  return { radial: new Vector3(), downrange: new Vector3(), normal: new Vector3() };
}
/** Local radial / downrange basis of the instantaneous osculating plane.
 * A vertical trajectory has no downrange, so use local east (or +Z at a pole). */
export function groundFrame(s: FlightState, out = newFrame()) {
  out.radial.set(s.x, s.y, s.z).normalize();
  out.downrange.set(s.vx, s.vy, s.vz);
  out.downrange.addScaledVector(out.radial, -out.downrange.dot(out.radial));
  if (out.downrange.lengthSq() < MIN_DIRECTION_SQUARED) {
    out.downrange.set(out.radial.z, 0, -out.radial.x);
    if (out.downrange.lengthSq() < MIN_DIRECTION_SQUARED) {
      out.downrange.set(0, 0, 1).addScaledVector(out.radial, -out.radial.z);
    }
  }
  out.downrange.normalize();
  out.normal.crossVectors(out.radial, out.downrange);
  return out;
}
