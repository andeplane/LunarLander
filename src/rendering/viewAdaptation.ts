/**
 * Eye adaptation that follows where the camera looks.
 *
 * The base exposure (exposure.ts) follows the sun's height. On top of that the
 * eye stops down when the Sun (strongly) or the Earth (mildly) is in view, and
 * the star field washes out whenever the eye is light adapted: in daylight
 * with sunlit ground in view, and most of all with the Sun in view. Only a
 * dark-adapted eye (night side, looking away from a bright Earth) sees the
 * full star field.
 *
 * Mirrored in native/Sources/QuietMoonCore/ViewAdaptation.swift; keep the
 * constants in step.
 */

export interface Vec3Like {
  x: number;
  y: number;
  z: number;
}

export interface AdaptationView {
  /** Unit vector the camera looks along. */
  forward: Vec3Like;
  /** Vertical field of view, radians. */
  fovY: number;
  /** Viewport width / height. */
  aspect: number;
  /** Unit vector from the observer towards the Sun (local up is +y). */
  sunDirection: Vec3Like;
  /** 0 when the Sun is below the horizon, 1 when it is fully up. */
  sunHorizonFade: number;
  /** Unit vector from the observer towards the Earth. */
  earthDirection: Vec3Like;
}

/** The three light levels the eye adapts to, each 0...1. */
export interface AdaptationLevels {
  /** The Sun in view: 1 when it sits in the middle of the picture. */
  sun: number;
  /** The Earth in view, weighted by how much of its disc is lit. */
  earth: number;
  /** Sunlit ground around the observer, more of it when looking down. */
  ground: number;
}

export interface AdaptationOutput {
  /** Multiplies the tone mapping exposure (1 = unchanged, below 1 = darker). */
  exposureScale: number;
  /** Multiplies the star map brightness (1 = the full dark-adapted star field). */
  starVisibility: number;
}

/** Stops the exposure drops by with the Sun centred in view. */
export const SUN_STOPS = 1.0;
/** Stops the exposure drops by with a full Earth centred in view. */
export const EARTH_STOPS = 0.4;
/** Star brightness that is left when the eye is fully light adapted. */
export const STAR_FLOOR = 0.06;
/** How fast stars wash out as the adaptation level rises. */
const STAR_WASHOUT = 2.2;
/** Adaptation weight of each light level for the star field. */
const STAR_SUN_WEIGHT = 4.0;
const STAR_EARTH_WEIGHT = 0.35;
/** Seconds to adapt to a brighter view (the eye stops down quickly)... */
export const LIGHT_ADAPT_TIME = 0.3;
/** ...and back to a darker one (opening up again is slower). */
export const DARK_ADAPT_TIME = 1.0;

const NEUTRAL: AdaptationOutput = { exposureScale: 1, starVisibility: 1 };

function clamp01(x: number): number {
  return Math.min(Math.max(x, 0), 1);
}

function smoothstep(edge0: number, edge1: number, x: number): number {
  const t = clamp01((x - edge0) / (edge1 - edge0));
  return t * t * (3 - 2 * t);
}

function dot(a: Vec3Like, b: Vec3Like): number {
  return a.x * b.x + a.y * b.y + a.z * b.z;
}

function angleBetween(a: Vec3Like, b: Vec3Like): number {
  return Math.acos(Math.min(Math.max(dot(a, b), -1), 1));
}

/**
 * How bright the view is right now (before the eye has adapted to it).
 * Every term changes smoothly with the view direction, so sweeping the
 * camera across the Sun never steps the exposure.
 */
export function targetLevels(view: AdaptationView): AdaptationLevels {
  const halfY = view.fovY / 2;
  // Half the diagonal field of view: the Sun in a corner still counts
  const halfDiagonal = Math.atan(Math.tan(halfY) * Math.sqrt(1 + view.aspect * view.aspect));
  const reach = halfDiagonal + 0.15;

  const sunUp = clamp01(view.sunHorizonFade);
  const sunAngle = angleBetween(view.forward, view.sunDirection);
  const sun = sunUp * (1 - smoothstep(0.05, reach, sunAngle));

  // Earth phase: lit fraction of the disc seen from the Moon
  const earthLit = (1 - dot(view.sunDirection, view.earthDirection)) / 2;
  const earthUp = smoothstep(-0.05, 0.05, view.earthDirection.y);
  const earthAngle = angleBetween(view.forward, view.earthDirection);
  const earth = earthUp * (0.2 + 0.8 * earthLit) * (1 - smoothstep(0.03, reach * 0.85, earthAngle));

  // Sunlit ground: the whole landscape glows in daylight (a low sun leaves
  // more of it in shadow), and more of it fills the view when looking down
  const pitch = Math.asin(Math.min(Math.max(view.forward.y, -1), 1));
  const groundInView = smoothstep(-halfY - 0.1, halfY + 0.1, -pitch);
  const daylight = sunUp * (0.35 + 0.65 * smoothstep(0, 0.5, view.sunDirection.y));
  const ground = daylight * (0.5 + 0.5 * groundInView);

  return { sun, earth, ground };
}

/** Exposure and star brightness for (adapted) light levels. */
export function adaptationOutput(levels: AdaptationLevels): AdaptationOutput {
  const stops = SUN_STOPS * levels.sun + EARTH_STOPS * levels.earth;
  const adaptation =
    1.2 * levels.ground + STAR_SUN_WEIGHT * levels.sun + STAR_EARTH_WEIGHT * levels.earth;
  return {
    exposureScale: Math.pow(2, -stops),
    starVisibility: STAR_FLOOR + (1 - STAR_FLOOR) * Math.exp(-STAR_WASHOUT * adaptation),
  };
}

/**
 * Critically damped approach to `target` (smooth start and finish, no
 * overshoot), stable for any time step. Returns [value, velocity].
 */
export function smoothDamp(
  current: number,
  target: number,
  velocity: number,
  smoothTime: number,
  dt: number
): [number, number] {
  if (dt <= 0) return [current, velocity];
  const omega = 2 / Math.max(smoothTime, 1e-4);
  const x = omega * dt;
  const decay = 1 / (1 + x + 0.48 * x * x + 0.235 * x * x * x);
  const change = current - target;
  const temp = (velocity + omega * change) * dt;
  let nextVelocity = (velocity - omega * temp) * decay;
  let next = target + (change + temp) * decay;
  // Never overshoot the target
  if (target - current > 0 === next > target) {
    next = target;
    nextVelocity = 0;
  }
  return [next, nextVelocity];
}

/** Eye adaptation state, eased frame to frame. */
export class ViewAdaptation {
  enabled = true;
  private levels: AdaptationLevels | null = null;
  private readonly velocity: AdaptationLevels = { sun: 0, earth: 0, ground: 0 };
  private output: AdaptationOutput = { ...NEUTRAL };

  /** Current eased levels (null before the first update). */
  getLevels(): Readonly<AdaptationLevels> | null {
    return this.levels;
  }

  getOutput(): Readonly<AdaptationOutput> {
    return this.output;
  }

  /** Jump straight to the view's levels on the next update (after a cut). */
  reset(): void {
    this.levels = null;
  }

  update(view: AdaptationView, dt: number): Readonly<AdaptationOutput> {
    if (!this.enabled) {
      this.levels = null;
      this.output = { ...NEUTRAL };
      return this.output;
    }
    const target = targetLevels(view);
    if (!this.levels) {
      this.levels = target;
      this.velocity.sun = this.velocity.earth = this.velocity.ground = 0;
    } else {
      const step = Math.min(Math.max(dt, 0), 0.25);
      for (const key of ['sun', 'earth', 'ground'] as const) {
        const brighter = target[key] > this.levels[key];
        [this.levels[key], this.velocity[key]] = smoothDamp(
          this.levels[key],
          target[key],
          this.velocity[key],
          brighter ? LIGHT_ADAPT_TIME : DARK_ADAPT_TIME,
          step
        );
      }
    }
    this.output = adaptationOutput(this.levels);
    return this.output;
  }
}
