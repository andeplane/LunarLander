import { Matrix4, Quaternion, Vector3 } from 'three';
import { LANDER_CONFIG } from '../lander/config';
import { rotateCraft, updateThrustAxis } from './attitude';
import {
  TERRAIN_MAX_HEIGHT,
  TERRAIN_MAX_SLOPE,
  TERRAIN_MIN_HEIGHT,
  terrainHeight,
} from './geology';
import { RCS_CAPACITY, RCS_NOZZLES } from './RCS';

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
  rcsFuel: number;
  rcsFiring: Float32Array;
  arrestingSpin: boolean;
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
  /** Inertial mode only: hold attitude when no rotation key is pressed. */
  hold?: boolean;
}
export interface FlightPath {
  points: OrbitPoint[];
  periapsis: OrbitPoint | null;
  apoapsis: OrbitPoint | null;
  impact: OrbitPoint | null;
  /** Osculating apsis elevations above mean lunar radius, in metres. */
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
    rcsFuel: RCS_CAPACITY,
    rcsFiring: new Float32Array(RCS_NOZZLES.length),
    arrestingSpin: false,
    elapsed: 0,
    status: 'flying',
  };
}

/** Elevation above the mean lunar radius, in metres. */
export function altitude(s: OrbitPoint) {
  return Math.hypot(s.x, s.y, s.z) - MOON_RADIUS;
}

/** Radial clearance of the landing feet above the same relief used by the surface mesh. */
export function groundClearance(s: OrbitPoint) {
  const r = Math.hypot(s.x, s.y, s.z);
  return r - MOON_RADIUS - terrainHeight(s.x / r, s.y / r, s.z / r);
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

export function deltaV(fuel: number, rcsFuel = RCS_CAPACITY) {
  return EXHAUST_SPEED * Math.log1p(fuel / (DRY_MASS + rcsFuel));
}

export function fullThrustAcceleration(s: FlightState) {
  return ENGINE_FORCE / (DRY_MASS + s.fuel + s.rcsFuel);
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
    const maxAccel = fullThrustAcceleration(s);
    // Reserve altitude while arresting orbital velocity. The horizontal demand
    // points opposite the full tangent velocity, including any crossrange drift.
    const room = Math.max(0, groundClearance(s) - 0.0059 * tangent * tangent);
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

/** Search in flight order. An entire interval is clear if its minimum radius is
 * above all relief, or above the tallest ground reachable from its starting
 * height under the terrain's slope bound. This also finds intervening ridges
 * when both endpoints are clear. Sub-decimetre grazing is below mesh precision. */
function firstGroundCrossing(
  end: number,
  minimumAt: number,
  minimumRadius: number,
  groundMetresPerUnit: number,
  radiusAt: (t: number) => number,
  heightAt: (t: number) => number
): number | null {
  function search(
    lo: number,
    hi: number,
    rLo: number,
    rHi: number,
    knownHeight?: number
  ): number | null {
    const rMin = minimumAt >= lo && minimumAt <= hi ? minimumRadius : Math.min(rLo, rHi);
    if (rMin > MOON_RADIUS + TERRAIN_MAX_HEIGHT) return null;
    const ground = knownHeight ?? heightAt(lo);
    if (rLo <= MOON_RADIUS + ground) return lo;
    const distance = (hi - lo) * groundMetresPerUnit;
    if (rMin > MOON_RADIUS + ground + distance * TERRAIN_MAX_SLOPE) return null;
    if (distance <= 0.1) {
      if (rHi > MOON_RADIUS + heightAt(hi)) return null;
      // A near-vertical trajectory can cover the last vertical kilometre within
      // centimetres of surface arc, so refine even very short angular intervals.
      let clear = lo;
      let contact = hi;
      for (let i = 0; i < 36; i++) {
        const mid = (clear + contact) * 0.5;
        if (radiusAt(mid) > MOON_RADIUS + heightAt(mid)) clear = mid;
        else contact = mid;
      }
      return contact;
    }
    const mid = (lo + hi) * 0.5;
    const rMid = radiusAt(mid);
    return search(lo, mid, rLo, rMid, ground) ?? search(mid, hi, rMid, rHi);
  }
  return search(0, end, radiusAt(0), radiusAt(end));
}

function contactFraction(s: OrbitPoint, dx: number, dy: number, dz: number) {
  const distanceSquared = dx * dx + dy * dy + dz * dz;
  const closest = distanceSquared
    ? Math.max(0, Math.min(1, -(s.x * dx + s.y * dy + s.z * dz) / distanceSquared))
    : 0;
  const radiusAt = (t: number) => Math.hypot(s.x + t * dx, s.y + t * dy, s.z + t * dz);
  const minimum = radiusAt(closest);
  if (minimum > MOON_RADIUS + TERRAIN_MAX_HEIGHT) return null;
  const heightAt = (t: number) => {
    const x = s.x + t * dx,
      y = s.y + t * dy,
      z = s.z + t * dz;
    const r = Math.hypot(x, y, z);
    return terrainHeight(x / r, y / r, z / r);
  };
  const arcBound = (Math.sqrt(distanceSquared) * MOON_RADIUS) / minimum;
  return firstGroundCrossing(1, closest, minimum, arcBound, radiusAt, heightAt);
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
    const previousRcsFuel = s.rcsFuel;
    previousOrientation.copy(s.orientation);
    previousRates.copy(s.angularVelocity);
    pointEngine(s, controls, dt);
    const used = Math.min(s.fuel, s.throttle * PROP_FLOW * dt);
    const meanMass = DRY_MASS + s.fuel - used / 2 + (previousRcsFuel + s.rcsFuel) / 2;
    const thrust = (used * EXHAUST_SPEED) / (dt * meanMass);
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
      s.rcsFuel = previousRcsFuel + (s.rcsFuel - previousRcsFuel) * fraction;
      s.orientation.copy(previousOrientation.slerp(s.orientation, fraction));
      s.angularVelocity.copy(previousRates.lerp(s.angularVelocity, fraction));
      updateThrustAxis(s);
      const { radial, tangent } = velocities(s);
      const limits = LANDER_CONFIG.touchdown;
      const upright =
        (s.thrustX * s.x + s.thrustY * s.y + s.thrustZ * s.z) / Math.hypot(s.x, s.y, s.z);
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
    if (s.status !== 'flying') {
      s.rcsFiring.fill(0);
      s.arrestingSpin = false;
    }
  }
}
/** Keyboard slots 1–9, in order. Clearance is radar height above local terrain. */
export const WARP_LEVELS = [
  { rate: 1, clearance: 0 },
  { rate: 2, clearance: 50 },
  { rate: 4, clearance: 150 },
  { rate: 8, clearance: 400 },
  { rate: 16, clearance: 1_000 },
  { rate: 32, clearance: 2_500 },
  { rate: 64, clearance: 5_000 },
  { rate: 96, clearance: 7_500 },
  { rate: 256, clearance: 10_000 },
] as const;

export function safeWarp(s: FlightState, requested: number) {
  if (requested <= 1) return 1;
  const highest = WARP_LEVELS[WARP_LEVELS.length - 1];
  if (altitude(s) >= TERRAIN_MAX_HEIGHT + highest.clearance)
    return Math.min(requested, highest.rate);
  const h = groundClearance(s);
  for (let i = WARP_LEVELS.length - 1; i > 0; i--) {
    if (h >= WARP_LEVELS[i].clearance) return Math.min(requested, WARP_LEVELS[i].rate);
  }
  return 1;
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
  // Energy remains well conditioned as angular momentum tends to zero.
  const inverseAxis = 2 / r - (radial * radial + tangent * tangent) / LUNAR_MU;
  const apoRadius = inverseAxis > 0 ? 2 / inverseAxis - periRadius : null;
  const path: FlightPath = {
    points: [{ x: s.x, y: s.y, z: s.z }],
    impact: null,
    periapsis: null,
    apoapsis: null,
    periAltitude: periRadius - MOON_RADIUS,
    apoAltitude: apoRadius === null ? null : apoRadius - MOON_RADIUS,
  };
  if (s.status !== 'flying') return path;
  if (tangent < 1e-8) {
    // With vanishing angular momentum the ellipse collapses to a line through the centre.
    const energy = (radial * radial) / 2 - LUNAR_MU / r;
    const apex = energy < 0 ? -LUNAR_MU / energy : null;
    path.apoAltitude = apex === null ? null : apex - MOON_RADIUS;
    if (radial > 0 && (apex === null || apex > MOON_RADIUS * 5)) {
      path.points.push(up.clone().multiplyScalar(MOON_RADIUS * 5));
      return path;
    }
    if (radial > 0 && apex !== null) {
      path.apoapsis = up.clone().multiplyScalar(apex);
      path.points.push(path.apoapsis);
    }
    path.impact = up.clone().multiplyScalar(MOON_RADIUS + terrainHeight(up.x, up.y, up.z));
    path.points.push(path.impact);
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
    // Solve for tan(theta/2). Subtracting near-equal angles around pi would
    // lose the short arc between the craft and terrain on a steep approach.
    const c = (p * (radius - r)) / (r * radius);
    const a = c - 2 * ec;
    const b = 2 * es;
    const discriminant = b * b - 4 * a * c;
    if (discriminant < 0) return Infinity;
    const q = -0.5 * (b + (b >= 0 ? 1 : -1) * Math.sqrt(discriminant));
    let next = Infinity;
    for (const t of [q / a, c / q]) {
      const theta = 2 * Math.atan(t);
      const radialSign = ec * Math.sin(theta) - es * Math.cos(theta);
      if (descending ? radialSign < 0 : radialSign >= 0) next = Math.min(next, positive(theta));
    }
    return next;
  };
  let end = TAU;
  if (apoRadius === null || apoRadius > MOON_RADIUS * 5)
    end = Math.min(end, crossing(MOON_RADIUS * 5, false));
  // Stop the search at the deepest possible terrain. Beyond that point the
  // craft must already have struck, even when the mean sphere is still clear.
  if (periRadius <= MOON_RADIUS + TERRAIN_MIN_HEIGHT)
    end = Math.min(end, crossing(MOON_RADIUS + TERRAIN_MIN_HEIGHT, true));
  // Half-angle form avoids cancellation for a nearly radial trajectory (ec ≈ -1).
  const radiusAt = (theta: number) =>
    p / (p / r - 2 * ec * Math.sin(theta / 2) ** 2 + es * Math.sin(theta));
  const periTheta = positive(phase);
  if (periRadius <= MOON_RADIUS + TERRAIN_MAX_HEIGHT) {
    const heightAt = (theta: number) => {
      const direction = point(theta, 1);
      return terrainHeight(direction.x, direction.y, direction.z);
    };
    const hit = firstGroundCrossing(end, periTheta, periRadius, MOON_RADIUS, radiusAt, heightAt);
    if (hit !== null) {
      end = hit;
      path.impact = point(hit, radiusAt(hit));
    }
  }
  const segments = 240;
  for (let i = 1; i <= segments; i++) {
    const theta = (end * i) / segments;
    const radius = radiusAt(theta);
    path.points.push(i === segments && path.impact ? path.impact : point(theta, radius));
  }
  if (ecc > 1e-5) {
    if (periTheta <= end) path.periapsis = point(phase, periRadius);
    if (positive(phase + Math.PI) <= end && apoRadius !== null && apoRadius <= MOON_RADIUS * 5)
      path.apoapsis = point(phase + Math.PI, apoRadius);
  }
  return path;
}
