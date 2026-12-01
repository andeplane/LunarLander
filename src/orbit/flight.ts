import { Matrix4, Quaternion, Vector3 } from 'three';
import { LANDER_CONFIG } from '../lander/config';
import { rotateCraft, updateThrustAxis } from './attitude';

export { killRotation } from './attitude';

// Flight in a nonrotating Moon-centred inertial frame. Distances are metres, velocities m/s.
export const MOON_RADIUS = 1_737_400;
export const LUNAR_MU = 4.9048695e12;
export const START_ALTITUDE = 18_000;
export const FUEL_CAPACITY = 8_300;
const DRY_MASS = 6_200;
const ENGINE_FORCE = 45_000;
const EXHAUST_SPEED = 311 * 9.80665;
const PROP_FLOW = ENGINE_FORCE / EXHAUST_SPEED;
const TAU = 2 * Math.PI;

export interface OrbitPoint {
  x: number;
  y: number;
  z: number;
}
export interface FlightState extends OrbitPoint {
  orientation: Quaternion;
  /** Angular rates in body axes, in rad/s. */
  angularVelocity: Vector3;
  vx: number;
  vy: number;
  vz: number;
  thrustX: number;
  thrustY: number;
  thrustZ: number;
  throttle: number;
  fuel: number;
  elapsed: number;
  status: 'flying' | 'landed' | 'crashed' | 'escaped';
}
export type Attitude = 'retrograde' | 'prograde' | 'upright' | 'pitch' | 'guided' | 'inertial';
export interface FlightControls {
  attitude: Attitude;
  lever: number;
  pitchDeg?: number;
  pitchInput?: number;
  yawInput?: number;
  rollInput?: number;
}
export interface FlightPath {
  points: OrbitPoint[];
  periapsis: OrbitPoint | null;
  apoapsis: OrbitPoint | null;
  impact: OrbitPoint | null;
  periAltitude: number;
  apoAltitude: number | null;
}

export function launch(inclinationDegrees = 0): FlightState {
  const x = MOON_RADIUS + START_ALTITUDE;
  const angle = (inclinationDegrees * Math.PI) / 180;
  const speed = Math.sqrt(LUNAR_MU / x);
  const radial = new Vector3(1, 0, 0);
  const downrange = new Vector3(0, Math.sin(angle), Math.cos(angle));
  const normal = new Vector3().crossVectors(radial, downrange);
  const thrust = downrange.clone().negate();
  return {
    x,
    y: 0,
    z: 0,
    vx: 0,
    vy: downrange.y * speed,
    vz: downrange.z * speed,
    orientation: new Quaternion().setFromRotationMatrix(
      new Matrix4().makeBasis(normal, thrust, radial)
    ),
    angularVelocity: new Vector3(),
    thrustX: thrust.x,
    thrustY: thrust.y,
    thrustZ: thrust.z,
    throttle: 0,
    fuel: FUEL_CAPACITY,
    elapsed: 0,
    status: 'flying',
  };
}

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

function newFrame() {
  return { radial: new Vector3(), downrange: new Vector3(), normal: new Vector3() };
}
/** Local radial / downrange basis of the instantaneous osculating plane.
 * A vertical trajectory has no downrange, so use local east (or +Z at a pole). */
export function groundFrame(s: FlightState, out = newFrame()) {
  out.radial.set(s.x, s.y, s.z).normalize();
  out.downrange.set(s.vx, s.vy, s.vz);
  out.downrange.addScaledVector(out.radial, -out.downrange.dot(out.radial));
  if (out.downrange.lengthSq() < 1e-14) {
    out.downrange.set(out.radial.z, 0, -out.radial.x);
    if (out.downrange.lengthSq() < 1e-14) {
      out.downrange.set(0, 0, 1).addScaledVector(out.radial, -out.radial.z);
    }
  }
  out.downrange.normalize();
  out.normal.crossVectors(out.radial, out.downrange);
  return out;
}

export function deltaV(fuel: number) {
  return EXHAUST_SPEED * Math.log1p(fuel / DRY_MASS);
}

const steeringFrame = newFrame();
const target = new Vector3();
function pointEngine(s: FlightState, controls: FlightControls, dt: number) {
  const r = Math.hypot(s.x, s.y, s.z);
  const { radial: up, downrange } = groundFrame(s, steeringFrame);
  target.copy(up);
  let power = controls.lever;
  if (controls.attitude === 'guided') {
    const { radial, tangent } = velocities(s);
    const maxAccel = ENGINE_FORCE / (DRY_MASS + s.fuel);
    // Reserve altitude while arresting orbital velocity. The horizontal demand
    // points opposite the full tangent velocity, including any crossrange drift.
    const room = Math.max(0, r - MOON_RADIUS - 0.0059 * tangent * tangent);
    const sink = Math.min(52, Math.max(0.7, Math.sqrt(0.65 * room)));
    const lift = Math.max(
      0,
      Math.min(maxAccel, LUNAR_MU / (r * r) - (tangent * tangent) / r + (-sink - radial) * 0.65)
    );
    const lateral = -Math.min(
      Math.sqrt(Math.max(0, maxAccel * maxAccel - lift * lift)),
      tangent * 0.7
    );
    target.multiplyScalar(lift).addScaledVector(downrange, lateral);
    power = target.length() / maxAccel;
  } else if (controls.attitude === 'pitch') {
    const pitch = ((controls.pitchDeg ?? 0) * Math.PI) / 180;
    target.multiplyScalar(Math.cos(pitch)).addScaledVector(downrange, Math.sin(pitch));
  } else if (controls.attitude === 'prograde' || controls.attitude === 'retrograde') {
    target.set(s.vx, s.vy, s.vz);
    if (controls.attitude === 'retrograde') target.negate();
  }
  if (target.lengthSq() < 1e-14) target.copy(up);
  target.normalize();
  const alignment = rotateCraft(s, controls, target, dt);
  if (controls.attitude === 'guided') power *= Math.max(0, Math.min(1, (alignment - 0.9) / 0.09));
  s.throttle = s.fuel > 0 ? Math.max(0, Math.min(1, power)) : 0;
}

/** Earliest crossing of the sphere along a short integration step. */
function contactFraction(s: OrbitPoint, dx: number, dy: number, dz: number) {
  const a = dx * dx + dy * dy + dz * dz;
  const b = s.x * dx + s.y * dy + s.z * dz;
  if (!a || b >= 0) return null;
  const c = s.x * s.x + s.y * s.y + s.z * s.z - MOON_RADIUS ** 2;
  const d = b * b - a * c;
  if (d < 0) return null;
  const t = c / (-b + Math.sqrt(d));
  return t >= 0 && t <= 1 ? t : null;
}

const previousOrientation = new Quaternion();
const previousRates = new Vector3();

export function advanceFlight(
  s: FlightState,
  controls: FlightControls,
  seconds: number,
  requestedWarp = 1
): void {
  let remaining = seconds;
  while (s.status === 'flying' && remaining > 1e-9) {
    // Re-evaluate warp at each physics step so a slow render frame cannot skip the approach limit.
    const warp = safeWarp(s, requestedWarp);
    const dt = Math.min(remaining * warp, 0.1);
    previousOrientation.copy(s.orientation);
    previousRates.copy(s.angularVelocity);
    pointEngine(s, controls, dt);
    const used = Math.min(s.fuel, s.throttle * PROP_FLOW * dt);
    const thrust = (used * EXHAUST_SPEED) / (dt * (DRY_MASS + s.fuel - used / 2));
    const g0 = -LUNAR_MU / Math.hypot(s.x, s.y, s.z) ** 3;
    const ax = g0 * s.x + thrust * s.thrustX,
      ay = g0 * s.y + thrust * s.thrustY,
      az = g0 * s.z + thrust * s.thrustZ;
    const dx = (s.vx + 0.5 * ax * dt) * dt,
      dy = (s.vy + 0.5 * ay * dt) * dt,
      dz = (s.vz + 0.5 * az * dt) * dt;
    const hit = contactFraction(s, dx, dy, dz);
    const fraction = hit ?? 1;
    s.x += dx * fraction;
    s.y += dy * fraction;
    s.z += dz * fraction;
    const g1 = -LUNAR_MU / Math.hypot(s.x, s.y, s.z) ** 3;
    s.vx += 0.5 * (ax + g1 * s.x + thrust * s.thrustX) * dt * fraction;
    s.vy += 0.5 * (ay + g1 * s.y + thrust * s.thrustY) * dt * fraction;
    s.vz += 0.5 * (az + g1 * s.z + thrust * s.thrustZ) * dt * fraction;
    s.fuel = Math.max(0, s.fuel - used * fraction);
    if (s.fuel < 1e-7) {
      s.fuel = 0;
      s.throttle = 0;
    }
    s.elapsed += dt * fraction;
    remaining -= dt / warp;
    if (hit !== null) {
      // Stop the attitude integrator at contact too; the remaining part of the
      // last step must not tip a marginally upright touchdown past its limit.
      s.orientation.copy(previousOrientation.slerp(s.orientation, fraction));
      s.angularVelocity.copy(previousRates.lerp(s.angularVelocity, fraction));
      updateThrustAxis(s);
      const { radial, tangent } = velocities(s);
      const limits = LANDER_CONFIG.touchdown;
      const upright = (s.thrustX * s.x + s.thrustY * s.y + s.thrustZ * s.z) / MOON_RADIUS;
      s.status =
        Math.abs(radial) <= limits.goodVSpeed &&
        Math.abs(tangent) <= limits.goodDrift &&
        upright >= Math.cos((limits.goodTiltDeg * Math.PI) / 180)
          ? 'landed'
          : 'crashed';
      s.throttle = 0;
    } else if (
      Math.hypot(s.x, s.y, s.z) > MOON_RADIUS * 5 &&
      (s.vx * s.vx + s.vy * s.vy + s.vz * s.vz) / 2 >= LUNAR_MU / Math.hypot(s.x, s.y, s.z)
    ) {
      s.status = 'escaped';
      s.throttle = 0;
    }
  }
}
export function safeWarp(s: FlightState, requested: number) {
  const h = altitude(s);
  if (h < 50) return Math.min(requested, 2);
  if (h < 1000) return Math.min(requested, 8);
  return requested;
}

/** Sample the osculating conic (engines off), starting at the craft and ending at the
 * first impact, one revolution, or the outgoing five-radius chart boundary. */
export function predictPath(s: FlightState): FlightPath {
  const r = Math.hypot(s.x, s.y, s.z);
  const { radial: up, downrange } = groundFrame(s);
  const { radial, tangent } = velocities(s);
  const momentum = r * Math.abs(tangent);
  const p = (momentum * momentum) / LUNAR_MU;
  // In the current radial / downrange basis, r(theta) = p / (1 + ec*cos + es*sin).
  const ec = p / r - 1,
    es = (-momentum * radial) / LUNAR_MU;
  const ecc = Math.hypot(ec, es);
  const periRadius = p / (1 + ecc);
  const apoRadius = ecc < 1 ? p / (1 - ecc) : null;
  const path: FlightPath = {
    points: [{ x: s.x, y: s.y, z: s.z }],
    impact: null,
    periapsis: null,
    apoapsis: null,
    periAltitude: periRadius - MOON_RADIUS,
    apoAltitude: apoRadius === null ? null : apoRadius - MOON_RADIUS,
  };
  if (s.status !== 'flying') return path;
  if (Math.abs(tangent) < 0.02) {
    // With vanishing angular momentum the ellipse collapses to a line through the centre.
    const energy = (radial * radial) / 2 - LUNAR_MU / r;
    const apex = energy < 0 ? -LUNAR_MU / energy : null;
    path.apoAltitude = apex === null ? null : apex - MOON_RADIUS;
    if (radial > 0 && apex !== null) {
      path.apoapsis = up.clone().multiplyScalar(apex);
      path.points.push(path.apoapsis);
    }
    if (radial <= 0 || apex !== null) {
      path.impact = up.clone().multiplyScalar(MOON_RADIUS);
      path.points.push(path.impact);
    } else path.points.push(up.clone().multiplyScalar(MOON_RADIUS * 5));
    return path;
  }
  const phase = Math.atan2(es, ec);
  const positive = (angle: number) => ((angle % TAU) + TAU) % TAU;
  const point = (theta: number, radius: number) => {
    const c = Math.cos(theta),
      sn = Math.sin(theta);
    return {
      x: radius * (up.x * c + downrange.x * sn),
      y: radius * (up.y * c + downrange.y * sn),
      z: radius * (up.z * c + downrange.z * sn),
    };
  };
  const crossing = (radius: number, descending: boolean) => {
    const cosine = (p / radius - 1) / ecc;
    if (cosine < -1 || cosine > 1) return Infinity;
    return positive(phase + (descending ? -1 : 1) * Math.acos(cosine));
  };
  let end = TAU;
  if (apoRadius === null || apoRadius > MOON_RADIUS * 5)
    end = Math.min(end, crossing(MOON_RADIUS * 5, false));
  if (periRadius <= MOON_RADIUS) {
    const hitAngle = crossing(MOON_RADIUS, true);
    if (hitAngle <= end) {
      end = hitAngle;
      path.impact = point(end, MOON_RADIUS);
    }
  }
  const segments = 240;
  for (let i = 1; i <= segments; i++) {
    const theta = (end * i) / segments;
    const radius = p / (1 + ec * Math.cos(theta) + es * Math.sin(theta));
    path.points.push(i === segments && path.impact ? path.impact : point(theta, radius));
  }
  if (ecc > 1e-5) {
    if (positive(phase) <= end && periRadius >= MOON_RADIUS)
      path.periapsis = point(phase, periRadius);
    if (positive(phase + Math.PI) <= end && apoRadius !== null && apoRadius <= MOON_RADIUS * 5)
      path.apoapsis = point(phase + Math.PI, apoRadius);
  }
  return path;
}
