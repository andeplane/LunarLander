import {
  advanceFlight,
  deltaV,
  type FlightControls,
  FUEL_CAPACITY,
  groundClearance,
  killRotation,
  launch,
  predictPath,
  safeWarp,
  velocities,
  WARP_LEVELS,
} from './flight';
import { Navball } from './Navball';
import { OrbitView } from './OrbitView';
import { RCS_CAPACITY } from './RCS';
import { RotationControls } from './RotationControls';
import './orbit.css';

function byId<T extends HTMLElement = HTMLElement>(id: string): T {
  const el = document.getElementById(id);
  if (!el) throw new Error(`Missing flight instrument: ${id}`);
  return el as T;
}
const lever = byId<HTMLInputElement>('lever');
const warpSelect = byId<HTMLSelectElement>('warp');
for (const [i, { rate, clearance }] of WARP_LEVELS.entries()) {
  const option = new Option(`${rate}×`, String(rate));
  option.title = `Key ${i + 1} · ${clearance.toLocaleString()} m radar altitude or higher`;
  warpSelect.add(option);
}
const viewButtons = document.querySelectorAll<HTMLButtonElement>('[data-view]');
const displays = Object.fromEntries(
  [
    'time',
    'height',
    'speed',
    'vertical',
    'horizontal',
    'ap',
    'pe',
    'fuel-value',
    'rcs-value',
    'power',
    'warp-limit',
    'spin-rate',
    'surface-speed',
    'annunciator',
  ].map((id) => [id, byId(id)])
);
const fuel = byId<HTMLMeterElement>('fuel');
const rcs = byId<HTMLMeterElement>('rcs-fuel');
const navball = new Navball(byId<HTMLCanvasElement>('navball'));
const view = new OrbitView(byId<HTMLCanvasElement>('orbit-canvas'));
const overlay = byId('overlay'),
  pauseButton = byId<HTMLButtonElement>('pause');
const brake = byId<HTMLButtonElement>('stop-spin');
const hud = byId('hud');
const holdButton = byId<HTMLButtonElement>('hold');
const HOLD_KEY = 'quiet-moon.attitude-hold';
let attitudeHold = localStorage.getItem(HOLD_KEY) !== 'off';

let state = launch();
let controls: FlightControls = { attitude: 'inertial', lever: 0, hold: attitudeHold };
let camera: 'map' | 'flight' = 'flight';
let warp = 1;
let paused = false;
let path = predictPath(state);
let refreshIn = 0;
let lastTime: number | null = null;

function setWarp(rate: number) {
  warp = rate;
  warpSelect.value = String(rate);
  refreshIn = 0;
}
function engageManualControl() {
  if (paused || state.status !== 'flying') return false;
  setWarp(1);
  return true;
}
const rotation = new RotationControls(engageManualControl);
function brakeSpin() {
  if (!engageManualControl()) return;
  rotation.clear();
  killRotation(state);
  refreshIn = 0;
}
function setAttitudeHold(on: boolean) {
  attitudeHold = controls.hold = on;
  localStorage.setItem(HOLD_KEY, on ? 'on' : 'off');
  holdButton.setAttribute('aria-pressed', String(on));
  refreshIn = 0;
}
setAttitudeHold(attitudeHold);
function chooseView(next: typeof camera) {
  camera = next;
  for (const b of viewButtons) b.setAttribute('aria-pressed', String(b.dataset.view === next));
  byId('map-data').hidden = next !== 'map';
}
function setThrottle(value: number) {
  if (state.status !== 'flying' || paused) return;
  controls.lever = Math.max(0, Math.min(1, value));
  lever.value = String(Math.round(controls.lever * 100));
  refreshIn = 0;
}
function togglePanel(trigger: string, panel: string, open = byId(panel).hidden) {
  byId(panel).hidden = !open;
  byId(trigger).setAttribute('aria-expanded', String(open));
}
function toggleHUD() {
  const clean = hud.classList.toggle('clean');
  byId('hud-toggle').setAttribute('aria-pressed', String(clean));
  byId('hud-toggle').setAttribute('aria-label', clean ? 'Show instruments' : 'Hide instruments');
}
function updateOverlay() {
  const flying = state.status === 'flying';
  overlay.hidden = flying && !paused;
  byId('resume').hidden = !flying;
  pauseButton.textContent = paused ? '▶' : 'Ⅱ';
  pauseButton.setAttribute('aria-label', paused ? 'Resume flight' : 'Pause flight');
  pauseButton.disabled = !flying;
  for (const el of [
    lever,
    warpSelect,
    brake,
    holdButton,
    ...rotation.buttons,
    byId<HTMLButtonElement>('cut'),
    byId<HTMLButtonElement>('full'),
  ])
    el.disabled = !flying || paused;
  if (overlay.hidden) return;
  const { radial, tangent } = velocities(state);
  byId('overlay-title').textContent = flying
    ? 'Flight paused'
    : {
        landed: 'Touchdown confirmed',
        crashed: 'Lunar impact',
        escaped: 'Escaped lunar orbit',
        flying: '',
      }[state.status];
  byId('overlay-body').textContent = flying
    ? 'Resume this flight or return to the 18 km parking orbit.'
    : state.status === 'escaped'
      ? 'The module is on an outbound escape trajectory.'
      : `${Math.abs(radial).toFixed(1)} m/s vertical · ${tangent.toFixed(1)} m/s horizontal. ${state.status === 'landed' ? 'Landing gear secure.' : 'Touch down upright below 3 m/s vertical and 1.5 m/s horizontal.'}`;
}
function pause() {
  if (state.status !== 'flying') return;
  rotation.clear();
  paused = !paused;
  lastTime = null;
  updateOverlay();
}
function restart() {
  state = launch();
  controls = { attitude: 'inertial', lever: 0, hold: attitudeHold };
  rotation.clear();
  paused = false;
  setWarp(1);
  lever.value = '0';
  lastTime = null;
  refreshIn = 0;
  path = predictPath(state);
  view.focusMoon();
  chooseView('flight');
  updateOverlay();
}
for (const button of viewButtons)
  button.onclick = () => chooseView(button.dataset.view as typeof camera);
byId('focus-craft').onclick = () => view.focusVessel();
byId('focus-moon').onclick = () => view.focusMoon();
lever.oninput = () => setThrottle(Number(lever.value) / 100);
byId('cut').onclick = () => setThrottle(0);
byId('full').onclick = () => setThrottle(1);
brake.onclick = brakeSpin;
holdButton.onclick = () => setAttitudeHold(!attitudeHold);
pauseButton.onclick = pause;
byId('resume').onclick = pause;
byId('retry').onclick = restart;
byId('help').onclick = () => togglePanel('help', 'guide');
byId('hud-toggle').onclick = toggleHUD;
const fullscreen = byId<HTMLButtonElement>('fullscreen');
fullscreen.hidden = !document.fullscreenEnabled;
fullscreen.onclick = async () => {
  try {
    if (document.fullscreenElement) await document.exitFullscreen();
    else await document.documentElement.requestFullscreen();
  } catch {
    // Some embedded previews deny fullscreen. The game already fills their viewport.
    fullscreen.hidden = true;
  }
};
document.addEventListener('fullscreenchange', () => {
  const active = Boolean(document.fullscreenElement);
  fullscreen.title = active ? 'Exit full screen' : 'Enter full screen';
  fullscreen.setAttribute('aria-label', fullscreen.title);
  fullscreen.setAttribute('aria-pressed', String(active));
});

byId('show-turns').onclick = () => togglePanel('show-turns', 'turns');
byId('close-guide').onclick = () => togglePanel('help', 'guide', false);
warpSelect.onchange = () => setWarp(Number(warpSelect.value));

function handleWarpKey(event: KeyboardEvent, key: string) {
  const warpKey = /^(?:Digit|Numpad)([1-9])$/.exec(event.code)?.[1] ?? key;
  if (!event.shiftKey && /^[1-9]$/.test(warpKey)) {
    event.preventDefault();
    if (!event.repeat && !paused && state.status === 'flying') {
      setWarp(WARP_LEVELS[Number(warpKey) - 1].rate);
    }
    return true;
  }

  return false;
}

function handleViewKey(event: KeyboardEvent, key: string) {
  if (!event.repeat && (key === 'c' || key === 'm')) {
    chooseView(camera === 'map' ? 'flight' : 'map');
    return true;
  }
  if (!event.repeat && key === 'h') {
    toggleHUD();
    return true;
  }
  if (!event.repeat && key === '?') {
    togglePanel('help', 'guide');
    return true;
  }

  return false;
}

function handleFlightKey(event: KeyboardEvent, key: string) {
  if (rotation.keyDown(event)) {
    event.preventDefault();
    return;
  }
  if (key === 'z' && !event.repeat) brakeSpin();
  if (key === 't' && !event.repeat) setAttitudeHold(!attitudeHold);
  if (key === 'arrowup' || key === 'arrowdown') {
    event.preventDefault();
    setThrottle(controls.lever + (key === 'arrowup' ? 0.05 : -0.05));
  }
  if (key === 'x') setThrottle(0);
  if (key === 'f') setThrottle(1);
}

window.addEventListener('keydown', (event) => {
  if (event.altKey || event.ctrlKey || event.metaKey) return;
  const key = event.key.toLowerCase();
  if (key === 'escape' && !event.repeat) {
    if (!byId('guide').hidden) togglePanel('help', 'guide', false);
    else pause();
    return;
  }
  if (handleWarpKey(event, key)) return;
  if (
    (event.target instanceof HTMLInputElement || event.target instanceof HTMLSelectElement) &&
    key.startsWith('arrow')
  )
    return;
  if (handleViewKey(event, key)) return;
  if (paused || state.status !== 'flying') return;
  handleFlightKey(event, key);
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
  const v = velocities(state),
    clock = Math.floor(state.elapsed);
  displays.time.textContent = [Math.floor(clock / 3600), Math.floor(clock / 60) % 60, clock % 60]
    .map((v) => String(v).padStart(2, '0'))
    .join(':');
  displays.height.textContent = metres(Math.max(0, groundClearance(state)));
  displays.speed.textContent = `${Math.hypot(state.vx, state.vy, state.vz).toFixed(1)} m/s`;
  displays['surface-speed'].textContent = displays.speed.textContent;
  displays['spin-rate'].textContent =
    `${((state.angularVelocity.length() * 180) / Math.PI).toFixed(1)}°/s`;
  displays.vertical.textContent = `${v.radial >= 0 ? '+' : ''}${v.radial.toFixed(1)} m/s`;
  displays.horizontal.textContent = `${v.tangent.toFixed(1)} m/s`;
  const terminal = state.status === 'landed' || state.status === 'crashed';
  displays.ap.textContent = terminal
    ? '—'
    : path.apoAltitude === null
      ? 'Unbound'
      : metres(path.apoAltitude);
  displays.pe.textContent = terminal ? '—' : metres(path.periAltitude);
  fuel.value = state.fuel / FUEL_CAPACITY;
  rcs.value = state.rcsFuel / RCS_CAPACITY;
  displays['fuel-value'].textContent = `${Math.round(state.fuel)} kg`;
  displays['rcs-value'].textContent = `${state.rcsFuel.toFixed(1)} kg`;
  fuel.title = `Remaining delta-v: ${Math.round(deltaV(state.fuel, state.rcsFuel))} m/s`;
  displays.power.textContent = `${Math.round(state.throttle * 100)}%`;
  brake.classList.toggle('held', state.arrestingSpin);
  const activeWarp = safeWarp(state, warp);
  displays['warp-limit'].textContent = activeWarp < warp ? `${activeWarp}× max` : '';
  const warning =
    state.rcsFuel <= 0
      ? 'RCS empty · rotation thrusters unavailable'
      : state.fuel <= 0
        ? 'Descent engine fuel depleted'
        : '';
  displays.annunciator.textContent = warning;
  displays.annunciator.hidden = !warning || state.status !== 'flying';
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
    refreshIn = 0;
  }
  refreshIn -= dt;
  if (refreshIn <= 0) {
    if (camera === 'map') path = predictPath(state);
    updateInstruments();
    refreshIn = 0.12;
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
