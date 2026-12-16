import { hasCoarsePrimaryPointer } from '../utils/mobile';
import { TouchInput } from './TouchInput';

/**
 * Input manager responsible for:
 * - Keyboard input handling
 * - Mouse input handling
 * - Touch input handling (mobile)
 * - Pointer lock management
 * - Input state tracking
 * - Scroll wheel for speed adjustment
 */
export class InputManager extends TouchInput {
  private keys: Set<string> = new Set();
  private keysJustPressed: Set<string> = new Set();
  private mouseDelta: { x: number; y: number } = { x: 0, y: 0 };
  private scrollDelta: number = 0;
  private isPointerLocked: boolean = false;
  constructor() {
    super();
    this.setupEventListeners();
  }

  private readonly onKeyDown = (e: KeyboardEvent): void => {
    const key = e.key.toLowerCase();
    // Track just-pressed keys (not already held)
    if (!this.keys.has(key)) {
      this.keysJustPressed.add(key);
    }
    this.keys.add(key);
  };

  private readonly onKeyUp = (e: KeyboardEvent): void => {
    this.keys.delete(e.key.toLowerCase());
  };

  private readonly onMouseMove = (e: MouseEvent): void => {
    if (this.isPointerLocked) {
      this.mouseDelta.x += e.movementX;
      this.mouseDelta.y += e.movementY;
    }
  };

  private readonly onPointerLockChange = (): void => {
    this.isPointerLocked = document.pointerLockElement !== null;
    // Drop any held keys/deltas when the pointer unlocks (e.g. Esc to use the GUI),
    // otherwise keys held at unlock time would stick
    if (!this.isPointerLocked) {
      this.clearTransientState();
    }
  };

  // Scroll wheel for speed adjustment — only while pointer-locked,
  // so scrolling over the GUI doesn't change flight speed
  private readonly onWheel = (e: WheelEvent): void => {
    if (this.isPointerLocked) {
      this.scrollDelta += e.deltaY;
    }
  };

  private readonly onBlur = (): void => {
    this.clearTransientState();
  };

  private readonly onVisibilityChange = (): void => {
    if (document.hidden) {
      this.clearTransientState();
    }
  };

  /**
   * Set up keyboard and mouse event listeners
   */
  private setupEventListeners(): void {
    window.addEventListener('keydown', this.onKeyDown);
    window.addEventListener('keyup', this.onKeyUp);
    window.addEventListener('wheel', this.onWheel);
    window.addEventListener('blur', this.onBlur);
    document.addEventListener('mousemove', this.onMouseMove);
    document.addEventListener('pointerlockchange', this.onPointerLockChange);
    document.addEventListener('visibilitychange', this.onVisibilityChange);
  }

  /**
   * Clear transient input state (held keys, accumulated deltas).
   * Called on blur / tab hide / pointer-lock loss so keys never stick
   * when keyup events are missed.
   */
  private clearTransientState(): void {
    this.keys.clear();
    this.keysJustPressed.clear();
    this.mouseDelta = { x: 0, y: 0 };
    this.scrollDelta = 0;
  }

  /**
   * Reset ALL input state, including touch axes (which clearTransientState
   * deliberately leaves alone — touch axes are level-based, not event-deltas).
   * Called on mode switches so a hidden joystick can't leave inputs stuck.
   */
  resetAll(): void {
    this.clearTransientState();
    this.clearTouchState();
  }

  /**
   * Check if a key is currently pressed
   */
  isKeyPressed(key: string): boolean {
    return this.keys.has(key.toLowerCase());
  }

  /**
   * Check if a key was just pressed this frame
   * Call update() at the end of each frame to clear just-pressed state
   */
  isKeyJustPressed(key: string): boolean {
    return this.keysJustPressed.has(key.toLowerCase());
  }

  /**
   * Update input state (call at end of frame to clear just-pressed keys)
   */
  update(): void {
    this.keysJustPressed.clear();
    // Clear touch look delta after it's been read
    this.clearTouchLook();
  }

  /**
   * Get mouse delta movement (since last call)
   */
  getMouseDelta(): { x: number; y: number } {
    const delta = { ...this.mouseDelta };
    this.mouseDelta = { x: 0, y: 0 };
    return delta;
  }

  /**
   * Get scroll wheel delta (since last call)
   * Positive = scroll down, Negative = scroll up
   */
  getScrollDelta(): number {
    const delta = this.scrollDelta;
    this.scrollDelta = 0;
    return delta;
  }

  /**
   * Check if pointer is locked
   */
  isPointerLockActive(): boolean {
    return this.isPointerLocked;
  }

  /**
   * Request pointer lock.
   * Skipped only when the primary pointer is coarse (phones/tablets) —
   * touch capability alone must not disable mouse look, so hybrid devices
   * (touchscreen laptops) still get pointer lock.
   */
  requestPointerLock(): void {
    if (hasCoarsePrimaryPointer()) {
      return;
    }
    // Can throw or reject: browsers refuse lock during the ~1s cooldown
    // after Esc, without user activation, or in headless/sandboxed
    // contexts. Losing mouse look for one click is fine; crashing isn't.
    try {
      const result = document.body.requestPointerLock() as unknown;
      if (result instanceof Promise) {
        result.catch(() => {});
      }
    } catch {
      // ignore — the next click retries
    }
  }

  /**
   * Cleanup event listeners
   */
  dispose(): void {
    window.removeEventListener('keydown', this.onKeyDown);
    window.removeEventListener('keyup', this.onKeyUp);
    window.removeEventListener('wheel', this.onWheel);
    window.removeEventListener('blur', this.onBlur);
    document.removeEventListener('mousemove', this.onMouseMove);
    document.removeEventListener('pointerlockchange', this.onPointerLockChange);
    document.removeEventListener('visibilitychange', this.onVisibilityChange);
    this.clearTransientState();
    this.clearTouchState();
  }
}
