import { isTouchDevice } from '../utils/mobile';

/** Touch movement axes persist across frames, while look deltas last one frame. */
export abstract class TouchInput {
  private touchMoveDirection: { x: number; y: number } = { x: 0, y: 0 };
  private touchLookDelta: { x: number; y: number } = { x: 0, y: 0 };
  private verticalInput: number = 0; // -1 for down, 1 for up, 0 for none

  private readonly isTouchDevice = isTouchDevice();

  protected clearTouchState(): void {
    this.touchMoveDirection = { x: 0, y: 0 };
    this.touchLookDelta = { x: 0, y: 0 };
    this.verticalInput = 0;
  }

  protected clearTouchLook(): void {
    this.touchLookDelta = { x: 0, y: 0 };
  }
  /**
   * Set touch-based movement direction (from joystick)
   * x: -1 to 1 (left to right)
   * y: -1 to 1 (backward to forward)
   */
  setMoveDirection(x: number, y: number): void {
    this.touchMoveDirection.x = x;
    this.touchMoveDirection.y = y;
  }

  /**
   * Get touch movement direction
   */
  getMoveDirection(): { x: number; y: number } {
    return { ...this.touchMoveDirection };
  }

  /**
   * Set vertical input (up/down)
   * value: -1 for down, 1 for up, 0 for none
   */
  setVerticalInput(value: number): void {
    this.verticalInput = Math.max(-1, Math.min(1, value));
  }

  /**
   * Get vertical input
   */
  getVerticalInput(): number {
    return this.verticalInput;
  }

  /**
   * Add touch look delta (from right-side drag)
   */
  addTouchLookDelta(x: number, y: number): void {
    this.touchLookDelta.x += x;
    this.touchLookDelta.y += y;
  }

  /**
   * Get touch look delta (since last call)
   */
  getTouchLookDelta(): { x: number; y: number } {
    return { ...this.touchLookDelta };
  }

  /**
   * Check if this is a touch device
   */
  getIsTouchDevice(): boolean {
    return this.isTouchDevice;
  }
}
