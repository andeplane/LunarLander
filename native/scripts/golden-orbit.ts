/**
 * Generates golden values for the orbital descent mode from the TypeScript
 * (web) code in src/orbit, which the Swift port (QuietMoonCore/Orbit) must
 * reproduce. geology.ts imports its atlas through Vite, so this runs under
 * vitest rather than tsx. From the repository root:
 *
 *   npx vitest run --config native/scripts/golden-orbit.config.ts
 *
 * Output: native/Tests/QuietMoonCoreTests/Fixtures/orbit-golden.json
 */
import { writeFileSync } from 'node:fs';
import { MathUtils, Matrix4, PerspectiveCamera, Quaternion, Vector3 } from 'three';
import { it } from 'vitest';
import { LANDER_CONFIG } from '../../src/lander/config';
import {
  type Attitude,
  advanceFlight,
  altitude,
  deltaV,
  type FlightControls,
  type FlightPath,
  type FlightState,
  fullThrustAcceleration,
  groundClearance,
  groundFrame,
  killRotation,
  launch,
  MOON_RADIUS,
  type OrbitPoint,
  predictPath,
  safeWarp,
  velocities,
} from '../../src/orbit/flight';
import { terrainHeight } from '../../src/orbit/geology';
import { headingDegrees, instrumentFrame, navigationCues } from '../../src/orbit/Navball';

const xyz = (p: OrbitPoint | null) => (p ? [p.x, p.y, p.z] : null);

function snap(s: FlightState) {
  return {
    p: [s.x, s.y, s.z],
    v: [s.vx, s.vy, s.vz],
    q: [s.orientation.x, s.orientation.y, s.orientation.z, s.orientation.w],
    w: s.angularVelocity.toArray(),
    thrust: [s.thrustX, s.thrustY, s.thrustZ],
    throttle: s.throttle,
    fuel: s.fuel,
    rcsFuel: s.rcsFuel,
    rcsFiring: Array.from(s.rcsFiring),
    arrestingSpin: s.arrestingSpin,
    elapsed: s.elapsed,
    status: s.status,
  };
}

function pathSummary(path: FlightPath) {
  const last = path.points.length - 1;
  const picks = [0, 1, 60, 120, 200, last].filter((i, n, all) => i <= last && all.indexOf(i) === n);
  return {
    count: path.points.length,
    points: picks.map((i) => [i, path.points[i].x, path.points[i].y, path.points[i].z]),
    periapsis: xyz(path.periapsis),
    apoapsis: xyz(path.apoapsis),
    impact: xyz(path.impact),
    periAltitude: path.periAltitude,
    apoAltitude: path.apoAltitude,
  };
}

interface Segment {
  attitude: Attitude;
  hold?: boolean;
  lever?: number;
  pitchInput?: number;
  yawInput?: number;
  rollInput?: number;
  pitchDeg?: number;
  /** advanceFlight(state, controls, dt, warp) is called `steps` times. */
  steps: number;
  dt: number;
  warp?: number;
  /** Call killRotation before the segment. */
  kill?: boolean;
  /** Comparison tolerance class for the Swift test. */
  tol?: 'tight' | 'loose';
}

function fly(name: string, s: FlightState, segments: Segment[]) {
  const start = snap(s);
  const flown = segments.map((segment) => {
    const seg = {
      attitude: segment.attitude,
      hold: segment.hold ?? false,
      lever: segment.lever ?? 0,
      pitchInput: segment.pitchInput ?? 0,
      yawInput: segment.yawInput ?? 0,
      rollInput: segment.rollInput ?? 0,
      pitchDeg: segment.pitchDeg ?? 0,
      steps: segment.steps,
      dt: segment.dt,
      warp: segment.warp ?? 1,
      kill: segment.kill ?? false,
      tol: segment.tol ?? 'tight',
    };
    if (seg.kill) killRotation(s);
    const controls: FlightControls = {
      attitude: seg.attitude,
      lever: seg.lever,
      hold: seg.hold,
      pitchInput: seg.pitchInput,
      yawInput: seg.yawInput,
      rollInput: seg.rollInput,
      pitchDeg: seg.pitchDeg,
    };
    for (let i = 0; i < seg.steps; i++) advanceFlight(s, controls, seg.dt, seg.warp);
    const v = velocities(s);
    return {
      ...seg,
      after: snap(s),
      radial: v.radial,
      tangent: v.tangent,
      clearance: groundClearance(s),
      altitude: altitude(s),
    };
  });
  return { name, start, segments: flown };
}

// --- Camera reference: the camera maths of src/orbit/OrbitView.ts, with three.js doing the work ---
const radians = Math.PI / 180;
const UP = new Vector3(0, 1, 0);

class RigReference {
  flightYaw = 2.26;
  flightPitch = 0.19;
  flightRange = 17;
  mapYaw = 0.34;
  mapPitch = 0.52;
  mapRange = 1;
  readonly frame = new Matrix4();
  readonly radial = new Vector3();
  readonly lastRadial = new Vector3(1, 0, 0);
  readonly localZ = new Vector3(0, 0, 1);
  readonly localX = new Vector3();
  private lastElapsed = -1;

  vesselScale(metres: number, aspect: number) {
    const halfFov = Math.atan(Math.tan(20 * radians) * Math.min(1, aspect));
    return (metres * Math.sin(halfFov * 0.78)) / MOON_RADIUS;
  }
  zoom(pixels: number, mode: 'map' | 'flight', aspect: number) {
    const ratio = Math.exp(MathUtils.clamp(pixels, -500, 500) * (mode === 'map' ? 0.005 : 0.002));
    if (mode === 'map')
      this.mapRange = MathUtils.clamp(this.mapRange * ratio, this.vesselScale(6, aspect), 4);
    else this.flightRange = MathUtils.clamp(this.flightRange * ratio, 6, 240);
  }
  drag(dx: number, dy: number, mode: 'map' | 'flight') {
    if (mode === 'map') {
      this.mapYaw += dx * 0.006;
      this.mapPitch = MathUtils.clamp(this.mapPitch + dy * 0.006, -1.48, 1.48);
    } else {
      this.flightYaw -= dx * 0.008;
      this.flightPitch = MathUtils.clamp(this.flightPitch + dy * 0.006, -0.2, 1.3);
    }
  }
  updateLocalFrame(state: FlightState) {
    if (state.elapsed < this.lastElapsed) {
      this.lastRadial.set(1, 0, 0);
      this.localZ.set(0, 0, 1);
    }
    this.lastElapsed = state.elapsed;
    this.radial.copy(state).normalize();
    const transport = new Quaternion().setFromUnitVectors(this.lastRadial, this.radial);
    this.localZ.applyQuaternion(transport);
    this.localX.crossVectors(this.radial, this.localZ).normalize();
    this.localZ.crossVectors(this.localX, this.radial).normalize();
    this.lastRadial.copy(this.radial);
    this.frame.makeBasis(this.localX, this.radial, this.localZ);
  }
  /** Returns the eye (metres from the Moon's centre), the camera-to-inertial matrix and the fov. */
  view(mode: 'map' | 'flight', state: FlightState, aspect: number) {
    const c = new PerspectiveCamera();
    c.aspect = aspect;
    const centreToEye = new Vector3();
    const world = new Matrix4();
    if (mode === 'flight') {
      c.fov = 46;
      const range = this.flightRange * Math.max(1, 0.9 / c.aspect);
      c.position.set(
        Math.sin(this.flightYaw) * Math.cos(this.flightPitch) * range,
        LANDER_CONFIG.gearHeight + 2 + Math.sin(this.flightPitch) * range,
        Math.cos(this.flightYaw) * Math.cos(this.flightPitch) * range
      );
      centreToEye.copy(c.position).applyMatrix4(this.frame).add(state);
      const lift = Math.max(0, 0.85 - groundClearance(centreToEye));
      c.position.y += lift;
      centreToEye.addScaledVector(this.radial, lift);
      c.up.copy(UP);
      c.lookAt(0, LANDER_CONFIG.gearHeight + 0.8, 0);
      c.updateMatrixWorld();
      world.multiplyMatrices(this.frame, c.matrixWorld);
    } else {
      c.fov = 40;
      const halfAngle = Math.atan(Math.tan((c.fov * radians) / 2) * Math.min(1, c.aspect));
      const distance = Math.max(6 / MOON_RADIUS, this.mapRange / Math.sin(halfAngle * 0.78));
      const follow = 1 - MathUtils.smoothstep(distance, 1.45, 3.35);
      const cosPitch = Math.cos(this.mapPitch);
      const mapDirection = new Vector3(
        Math.cos(this.mapYaw) * cosPitch,
        Math.sin(this.mapPitch),
        Math.sin(this.mapYaw) * cosPitch
      );
      const mapSwing = new Quaternion().setFromRotationMatrix(this.frame);
      const mapRotation = new Quaternion().identity().slerp(mapSwing, follow);
      mapDirection.applyQuaternion(mapRotation);
      const mapFocus = new Vector3().copy(state).multiplyScalar(follow / MOON_RADIUS);
      if (follow === 1)
        mapFocus.addScaledVector(this.radial, (LANDER_CONFIG.gearHeight + 0.8) / MOON_RADIUS);
      c.position.copy(mapFocus).addScaledVector(mapDirection, distance);
      centreToEye.copy(c.position).multiplyScalar(MOON_RADIUS);
      const clearance = groundClearance(centreToEye);
      if (clearance < 0.85) {
        centreToEye.setLength(centreToEye.length() + 0.85 - clearance);
        c.position.copy(centreToEye).divideScalar(MOON_RADIUS);
      }
      c.up.copy(UP).applyQuaternion(mapRotation);
      c.lookAt(mapFocus);
      c.updateMatrixWorld();
      world.copy(c.matrixWorld);
    }
    const x = new Vector3(),
      y = new Vector3(),
      z = new Vector3();
    world.extractBasis(x, y, z);
    return { eye: centreToEye, x, y, z, fov: c.fov * radians };
  }
}

function projectReference(view: ReturnType<RigReference['view']>, aspect: number, point: Vector3) {
  const rel = point.clone().sub(view.eye);
  const depth = -rel.dot(view.z);
  let ndc: number[] | null = null;
  if (depth > 0) {
    const c = new PerspectiveCamera((view.fov / radians) as number, aspect, 0.08, 1e9);
    c.quaternion.setFromRotationMatrix(new Matrix4().makeBasis(view.x, view.y, view.z));
    c.updateMatrixWorld();
    // Camera-relative so the projection keeps full precision at lunar distances.
    const p = rel.clone().project(c);
    ndc = [p.x, p.y];
  }
  // OrbitView.placeLabel: dim markers whose sightline goes through the solid Moon (lunar radii).
  const camera = view.eye.clone().divideScalar(MOON_RADIUS);
  const eyeRay = point.clone().divideScalar(MOON_RADIUS).sub(camera);
  const closest = MathUtils.clamp(-camera.dot(eyeRay) / eyeRay.lengthSq(), 0, 1);
  const occulted = camera.clone().addScaledVector(eyeRay, closest).lengthSq() < 0.99998;
  return { point: point.toArray(), ndc, occulted };
}

function lcg(seed: number) {
  let state = seed >>> 0;
  return () => {
    state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
    return state / 4294967296;
  };
}

function generate() {
  const out: Record<string, unknown> = {};

  // --- Geology ---
  const directions: number[][] = [
    [1, 0, 0],
    [-1, 0, 0],
    [0, 1, 0],
    [0, -1, 0],
    [0, 0, 1],
    [0, 0, -1],
    [1, 1, 0],
    [1, 0, 1],
    [0, 1, 1],
    [-1, 1, 0],
    [1, 0, -1],
    [0, -1, -1],
    [1, 1, 1],
    [-1, -1, -1],
    [1, -1, 1],
    [-1, 1, -1],
    [1, 1e-7, 0],
    [1, 0, 3e-6],
    [0.2, -0.9, 0.1],
    [-0.001, 0.002, 1],
  ];
  const random = lcg(20261209);
  while (directions.length < 44)
    directions.push([random() * 2 - 1, random() * 2 - 1, random() * 2 - 1]);
  out.geology = directions.map(([x, y, z]) => {
    const n = new Vector3(x, y, z).normalize();
    return [n.x, n.y, n.z, terrainHeight(n.x, n.y, n.z)];
  });

  // --- Launch and derived quantities ---
  out.launch = [0, 30, -75].map((inclination) => {
    const s = launch(inclination);
    const v = velocities(s);
    const frame = groundFrame(s);
    return {
      inclination,
      state: snap(s),
      radial: v.radial,
      tangent: v.tangent,
      altitude: altitude(s),
      clearance: groundClearance(s),
      deltaV: deltaV(s.fuel, s.rcsFuel),
      deltaVDefault: deltaV(s.fuel),
      fullThrust: fullThrustAcceleration(s),
      groundFrame: {
        radial: frame.radial.toArray(),
        downrange: frame.downrange.toArray(),
        normal: frame.normal.toArray(),
      },
    };
  });

  // --- Scripted flights ---
  const frame = 1 / 60;
  const flights = [];
  const manual = launch();
  flights.push(
    fly('manual', manual, [
      { attitude: 'inertial', hold: true, pitchInput: 1, steps: 60, dt: frame },
      { attitude: 'inertial', hold: true, steps: 60, dt: frame },
      { attitude: 'inertial', hold: false, yawInput: 1, rollInput: -1, steps: 30, dt: frame },
      { attitude: 'inertial', hold: false, steps: 30, dt: frame },
      { attitude: 'inertial', hold: false, kill: true, steps: 240, dt: frame },
      { attitude: 'inertial', hold: true, lever: 1, pitchInput: -1, steps: 120, dt: frame },
      { attitude: 'inertial', hold: true, lever: 0.35, yawInput: -1, steps: 300, dt: frame },
      { attitude: 'inertial', hold: true, steps: 600, dt: frame, warp: 16 },
    ])
  );
  const manualState = snap(manual);

  const retro = launch();
  const retroFlight = fly('retrograde burn', retro, [
    { attitude: 'retrograde', lever: 1, steps: 1, dt: 15 },
  ]);
  const retroState = snap(retro);
  const retroPath = pathSummary(predictPath(retro));
  flights.push(retroFlight);
  flights.push(
    fly('coast to impact', retro, [{ attitude: 'upright', steps: 1, dt: 8000, tol: 'loose' }])
  );
  const impactState = snap(retro);

  const guided = launch();
  flights.push(
    fly('guided descent', guided, [
      { attitude: 'guided', steps: 100, dt: 1 },
      { attitude: 'guided', steps: 200, dt: 1, tol: 'loose' },
      { attitude: 'guided', steps: 2700, dt: 1, tol: 'loose' },
    ])
  );
  const landedState = snap(guided);

  const plane = launch();
  const planeFlight = fly('plane change', plane, [
    { attitude: 'inertial', yawInput: 1, steps: 1, dt: 1.2 },
    { attitude: 'inertial', kill: true, lever: 1, steps: 1, dt: 15 },
  ]);
  flights.push(planeFlight);
  const planeState = snap(plane);
  const planePath = pathSummary(predictPath(plane));
  flights.push(
    fly('plane change, guided landing', plane, [
      { attitude: 'guided', steps: 3000, dt: 1, tol: 'loose' },
    ])
  );

  flights.push(
    fly('inclined prograde coast at warp', launch(30), [
      { attitude: 'prograde', steps: 30, dt: 1, warp: 256, tol: 'loose' },
    ])
  );

  const low = launch();
  low.x = 0;
  low.z = MOON_RADIUS + terrainHeight(0, 0, 1) + 500;
  low.vx = -20;
  low.vy = 0;
  low.vz = -3;
  low.orientation.setFromUnitVectors(new Vector3(0, 1, 0), new Vector3(0, 0, 1));
  low.thrustX = 0;
  low.thrustY = 0;
  low.thrustZ = 1;
  flights.push(
    fly('pitch hold near the ground', low, [
      { attitude: 'pitch', pitchDeg: -35, lever: 1, steps: 1, dt: 3 },
      { attitude: 'upright', lever: 0.2, steps: 1200, dt: frame },
    ])
  );
  const lowState = snap(low);

  const drift = launch();
  drift.x = MOON_RADIUS + terrainHeight(1, 0, 0) + 0.6;
  drift.vx = -1;
  drift.vy = 12;
  drift.vz = 0;
  drift.orientation.setFromUnitVectors(new Vector3(0, 1, 0), new Vector3(1, 0, 0));
  drift.thrustX = 1;
  drift.thrustY = 0;
  drift.thrustZ = 0;
  flights.push(fly('drifting touchdown', drift, [{ attitude: 'inertial', steps: 1, dt: 2 }]));

  const soft = launch();
  soft.x = MOON_RADIUS + terrainHeight(1, 0, 0) + 0.6;
  soft.vx = -1;
  soft.vy = 0.3;
  soft.vz = 0;
  soft.orientation.setFromUnitVectors(new Vector3(0, 1, 0), new Vector3(1, 0, 0));
  soft.thrustX = 1;
  soft.thrustY = 0;
  soft.thrustZ = 0;
  flights.push(
    fly('soft touchdown', soft, [{ attitude: 'inertial', hold: true, steps: 1, dt: 2 }])
  );

  const outbound = launch();
  outbound.vz *= 1.5;
  const escapeState = snap(outbound);
  const escapePath = pathSummary(predictPath(outbound));
  flights.push(
    fly('escape', outbound, [{ attitude: 'upright', steps: 40, dt: 1, warp: 256, tol: 'loose' }])
  );

  const empty = launch();
  empty.fuel = 3;
  empty.rcsFuel = 0.02;
  flights.push(
    fly('tanks run dry', empty, [
      {
        attitude: 'inertial',
        hold: false,
        lever: 1,
        pitchInput: 1,
        rollInput: 1,
        steps: 180,
        dt: frame,
      },
      { attitude: 'inertial', hold: true, lever: 1, steps: 60, dt: frame },
    ])
  );
  out.flights = flights;

  // --- Trajectory prediction ---
  const rising = launch();
  rising.vy = 0;
  rising.vz = 0;
  rising.vx = 50;
  const falling = launch();
  falling.vy = 0;
  falling.vz = 0;
  falling.vx = -100;
  const fleeing = launch();
  fleeing.vy = 0;
  fleeing.vz = 0;
  fleeing.vx = 3000;
  const steep = launch();
  steep.vz *= 0.2;
  steep.vx = -300;
  out.paths = [
    { name: 'parking orbit', state: snap(launch()), path: pathSummary(predictPath(launch())) },
    { name: 'inclined orbit', state: snap(launch(30)), path: pathSummary(predictPath(launch(30))) },
    { name: 'after retrograde burn', state: retroState, path: retroPath },
    { name: 'after plane change', state: planeState, path: planePath },
    { name: 'after manual flight', state: manualState, path: pathSummary(predictPath(manual)) },
    { name: 'hyperbolic', state: escapeState, path: escapePath },
    { name: 'vertical climb', state: snap(rising), path: pathSummary(predictPath(rising)) },
    { name: 'vertical fall', state: snap(falling), path: pathSummary(predictPath(falling)) },
    { name: 'vertical escape', state: snap(fleeing), path: pathSummary(predictPath(fleeing)) },
    { name: 'steep descent', state: snap(steep), path: pathSummary(predictPath(steep)) },
    { name: 'landed', state: landedState, path: pathSummary(predictPath(guided)) },
  ];

  // --- Warp limits ---
  const warpCases = [];
  const d = new Vector3(1, 0.3, -0.2).normalize();
  const ground = terrainHeight(d.x, d.y, d.z);
  for (const h of [10, 60, 200, 500, 1500, 3000, 6000, 8000, 12000, 20000]) {
    const s = launch();
    const r = MOON_RADIUS + ground + h;
    s.x = d.x * r;
    s.y = d.y * r;
    s.z = d.z * r;
    for (const requested of [1, 4, 64, 256, 1000])
      warpCases.push({ p: [s.x, s.y, s.z], requested, warp: safeWarp(s, requested) });
  }
  out.warp = warpCases;

  // --- Navball ---
  const pole = launch();
  pole.x = 0;
  pole.y = MOON_RADIUS + 1000;
  pole.z = 0;
  pole.vx = pole.vy = pole.vz = 0;
  const vertical = launch();
  vertical.x = MOON_RADIUS + 500;
  vertical.vx = -20;
  vertical.vy = 0;
  vertical.vz = 0;
  vertical.orientation.setFromUnitVectors(new Vector3(0, 1, 0), new Vector3(1, 0, 0));
  const tumbling = launch(30);
  tumbling.orientation.set(0.3, -0.5, 0.2, 0.7).normalize();
  const navStates = [
    snap(launch()),
    manualState,
    retroState,
    impactState,
    landedState,
    lowState,
    snap(pole),
    snap(vertical),
    snap(tumbling),
  ];
  out.navball = navStates.map((state) => {
    const s = {
      x: state.p[0],
      y: state.p[1],
      z: state.p[2],
      vx: state.v[0],
      vy: state.v[1],
      vz: state.v[2],
      orientation: new Quaternion(state.q[0], state.q[1], state.q[2], state.q[3]),
    };
    const f = instrumentFrame(s);
    const cues = navigationCues(f);
    return {
      state,
      up: f.up.toArray(),
      east: f.east.toArray(),
      north: f.north.toArray(),
      prograde: f.prograde ? f.prograde.toArray() : null,
      heading: headingDegrees(f),
      groups: cues.groups.map((group) =>
        group.map((m) => ({ name: m.name, x: m.x, y: m.y, aft: m.aft, arrow: m.arrow }))
      ),
      captions: cues.captions.map((c) => ({ text: c.text, x: c.x, y: c.y, half: c.half })),
    };
  });

  // --- Cameras ---
  const cameraCases = [];
  const track: FlightState[] = [];
  {
    const s = launch(20);
    track.push(structuredCloneState(s));
    for (let i = 0; i < 6; i++) {
      advanceFlight(s, { attitude: 'prograde', lever: 0 }, 1, 256);
      track.push(structuredCloneState(s));
    }
  }
  const landedFlight = guided;
  const setups: {
    name: string;
    states: FlightState[];
    mode: 'map' | 'flight';
    aspect: number;
    tweak?: (rig: RigReference, aspect: number) => void;
  }[] = [
    { name: 'flight, opening view', states: [launch()], mode: 'flight', aspect: 1.6 },
    { name: 'map, opening view', states: [launch()], mode: 'map', aspect: 1.6 },
    { name: 'flight after travelling', states: track, mode: 'flight', aspect: 16 / 9 },
    { name: 'map after travelling', states: track, mode: 'map', aspect: 16 / 9 },
    {
      name: 'flight, portrait, dragged and zoomed',
      states: track,
      mode: 'flight',
      aspect: 0.6,
      tweak: (rig, aspect) => {
        rig.drag(140, -60, 'flight');
        rig.zoom(300, 'flight', aspect);
      },
    },
    {
      name: 'map, half way to the vessel',
      states: track,
      mode: 'map',
      aspect: 1.6,
      tweak: (rig, aspect) => {
        rig.drag(-220, 90, 'map');
        rig.zoom(-140, 'map', aspect);
      },
    },
    {
      name: 'map, focused on the vessel',
      states: track,
      mode: 'map',
      aspect: 1.6,
      tweak: (rig, aspect) => {
        rig.mapRange = rig.vesselScale(13, aspect);
      },
    },
    {
      name: 'map, far out',
      states: track,
      mode: 'map',
      aspect: 2.2,
      tweak: (rig, aspect) => {
        rig.zoom(500, 'map', aspect);
      },
    },
    {
      name: 'flight, landed, camera pushed toward the ground',
      states: [landedFlight],
      mode: 'flight',
      aspect: 1.6,
      tweak: (rig) => {
        rig.drag(0, -1000, 'flight');
        rig.flightRange = 240;
      },
    },
    {
      name: 'map, landed, closest zoom',
      states: [landedFlight],
      mode: 'map',
      aspect: 1.6,
      tweak: (rig, aspect) => {
        rig.drag(0, -1000, 'map');
        rig.zoom(-500, 'map', aspect);
        rig.zoom(-500, 'map', aspect);
        rig.zoom(-500, 'map', aspect);
        rig.zoom(-500, 'map', aspect);
      },
    },
  ];
  for (const setup of setups) {
    const rig = new RigReference();
    for (const s of setup.states) rig.updateLocalFrame(s);
    const actions: (string | number)[][] = [];
    if (setup.tweak) {
      // Record the pointer actions so the Swift test replays them on its own rig.
      const recorder = new Proxy(rig, {
        get(target, key, receiver) {
          if (key === 'drag' || key === 'zoom')
            return (...args: (string | number)[]) => {
              actions.push([key, ...args]);
              return (target[key] as (...a: (string | number)[]) => void)(...args);
            };
          return Reflect.get(target, key, receiver);
        },
        set(target, key, value) {
          if (key === 'mapRange' || key === 'flightRange') actions.push([key, value]);
          return Reflect.set(target, key, value);
        },
      });
      setup.tweak(recorder, setup.aspect);
    }
    const state = setup.states[setup.states.length - 1];
    const view = rig.view(setup.mode, state, setup.aspect);
    const path = predictPath(state);
    const targets = [
      new Vector3().copy(state),
      new Vector3(0, 0, 0),
      new Vector3().copy(state).multiplyScalar(-1),
      new Vector3(0, MOON_RADIUS + 20000, 0),
      ...(path.periapsis ? [new Vector3().copy(path.periapsis)] : []),
      ...(path.apoapsis ? [new Vector3().copy(path.apoapsis)] : []),
      view.eye.clone().addScaledVector(view.z, -1000).addScaledVector(view.x, 200),
      view.eye.clone().addScaledVector(view.z, 500),
    ];
    cameraCases.push({
      name: setup.name,
      mode: setup.mode,
      aspect: setup.aspect,
      track: setup.states.map(snap),
      actions,
      rig: {
        flightYaw: rig.flightYaw,
        flightPitch: rig.flightPitch,
        flightRange: rig.flightRange,
        mapYaw: rig.mapYaw,
        mapPitch: rig.mapPitch,
        mapRange: rig.mapRange,
      },
      radial: rig.radial.toArray(),
      localX: rig.localX.toArray(),
      localZ: rig.localZ.toArray(),
      eye: view.eye.toArray(),
      x: view.x.toArray(),
      y: view.y.toArray(),
      z: view.z.toArray(),
      fov: view.fov,
      eyeClearance: groundClearance(view.eye),
      projections: targets.map((point) => projectReference(view, setup.aspect, point)),
    });
  }
  out.cameras = cameraCases;

  return out;
}

function structuredCloneState(s: FlightState): FlightState {
  return {
    ...s,
    orientation: s.orientation.clone(),
    angularVelocity: s.angularVelocity.clone(),
    rcsFiring: s.rcsFiring.slice(),
  };
}

it('writes the orbit golden fixture', () => {
  const out = generate();
  const url = new URL('../Tests/QuietMoonCoreTests/Fixtures/orbit-golden.json', import.meta.url);
  writeFileSync(url, JSON.stringify(out));
  console.log(`wrote ${url.pathname}`);
});
