import type { FlightControls } from './flight';

const keys = ['w', 's', 'a', 'd', 'q', 'e'] as const;
type TurnKey = (typeof keys)[number];

function isTurnKey(key: string): key is TurnKey {
  return keys.some((turn) => turn === key);
}

/** A held thruster adds spin. A short tap still fires if it falls between display frames. */
export class RotationControls {
  private readonly held = new Map<string, TurnKey>();
  private readonly pulses = new Map<TurnKey, number>();
  readonly buttons = document.querySelectorAll<HTMLButtonElement>('[data-turn]');

  constructor(private readonly takeControl: () => boolean) {
    for (const button of this.buttons) {
      const key = button.dataset.turn ?? '';
      if (!isTurnKey(key)) continue;
      button.onpointerdown = (event) => {
        if (event.button !== 0 || !this.press(String(event.pointerId), key)) return;
        button.setPointerCapture(event.pointerId);
      };
      const release = (event: PointerEvent) => this.held.delete(String(event.pointerId));
      button.onpointerup = button.onpointercancel = button.onlostpointercapture = release;
      button.onclick = (event) => {
        // Keyboard and accessibility activation produces a click without pointer events.
        if (event.detail === 0 && this.takeControl()) this.pulses.set(key, 0.12);
      };
      button.oncontextmenu = (event) => event.preventDefault();
    }
  }

  keyDown(event: KeyboardEvent) {
    const key = event.key.toLowerCase();
    if (!isTurnKey(key)) return false;
    if (!event.repeat) this.press(key, key);
    return true;
  }

  keyUp(event: KeyboardEvent) {
    this.held.delete(event.key.toLowerCase());
  }

  private press(source: string, key: TurnKey) {
    if (!this.takeControl()) return false;
    this.held.set(source, key);
    this.pulses.set(key, 0.12);
    return true;
  }

  clear() {
    this.held.clear();
    this.pulses.clear();
    for (const button of this.buttons) button.classList.remove('held');
  }

  sample(controls: FlightControls, dt: number) {
    const active = new Set(this.held.values());
    for (const [key, duration] of this.pulses) {
      active.add(key);
      if (duration <= dt) this.pulses.delete(key);
      else this.pulses.set(key, duration - dt);
    }
    controls.pitchInput = Number(active.has('w')) - Number(active.has('s'));
    controls.yawInput = Number(active.has('d')) - Number(active.has('a'));
    controls.rollInput = Number(active.has('e')) - Number(active.has('q'));
    for (const button of this.buttons) {
      button.classList.toggle('held', active.has(button.dataset.turn as TurnKey));
    }
  }
}
