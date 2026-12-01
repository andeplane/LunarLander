import {
  type Attitude,
  advanceFlight,
  altitude,
  deltaV,
  type FlightControls,
  FUEL_CAPACITY,
  launch,
  groundFrame,
  killRotation,
  predictPath,
  safeWarp,
  velocities,
} from './flight';
import { Navball } from './Navball';
import { RotationControls } from './RotationControls';
import { OrbitView } from './OrbitView';
import './orbit.css';
import { revealScene } from '../ui/sceneTransition';

function byId<T extends HTMLElement = HTMLElement>(id: string): T {
  const el = document.getElementById(id);
  if (!el) throw new Error(`Missing orbital flight control: ${id}`);
  return el as T;
}

let state = launch();
let controls: FlightControls = { attitude: 'retrograde', lever: 0 };
let camera: 'map' | 'flight' = 'map';
let paused = false;
let path = predictPath(state);
let warp = 32;
let redrawIn = 0;
let lastTime: number | null = null;
const canvas = byId<HTMLCanvasElement>('orbit-canvas');
const lever = byId<HTMLInputElement>('lever');
const pitch = byId<HTMLInputElement>('pitch');
const pitchValue = byId('pitch-value');
const warpSelect = byId<HTMLSelectElement>('warp');
const attitudeButtons = document.querySelectorAll<HTMLButtonElement>('[data-attitude]');
const viewButtons = document.querySelectorAll<HTMLButtonElement>('[data-view]');
const instruments = Object.fromEntries(
  [
    'time',
    'height',
    'speed',
    'vertical',
    'horizontal',
    'ap',
    'pe',
    'fuel-value',
    'power',
    'phase',
    'guidance',
    'warp-limit',
  ].map((id) => [id, byId(id)])
);
const fuel = byId<HTMLMeterElement>('fuel');
const overlay = byId('overlay');
const view = new OrbitView(canvas);
const navball = new Navball(byId<HTMLCanvasElement>('navball'));
const surfaceSpeed = byId('surface-speed');
const spinRate = byId('spin-rate');
const steeringMode = byId('steering-mode');
const stopSpin = byId<HTMLButtonElement>('stop-spin');
const modeNames: Record<Attitude, string> = {
  inertial: 'Free rotation',
  prograde: 'Prograde hold',
  retrograde: 'Retrograde hold',
  upright: 'Upright hold',
  pitch: 'Pitch hold',
  guided: 'Landing assist',
};
const rotation = new RotationControls(engageManualControl);

function engageManualControl() {
  if (paused || state.status !== 'flying') return false;
  if (controls.attitude !== 'inertial') chooseAttitude('inertial');
  // The default orbital warp would turn a short thruster tap into several revolutions.
  warp = 1;
  warpSelect.value = '1';
  return true;
}

function arrestSpin() {
  if (!engageManualControl()) return;
  rotation.clear();
  killRotation(state);
  redrawIn = 0;
}

function chooseView(next: typeof camera) {
  if (camera !== next) revealScene(canvas);
  camera = next;
  for (const button of viewButtons)
    button.setAttribute('aria-pressed', String(button.dataset.view === next));
  byId('legend').hidden = next !== 'map';
}
function chooseAttitude(next: Attitude) {
  if (state.status !== 'flying' || paused) return;
  if (controls.attitude === 'guided' && next !== 'guided') controls.lever = state.throttle;
  rotation.clear();
  controls.attitude = next;
  steeringMode.textContent = modeNames[next];
  for (const button of attitudeButtons)
    button.setAttribute('aria-pressed', String(button.dataset.attitude === next));
  redrawIn = 0;
}
function setPitch(value: number) {
  if (paused || state.status !== 'flying') return;
  chooseAttitude('pitch');
  controls.pitchDeg = Math.min(180, Math.max(-180, value));
}
function actualPitch() {
  const { radial, downrange } = groundFrame(state);
  const along =
    downrange.x * state.thrustX + downrange.y * state.thrustY + downrange.z * state.thrustZ;
  const up = radial.x * state.thrustX + radial.y * state.thrustY + radial.z * state.thrustZ;
  return (Math.atan2(along, up) * 180) / Math.PI;
}
function setThrottle(value: number) {
  if (state.status !== 'flying' || paused) return;
  if (controls.attitude === 'guided') chooseAttitude('upright');
  controls.lever = Math.min(1, Math.max(0, value));
  redrawIn = 0;
}
function updateOverlay() {
  const flying = state.status === 'flying';
  overlay.hidden = flying && !paused;
  byId('resume').hidden = !flying;
  byId('pause').textContent = paused ? 'Resume' : 'Pause';
  byId<HTMLButtonElement>('pause').disabled = !flying;
  for (const el of [
    lever,
    pitch,
    warpSelect,
    ...attitudeButtons,
    ...rotation.buttons,
    stopSpin,
    byId<HTMLButtonElement>('cut'),
    byId<HTMLButtonElement>('full'),
  ])
    el.disabled = !flying || paused;
  if (overlay.hidden) return;
  const speed = velocities(state);
  const arrived = state.status === 'landed';
  byId('overlay-title').textContent = flying
    ? 'Flight paused'
    : arrived
      ? 'Touchdown confirmed'
      : state.status === 'crashed'
        ? 'Lunar impact'
        : 'Escaped lunar orbit';
  byId('overlay-body').textContent = flying
    ? 'Resume the current trajectory or start again in the 18 km parking orbit.'
    : state.status === 'escaped'
      ? 'The module is on an outbound escape trajectory.'
      : `${Math.abs(speed.radial).toFixed(1)} m/s vertical · ${Math.abs(speed.tangent).toFixed(1)} m/s horizontal · ${Math.round(state.fuel)} kg fuel remaining. ${arrived ? 'The module is safely on the Moon.' : 'Touch down upright at 3 m/s vertical and 1.5 m/s horizontal or slower.'}`;
}
function pause() {
  if (state.status !== 'flying') return;
  rotation.clear();
  paused = !paused;
  lastTime = null;
  updateOverlay();
}
function restart() {
  revealScene(canvas);
  state = launch();
  controls = { attitude: 'retrograde', lever: 0 };
  paused = false;
  warp = 32;
  warpSelect.value = '32';
  lastTime = null;
  redrawIn = 0;
  path = predictPath(state);
  chooseAttitude('retrograde');
  chooseView('map');
  updateOverlay();
}
for (const button of viewButtons)
  button.onclick = () => chooseView(button.dataset.view as typeof camera);
for (const button of attitudeButtons)
  button.onclick = () => chooseAttitude(button.dataset.attitude as Attitude);
pitch.oninput = () => setPitch(Number(pitch.value));
lever.oninput = () => setThrottle(Number(lever.value) / 100);
byId('cut').onclick = () => setThrottle(0);
byId('full').onclick = () => setThrottle(1);
stopSpin.onclick = arrestSpin;
byId('pause').onclick = pause;
byId('resume').onclick = pause;
byId('retry').onclick = restart;
warpSelect.onchange = () => {
  warp = Number(warpSelect.value);
  redrawIn = 0;
};
window.addEventListener('keydown', (event) => {
  if (event.altKey || event.ctrlKey || event.metaKey) return;
  const key = event.key.toLowerCase();
  if (key === 'escape' && !event.repeat) {
    pause();
    return;
  }
  if (
    (event.target instanceof HTMLInputElement || event.target instanceof HTMLSelectElement) &&
    key.startsWith('arrow')
  )
    return;
  if (key === 'c' && !event.repeat) {
    chooseView(camera === 'map' ? 'flight' : 'map');
    return;
  }
  if (paused || state.status !== 'flying') return;
  if (rotation.keyDown(event)) {
    event.preventDefault();
    return;
  }
  if (key === 'z' && !event.repeat) {
    arrestSpin();
    return;
  }
  if (key === 'arrowup' || key === 'arrowdown') {
    event.preventDefault();
    setThrottle(
      (controls.attitude === 'guided' ? state.throttle : controls.lever) +
        (key === 'arrowup' ? 0.05 : -0.05)
    );
    return;
  }
  if (event.repeat) return;
  if (key === 'x') setThrottle(0);
  if (key === 'f') setThrottle(1);
  const modes: Record<string, Attitude> = {
    '1': 'retrograde',
    '2': 'prograde',
    '3': 'upright',
    '4': 'guided',
  };
  if (modes[key]) chooseAttitude(modes[key]);
});
window.addEventListener('keyup', (event) => rotation.keyUp(event));
window.addEventListener('blur', () => rotation.clear());
document.addEventListener('visibilitychange', () => {
  lastTime = null;
  if (document.hidden && !paused && state.status === 'flying') pause();
});

function metres(value: number) {
  return Math.abs(value) >= 1000 ? `${(value / 1000).toFixed(1)} km` : `${Math.round(value)} m`;
}
function updateInstruments() {
  const h = Math.max(0, altitude(state)),
    v = velocities(state),
    clock = Math.floor(state.elapsed);
  instruments.time.textContent = [Math.floor(clock / 3600), Math.floor(clock / 60) % 60, clock % 60]
    .map((v) => String(v).padStart(2, '0'))
    .join(':');
  instruments.height.textContent = metres(h);
  instruments.speed.textContent = `${Math.hypot(state.vx, state.vy, state.vz).toFixed(1)} m/s`;
  // The lunar surface is fixed in this simulation, so both reference speeds coincide.
  surfaceSpeed.textContent = instruments.speed.textContent;
  spinRate.textContent = `${((state.angularVelocity.length() * 180) / Math.PI).toFixed(1)}°/s`;
  instruments.vertical.textContent = `${v.radial >= 0 ? '+' : ''}${v.radial.toFixed(1)} m/s`;
  instruments.horizontal.textContent = `${Math.abs(v.tangent).toFixed(1)} m/s`;
  if (state.status === 'landed' || state.status === 'crashed') {
    instruments.ap.textContent = instruments.pe.textContent = '—';
  } else {
    instruments.ap.textContent = path.apoAltitude === null ? 'Unbound' : metres(path.apoAltitude);
    instruments.pe.textContent = metres(path.periAltitude);
  }
  fuel.value = state.fuel / FUEL_CAPACITY;
  instruments['fuel-value'].textContent = `${Math.round(state.fuel)} kg`;
  fuel.title = `Remaining delta-v: ${Math.round(deltaV(state.fuel))} m/s`;
  const power = Math.round(state.throttle * 100);
  instruments.power.textContent = `${power}%`;
  lever.value = String(
    Math.round((controls.attitude === 'guided' ? state.throttle : controls.lever) * 100)
  );
  const degrees = Math.round(
    controls.attitude === 'pitch' ? (controls.pitchDeg ?? 0) : actualPitch()
  );
  pitch.value = String(degrees);
  pitchValue.textContent =
    degrees === 0 ? 'Upright' : `${Math.abs(degrees)}° ${degrees < 0 ? 'aft' : 'forward'}`;
  const activeWarp = safeWarp(state, warp);
  instruments['warp-limit'].textContent = activeWarp < warp ? `${activeWarp}× near surface` : '';
  if (state.status !== 'flying') {
    instruments.phase.textContent = 'Flight complete';
    instruments.guidance.textContent =
      state.status === 'landed'
        ? 'The lunar module has landed.'
        : 'Restart to fly another approach.';
    return;
  }
  if (state.fuel <= 0) {
    instruments.phase.textContent = 'Fuel depleted';
    instruments.guidance.textContent = 'The module is coasting along the plotted trajectory.';
    return;
  }
  if (controls.attitude === 'guided') {
    instruments.phase.textContent = h < 1000 ? 'Final approach' : 'Guided braking';
    instruments.guidance.textContent =
      h < 1000
        ? 'Landing assist is holding the approach. Switch to Upright to fly the final metres.'
        : 'The guidance computer is braking and regulating descent. Select another attitude to take control.';
    return;
  }
  if (h < 1000) {
    instruments.phase.textContent = 'Final approach';
    instruments.guidance.textContent =
      'Aim upright. Touch down below 3 m/s vertical and 1.5 m/s horizontal.';
    return;
  }
  if (path.impact) {
    instruments.phase.textContent = 'Surface intercept';
    instruments.guidance.textContent =
      'Keep braking horizontal speed. Landing assist can regulate the remaining burn and flare.';
    return;
  }
  instruments.phase.textContent = 'Lunar orbit';
  instruments.guidance.textContent =
    'Burn retrograde to lower periapsis. Choose Landing assist to fly a guided descent.';
}

let animation = 0;
function frame(time: number) {
  const dt = lastTime === null ? 0 : Math.min(0.3, (time - lastTime) / 1000);
  lastTime = time;
  const flying = state.status === 'flying';
  if (!paused && flying) {
    rotation.sample(controls, dt);
    advanceFlight(state, controls, dt, warp);
  }
  if (flying && state.status !== 'flying') {
    updateOverlay();
    redrawIn = 0;
  }
  redrawIn -= dt;
  if (redrawIn <= 0) {
    path = predictPath(state);
    updateInstruments();
    redrawIn = 0.12;
  }
  navball.update(state);
  view.draw(state, path, camera);
  animation = requestAnimationFrame(frame);
}
animation = requestAnimationFrame(frame);
window.addEventListener('pagehide', (event) => {
  if (!event.persisted) {
    cancelAnimationFrame(animation);
    view.dispose();
  }
});
