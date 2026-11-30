import { LANDER_CONFIG } from '../lander/config';

// Equatorial flight in an inertial Moon-centred plane. Distances are metres, velocities m/s.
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
  z: number;
}
export interface FlightState extends OrbitPoint {
  vx: number;
  vz: number;
  thrustX: number;
  thrustZ: number;
  throttle: number;
  fuel: number;
  elapsed: number;
  status: 'flying' | 'landed' | 'crashed' | 'escaped';
}
export type Attitude = 'retrograde' | 'prograde' | 'upright' | 'pitch' | 'guided';
export interface FlightControls {
  attitude: Attitude;
  lever: number;
  pitchDeg?: number;
}
export interface FlightPath {
  points: OrbitPoint[];
  periapsis: OrbitPoint | null;
  apoapsis: OrbitPoint | null;
  impact: OrbitPoint | null;
  periAltitude: number;
  apoAltitude: number | null;
}

export function launch(): FlightState {
  const x = MOON_RADIUS + START_ALTITUDE;
  return {
    x,
    z: 0,
    vx: 0,
    vz: Math.sqrt(LUNAR_MU / x),
    thrustX: 0,
    thrustZ: -1,
    throttle: 0,
    fuel: FUEL_CAPACITY,
    elapsed: 0,
    status: 'flying',
  };
}
export function altitude(s: OrbitPoint) {
  return Math.hypot(s.x, s.z) - MOON_RADIUS;
}
export function velocities(s: FlightState) {
  const r = Math.hypot(s.x, s.z);
  return { radial: (s.x * s.vx + s.z * s.vz) / r, tangent: (s.x * s.vz - s.z * s.vx) / r };
}
export function deltaV(fuel: number) {
  return EXHAUST_SPEED * Math.log1p(fuel / DRY_MASS);
}

function pointEngine(s: FlightState, controls: FlightControls) {
  const r = Math.hypot(s.x, s.z);
  const rx = s.x / r,
    rz = s.z / r;
  let ax = rx,
    az = rz,
    power = controls.lever;
  if (controls.attitude === 'guided') {
    const { radial, tangent } = velocities(s);
    const maxAccel = ENGINE_FORCE / (DRY_MASS + s.fuel);
    // Reserve altitude while arresting orbital velocity. As the horizontal speed falls,
    // descend along a braking curve and ease onto the feet at 0.7 m/s.
    const margin = 0.0059 * tangent * tangent;
    const room = Math.max(0, r - MOON_RADIUS - margin);
    const sink = Math.min(52, Math.max(0.7, Math.sqrt(0.65 * room)));
    const radialDemand = Math.max(
      0,
      Math.min(maxAccel, LUNAR_MU / (r * r) - (tangent * tangent) / r + (-sink - radial) * 0.65)
    );
    const tangentLimit = Math.sqrt(Math.max(0, maxAccel * maxAccel - radialDemand * radialDemand));
    const tangentDemand = Math.max(-tangentLimit, Math.min(tangentLimit, -tangent * 0.7));
    ax = rx * radialDemand - rz * tangentDemand;
    az = rz * radialDemand + rx * tangentDemand;
    power = Math.hypot(ax, az) / maxAccel;
  } else if (controls.attitude === 'pitch') {
    const pitch = ((controls.pitchDeg ?? 0) * Math.PI) / 180;
    ax = rx * Math.cos(pitch) - rz * Math.sin(pitch);
    az = rz * Math.cos(pitch) + rx * Math.sin(pitch);
  } else if (controls.attitude !== 'upright') {
    const sign = controls.attitude === 'prograde' ? 1 : -1;
    ax = sign * s.vx;
    az = sign * s.vz;
  }
  const length = Math.hypot(ax, az);
  s.thrustX = length > 1e-8 ? ax / length : rx;
  s.thrustZ = length > 1e-8 ? az / length : rz;
  s.throttle = s.fuel > 0 ? Math.max(0, Math.min(1, power)) : 0;
}

/** Earliest crossing of the sphere along a short integration step. */
function contactFraction(s: OrbitPoint, dx: number, dz: number) {
  const a = dx * dx + dz * dz;
  const b = s.x * dx + s.z * dz;
  if (!a || b >= 0) return null;
  const c = s.x * s.x + s.z * s.z - MOON_RADIUS ** 2;
  const d = b * b - a * c;
  if (d < 0) return null;
  const t = c / (-b + Math.sqrt(d));
  return t >= 0 && t <= 1 ? t : null;
}

export function advanceFlight(
  s: FlightState,
  controls: FlightControls,
  seconds: number,
  requestedWarp = 1
): void {
  let remaining = seconds;
  while (s.status === 'flying' && remaining > 1e-9) {
    pointEngine(s, controls);
    // Re-evaluate warp at each physics step so a slow render frame cannot skip the approach limit.
    const warp = safeWarp(s, requestedWarp);
    let dt = Math.min(remaining * warp, 0.4);
    if (s.throttle > 0) dt = Math.min(dt, s.fuel / (PROP_FLOW * s.throttle));
    const used = s.throttle * PROP_FLOW * dt;
    const thrust = (s.throttle * ENGINE_FORCE) / (DRY_MASS + s.fuel - used / 2);
    const g0 = -LUNAR_MU / Math.hypot(s.x, s.z) ** 3;
    const ax = g0 * s.x + thrust * s.thrustX,
      az = g0 * s.z + thrust * s.thrustZ;
    const dx = (s.vx + 0.5 * ax * dt) * dt,
      dz = (s.vz + 0.5 * az * dt) * dt;
    const hit = contactFraction(s, dx, dz);
    const fraction = hit ?? 1;
    s.x += dx * fraction;
    s.z += dz * fraction;
    const g1 = -LUNAR_MU / Math.hypot(s.x, s.z) ** 3;
    s.vx += 0.5 * (ax + g1 * s.x + thrust * s.thrustX) * dt * fraction;
    s.vz += 0.5 * (az + g1 * s.z + thrust * s.thrustZ) * dt * fraction;
    s.fuel = Math.max(0, s.fuel - used * fraction);
    if (s.fuel < 1e-7) {
      s.fuel = 0;
      s.throttle = 0;
    }
    s.elapsed += dt * fraction;
    remaining -= dt / warp;
    if (hit !== null) {
      const { radial, tangent } = velocities(s);
      const limits = LANDER_CONFIG.touchdown;
      const upright = (s.thrustX * s.x + s.thrustZ * s.z) / MOON_RADIUS;
      s.status =
        Math.abs(radial) <= limits.goodVSpeed &&
        Math.abs(tangent) <= limits.goodDrift &&
        upright >= Math.cos((limits.goodTiltDeg * Math.PI) / 180)
          ? 'landed'
          : 'crashed';
      s.throttle = 0;
    } else if (
      Math.hypot(s.x, s.z) > MOON_RADIUS * 5 &&
      (s.vx * s.vx + s.vz * s.vz) / 2 >= LUNAR_MU / Math.hypot(s.x, s.z)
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
  const r = Math.hypot(s.x, s.z),
    rx = s.x / r,
    rz = s.z / r;
  const { radial, tangent } = velocities(s);
  const sign = tangent >= 0 ? 1 : -1;
  const momentum = r * Math.abs(tangent);
  const p = (momentum * momentum) / LUNAR_MU;
  // In the current radial / downrange basis, r(theta) = p / (1 + ec*cos + es*sin).
  const ec = p / r - 1,
    es = (-momentum * radial) / LUNAR_MU;
  const ecc = Math.hypot(ec, es);
  const periRadius = p / (1 + ecc);
  const apoRadius = ecc < 1 ? p / (1 - ecc) : null;
  const path: FlightPath = {
    points: [{ x: s.x, z: s.z }],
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
      path.apoapsis = { x: rx * apex, z: rz * apex };
      path.points.push(path.apoapsis);
    }
    if (radial <= 0 || apex !== null) {
      path.impact = { x: rx * MOON_RADIUS, z: rz * MOON_RADIUS };
      path.points.push(path.impact);
    } else path.points.push({ x: rx * MOON_RADIUS * 5, z: rz * MOON_RADIUS * 5 });
    return path;
  }
  const phase = Math.atan2(es, ec);
  const positive = (angle: number) => ((angle % TAU) + TAU) % TAU;
  const point = (theta: number, radius: number) => {
    const c = Math.cos(theta),
      sn = sign * Math.sin(theta);
    return { x: radius * (rx * c - rz * sn), z: radius * (rz * c + rx * sn) };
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
