import { Matrix4, Quaternion, Vector3 } from 'three';
import { LANDER_CONFIG } from '../lander/config';
import { rotateCraft, updateThrustAxis } from './attitude';
import { TERRAIN_MAX_HEIGHT, terrainHeight } from './geology';
import {
  altitude,
  CHART_RADIUS,
  groundFrame,
  LUNAR_MU,
  MIN_DIRECTION_SQUARED,
  MOON_RADIUS,
  newFrame,
  velocities,
} from './orbitalFrame';
import { RCS_CAPACITY, RCS_NOZZLES } from './RCS';
import { contactFraction } from './terrainContact';

export { killRotation } from './attitude';
export { altitude, groundFrame, LUNAR_MU, MOON_RADIUS, velocities } from './orbitalFrame';
export { predictPath } from './predictPath';

export const START_ALTITUDE = 18_000;
export const FUEL_CAPACITY = 8_300;
const DRY_MASS = 6_200;
const ENGINE_FORCE = 45_000;
const EXHAUST_SPEED = 311 * 9.80665;
const PROP_FLOW = ENGINE_FORCE / EXHAUST_SPEED;
const DEGREES_PER_HALF_TURN = 180;
const MAX_STEP_SECONDS = 0.1;
const MIN_REMAINING_SECONDS = 1e-9;
const EMPTY_FUEL_KG = 1e-7;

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
  const angle = (inclinationDegrees * Math.PI) / DEGREES_PER_HALF_TURN;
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

/** Radial clearance of the landing feet above the same relief used by the surface mesh. */
export function groundClearance(s: OrbitPoint) {
  const r = Math.hypot(s.x, s.y, s.z);
  return r - MOON_RADIUS - terrainHeight(s.x / r, s.y / r, s.z / r);
}

export function deltaV(fuel: number, rcsFuel = RCS_CAPACITY) {
  return EXHAUST_SPEED * Math.log1p(fuel / (DRY_MASS + rcsFuel));
}

export function fullThrustAcceleration(s: FlightState) {
  return ENGINE_FORCE / (DRY_MASS + s.fuel + s.rcsFuel);
}

const steeringFrame = newFrame();
const target = new Vector3();

// Descent guidance gains in the local radial and downrange frame.
const BRAKING_HEIGHT_PER_SPEED_SQUARED = 0.0059;
const MAX_SINK_SPEED = 52;
const FINAL_SINK_SPEED = 0.7;
const SINK_SPEED_SQUARED_PER_METRE = 0.65;
const VERTICAL_GAIN = 0.65;
const LATERAL_GAIN = 0.7;
const MIN_ALIGNMENT = 0.9;
const ALIGNMENT_RAMP = 0.09;

function guideDescent(s: FlightState, downrange: Vector3) {
  const r = Math.hypot(s.x, s.y, s.z);
  const { radial, tangent } = velocities(s);
  const maxAccel = fullThrustAcceleration(s);
  // Reserve altitude while arresting orbital velocity. The horizontal demand
  // points opposite the full tangent velocity, including any crossrange drift.
  const room = Math.max(
    0,
    groundClearance(s) - BRAKING_HEIGHT_PER_SPEED_SQUARED * tangent * tangent
  );
  const sink = Math.min(
    MAX_SINK_SPEED,
    Math.max(FINAL_SINK_SPEED, Math.sqrt(SINK_SPEED_SQUARED_PER_METRE * room))
  );
  const lift = Math.max(
    0,
    Math.min(
      maxAccel,
      LUNAR_MU / (r * r) - (tangent * tangent) / r + (-sink - radial) * VERTICAL_GAIN
    )
  );
  const lateral = -Math.min(
    Math.sqrt(Math.max(0, maxAccel * maxAccel - lift * lift)),
    tangent * LATERAL_GAIN
  );
  target.multiplyScalar(lift).addScaledVector(downrange, lateral);
  return target.length() / maxAccel;
}

function pointEngine(s: FlightState, controls: FlightControls, dt: number) {
  const { radial: up, downrange } = groundFrame(s, steeringFrame);
  target.copy(up);
  let guidedPower: number | undefined;
  switch (controls.attitude) {
    case 'guided':
      guidedPower = guideDescent(s, downrange);
      break;
    case 'pitch': {
      const pitch = ((controls.pitchDeg ?? 0) * Math.PI) / DEGREES_PER_HALF_TURN;
      target.multiplyScalar(Math.cos(pitch)).addScaledVector(downrange, Math.sin(pitch));
      break;
    }
    case 'prograde':
      target.set(s.vx, s.vy, s.vz);
      break;
    case 'retrograde':
      target.set(s.vx, s.vy, s.vz).negate();
      break;
    case 'inertial':
    case 'upright':
      break;
  }
  if (target.lengthSq() < MIN_DIRECTION_SQUARED) target.copy(up);
  target.normalize();
  const alignment = rotateCraft(s, controls, target, dt);
  const power =
    guidedPower === undefined
      ? controls.lever
      : guidedPower * Math.max(0, Math.min(1, (alignment - MIN_ALIGNMENT) / ALIGNMENT_RAMP));
  s.throttle = s.fuel > 0 ? Math.max(0, Math.min(1, power)) : 0;
}

const previousOrientation = new Quaternion();
const previousRates = new Vector3();
const displacement = new Vector3();

function gravityFactor(s: OrbitPoint) {
  const r = Math.hypot(s.x, s.y, s.z);
  return -LUNAR_MU / r ** 3;
}

// Velocity Verlet step, truncated when the feet meet terrain.
function translate(s: FlightState, step: { dt: number; thrust: number }) {
  const { dt, thrust } = step;
  const g0 = gravityFactor(s);
  const ax = g0 * s.x + thrust * s.thrustX,
    ay = g0 * s.y + thrust * s.thrustY,
    az = g0 * s.z + thrust * s.thrustZ;
  const dx = (s.vx + (ax / 2) * dt) * dt,
    dy = (s.vy + (ay / 2) * dt) * dt,
    dz = (s.vz + (az / 2) * dt) * dt;
  const hit = contactFraction(s, displacement.set(dx, dy, dz));
  const fraction = hit ?? 1;
  s.x += dx * fraction;
  s.y += dy * fraction;
  s.z += dz * fraction;
  const g1 = gravityFactor(s);
  s.vx += ((ax + g1 * s.x + thrust * s.thrustX) / 2) * dt * fraction;
  s.vy += ((ay + g1 * s.y + thrust * s.thrustY) / 2) * dt * fraction;
  s.vz += ((az + g1 * s.z + thrust * s.thrustZ) / 2) * dt * fraction;
  return hit;
}

function finishTouchdown(s: FlightState, contact: { previousRcsFuel: number; fraction: number }) {
  const { previousRcsFuel, fraction } = contact;
  // Stop the attitude integrator at contact too; the remaining part of the
  // last step must not tip a marginally upright touchdown past its limit.
  s.rcsFuel = previousRcsFuel + (s.rcsFuel - previousRcsFuel) * fraction;
  s.orientation.copy(previousOrientation.slerp(s.orientation, fraction));
  s.angularVelocity.copy(previousRates.lerp(s.angularVelocity, fraction));
  updateThrustAxis(s);
  const { radial, tangent } = velocities(s);
  const limits = LANDER_CONFIG.touchdown;
  const upright = (s.thrustX * s.x + s.thrustY * s.y + s.thrustZ * s.z) / Math.hypot(s.x, s.y, s.z);
  s.status =
    Math.abs(radial) <= limits.goodVSpeed &&
    Math.abs(tangent) <= limits.goodDrift &&
    upright >= Math.cos((limits.goodTiltDeg * Math.PI) / DEGREES_PER_HALF_TURN)
      ? 'landed'
      : 'crashed';
}

function escaped(s: FlightState) {
  const r = Math.hypot(s.x, s.y, s.z);
  return r > CHART_RADIUS && (s.vx * s.vx + s.vy * s.vy + s.vz * s.vz) / 2 >= LUNAR_MU / r;
}

function advanceStep(s: FlightState, controls: FlightControls, dt: number) {
  const previousRcsFuel = s.rcsFuel;
  previousOrientation.copy(s.orientation);
  previousRates.copy(s.angularVelocity);
  pointEngine(s, controls, dt);
  const used = Math.min(s.fuel, s.throttle * PROP_FLOW * dt);
  const meanMass = DRY_MASS + s.fuel - used / 2 + (previousRcsFuel + s.rcsFuel) / 2;
  const thrust = (used * EXHAUST_SPEED) / (dt * meanMass);
  const hit = translate(s, { dt, thrust });
  const fraction = hit ?? 1;
  s.fuel = Math.max(0, s.fuel - used * fraction);
  if (s.fuel < EMPTY_FUEL_KG) {
    s.fuel = 0;
    s.throttle = 0;
  }
  s.elapsed += dt * fraction;
  if (hit !== null) finishTouchdown(s, { previousRcsFuel, fraction });
  else if (escaped(s)) s.status = 'escaped';
  else return;

  s.throttle = 0;
  s.rcsFiring.fill(0);
  s.arrestingSpin = false;
}

export function advanceFlight(
  s: FlightState,
  controls: FlightControls,
  seconds: number,
  requestedWarp = 1
): void {
  let remaining = seconds;
  while (s.status === 'flying' && remaining > MIN_REMAINING_SECONDS) {
    // Re-evaluate warp at each physics step so a slow render frame cannot skip the approach limit.
    const warp = safeWarp(s, requestedWarp);
    const dt = Math.min(remaining * warp, MAX_STEP_SECONDS);
    advanceStep(s, controls, dt);
    remaining -= dt / warp;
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
