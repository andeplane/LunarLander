import { describe, expect, it } from 'vitest';
import {
  type AdaptationView,
  adaptationOutput,
  EARTH_STOPS,
  STAR_FLOOR,
  SUN_STOPS,
  smoothDamp,
  targetLevels,
  ViewAdaptation,
} from './viewAdaptation';

function unit(x: number, y: number, z: number) {
  const l = Math.hypot(x, y, z);
  return { x: x / l, y: y / l, z: z / l };
}

const sun = unit(1, 0.45, 0); // ~24° up, to the east
const earth = unit(-1, 0.7, 0.3); // opposite-ish: a nearly full Earth

function view(
  forward: { x: number; y: number; z: number },
  overrides: Partial<AdaptationView> = {}
): AdaptationView {
  return {
    forward,
    fovY: (70 * Math.PI) / 180,
    aspect: 16 / 9,
    sunDirection: sun,
    sunHorizonFade: 1,
    earthDirection: earth,
    ...overrides,
  };
}

describe('targetLevels', () => {
  it('is fully bright with the Sun centred and fades out past the frame edge', () => {
    expect(targetLevels(view(sun)).sun).toBeCloseTo(1, 2);
    const away = unit(-1, 0.1, 0);
    expect(targetLevels(view(away)).sun).toBe(0);
  });

  it('changes smoothly as the view sweeps across the Sun (no steps)', () => {
    let previous = targetLevels(view(unit(Math.cos(-1.5), 0.45, Math.sin(-1.5)))).sun;
    for (let a = -1.5; a <= 1.5; a += 0.01) {
      const current = targetLevels(view(unit(Math.cos(a), 0.45, Math.sin(a)))).sun;
      expect(Math.abs(current - previous)).toBeLessThan(0.05);
      previous = current;
    }
  });

  it('ignores the Sun below the horizon', () => {
    expect(targetLevels(view(sun, { sunHorizonFade: 0 })).sun).toBe(0);
    expect(targetLevels(view(sun, { sunHorizonFade: 0 })).ground).toBe(0);
  });

  it('weights the Earth by its phase and keeps it milder than the Sun', () => {
    const full = targetLevels(view(earth)).earth;
    const crescent = targetLevels(view(sun, { earthDirection: unit(1, 0.5, 0.1) }));
    expect(full).toBeGreaterThan(0.7);
    // A new Earth beside the Sun is mostly dark
    expect(
      targetLevels(view(unit(1, 0.5, 0.1), { earthDirection: unit(1, 0.5, 0.1) })).earth
    ).toBeLessThan(0.3);
    expect(crescent.earth).toBeLessThan(full);
  });

  it('sees more sunlit ground looking down than up', () => {
    const down = targetLevels(view(unit(0, -1, -0.2))).ground;
    const up = targetLevels(view(unit(0, 1, -0.2))).ground;
    expect(down).toBeGreaterThan(up);
    expect(up).toBeGreaterThan(0); // the lit landscape still fills the periphery
  });
});

describe('adaptationOutput', () => {
  it('leaves a dark-adapted view unchanged', () => {
    const out = adaptationOutput({ sun: 0, earth: 0, ground: 0 });
    expect(out.exposureScale).toBe(1);
    expect(out.starVisibility).toBe(1);
  });

  it('stops down by SUN_STOPS for the Sun and EARTH_STOPS for the Earth', () => {
    expect(adaptationOutput({ sun: 1, earth: 0, ground: 0 }).exposureScale).toBeCloseTo(
      2 ** -SUN_STOPS
    );
    expect(adaptationOutput({ sun: 0, earth: 1, ground: 0 }).exposureScale).toBeCloseTo(
      2 ** -EARTH_STOPS
    );
  });

  it('washes the stars out in daylight, most with the Sun in view, never below the floor', () => {
    const night = adaptationOutput({ sun: 0, earth: 0, ground: 0 }).starVisibility;
    const day = adaptationOutput({ sun: 0, earth: 0, ground: 0.9 }).starVisibility;
    const glare = adaptationOutput({ sun: 1, earth: 0, ground: 0.9 }).starVisibility;
    expect(day).toBeLessThan(night * 0.4);
    expect(glare).toBeLessThan(day);
    expect(glare).toBeGreaterThanOrEqual(STAR_FLOOR);
  });
});

describe('smoothDamp', () => {
  it('approaches the target without overshooting, for large and small steps', () => {
    for (const dt of [1 / 120, 1 / 30, 0.25]) {
      let x = 0;
      let v = 0;
      for (let t = 0; t < 5; t += dt) {
        [x, v] = smoothDamp(x, 1, v, 0.3, dt);
        expect(x).toBeLessThanOrEqual(1);
      }
      expect(x).toBeCloseTo(1, 3);
    }
  });
});

describe('ViewAdaptation', () => {
  it('starts adapted to the first view, then eases', () => {
    const adaptation = new ViewAdaptation();
    const first = adaptation.update(view(unit(-1, 0.1, 0)), 1 / 60).exposureScale;
    expect(first).toBeCloseTo(adaptationOutput(targetLevels(view(unit(-1, 0.1, 0)))).exposureScale);
    // Turn to the Sun: darker, but not all at once
    const step = adaptation.update(view(sun), 1 / 60).exposureScale;
    expect(step).toBeLessThan(first);
    expect(step).toBeGreaterThan(0.9 * first);
    for (let i = 0; i < 120; i++) adaptation.update(view(sun), 1 / 60);
    expect(adaptation.getOutput().exposureScale).toBeCloseTo(2 ** -SUN_STOPS, 1);
  });

  it('opens up more slowly than it stops down', () => {
    const toSun = new ViewAdaptation();
    toSun.update(view(unit(-1, 0.1, 0)), 0);
    const fromSun = new ViewAdaptation();
    fromSun.update(view(sun), 0);
    for (let i = 0; i < 18; i++) {
      toSun.update(view(sun), 1 / 60);
      fromSun.update(view(unit(-1, 0.1, 0)), 1 / 60);
    }
    const sunLevelReached = toSun.getLevels()!.sun;
    const sunLevelLeft = 1 - fromSun.getLevels()!.sun;
    expect(sunLevelReached).toBeGreaterThan(sunLevelLeft);
  });

  it('is neutral when switched off', () => {
    const adaptation = new ViewAdaptation();
    adaptation.enabled = false;
    expect(adaptation.update(view(sun), 1 / 60)).toEqual({ exposureScale: 1, starVisibility: 1 });
  });
});
