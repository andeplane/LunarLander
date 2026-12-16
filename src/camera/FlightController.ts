import * as THREE from 'three';
import type { InputManager } from '../core/InputManager';
import type { ChunkManager } from '../terrain/ChunkManager';
import type { CameraConfig } from '../types';
import { movementAmount } from '../utils/input';

/** Height (m) over which the ground-speed factor rises toward full speed. */
export const GROUND_SPEED_SCALE_HEIGHT = 60;
/** Offset (m) added to the altitude so the factor never reaches zero at the ground. */
export const GROUND_SPEED_HEIGHT_OFFSET = 3;

/**
 * Fraction of the commanded flight speed allowed at `altitudeAGL` metres
 * above the ground: 1 - exp(-(h + 3) / 60). Flying low feels as fast as it
 * looks: with the 50 m/s base about 3 m/s at the 0.5 m floor, 6 m/s at 5 m,
 * 10 m/s at 10 m, 30 m/s at 50 m, 41 m/s at 100 m and full speed from a few
 * hundred metres up. Smooth and monotonic in altitude; where the altitude
 * itself jumps (off a cliff edge) the velocity easing smooths the change.
 */
export function groundSpeedFactor(altitudeAGL: number): number {
  const h = Math.max(altitudeAGL, 0);
  return 1 - Math.exp(-(h + GROUND_SPEED_HEIGHT_OFFSET) / GROUND_SPEED_SCALE_HEIGHT);
}

/**
 * Flight controller responsible for:
 * - Free-flight 5DOF camera controls (no roll)
 * - Smooth acceleration/deceleration
 * - Speed adjustment via scroll wheel
 * - Flight speed that slows near the ground (groundSpeedFactor)
 * - Camera movement based on input
 * - Terrain collision prevention
 */
export class FlightController {
  private camera: THREE.PerspectiveCamera;
  private inputManager: InputManager;
  private config: CameraConfig;
  private chunkManager: ChunkManager | null = null;

  // Current velocity in world space
  private velocity: THREE.Vector3 = new THREE.Vector3();

  // Current speed multiplier (adjusted by scroll wheel)
  private speedMultiplier: number = 1.0;

  // Shift key speed boost multiplier
  private readonly shiftSpeedMultiplier: number = 3.0;

  // Speed factor from the last altitude we could measure (kept while the
  // terrain under the camera is still loading; reset by syncFromCamera)
  private altitudeSpeedFactor: number = 1.0;

  // Euler angles for rotation (pitch, yaw only - no roll)
  private pitch: number = 0; // Up/down rotation
  private yaw: number = 0; // Left/right rotation

  // Reusable vectors to avoid per-frame allocations
  private readonly moveDirection: THREE.Vector3 = new THREE.Vector3();
  private readonly forward: THREE.Vector3 = new THREE.Vector3();
  private readonly right: THREE.Vector3 = new THREE.Vector3();
  private readonly up: THREE.Vector3 = new THREE.Vector3(0, 1, 0);
  private readonly targetPosition: THREE.Vector3 = new THREE.Vector3();
  private readonly targetVelocity: THREE.Vector3 = new THREE.Vector3();

  // Reusable Euler to avoid per-frame allocations in applyTransform
  private readonly rotationEuler: THREE.Euler = new THREE.Euler(0, 0, 0, 'YXZ');

  constructor(
    camera: THREE.PerspectiveCamera,
    inputManager: InputManager,
    config: CameraConfig,
    chunkManager?: ChunkManager
  ) {
    this.camera = camera;
    this.inputManager = inputManager;
    this.config = config;
    this.chunkManager = chunkManager ?? null;

    // Initialize rotation from camera's current orientation
    const euler = new THREE.Euler().setFromQuaternion(camera.quaternion, 'YXZ');
    this.yaw = euler.y;
    this.pitch = euler.x;
  }

  /**
   * Re-seed cached pitch/yaw from the camera's current orientation.
   * Must be called when something else has rotated the camera (menu drift,
   * lander mode) before this controller resumes, otherwise applyTransform()
   * snaps the view back to stale angles. Roll is not representable and is
   * dropped (YXZ decomposition).
   */
  syncFromCamera(): void {
    this.rotationEuler.setFromQuaternion(this.camera.quaternion, 'YXZ');
    this.yaw = this.rotationEuler.y;
    this.pitch = this.rotationEuler.x;
    this.velocity.set(0, 0, 0);
    // The camera may have moved anywhere; forget the old altitude's factor
    this.altitudeSpeedFactor = 1.0;
  }

  /**
   * Update camera position and rotation based on input
   */
  update(deltaTime: number): void {
    this.handleMouseLook();
    this.handleSpeedAdjustment();
    this.handleMovement(deltaTime);
    this.applyTransform();
  }

  /**
   * Handle mouse look (pitch and yaw)
   * Also handles touch look on mobile devices
   */
  private handleMouseLook(): void {
    // Handle pointer lock (desktop)
    if (this.inputManager.isPointerLockActive()) {
      const mouseDelta = this.inputManager.getMouseDelta();

      // Apply mouse sensitivity
      this.yaw -= mouseDelta.x * this.config.mouseSensitivity;
      this.pitch -= mouseDelta.y * this.config.mouseSensitivity;
    } else {
      // Handle touch look — deltas are raw pixels (zero when no touch input),
      // so sensitivity is applied exactly once, here
      const touchDelta = this.inputManager.getTouchLookDelta();

      if (touchDelta.x === 0 && touchDelta.y === 0) {
        // No input active
        return;
      }
      // Apply touch sensitivity (same as mouse)
      this.yaw -= touchDelta.x * this.config.mouseSensitivity;
      this.pitch -= touchDelta.y * this.config.mouseSensitivity;
    }

    // Clamp pitch to prevent flipping (slightly less than 90 degrees)
    const maxPitch = Math.PI / 2 - 0.01;
    this.pitch = Math.max(-maxPitch, Math.min(maxPitch, this.pitch));
  }

  /**
   * Handle scroll wheel speed adjustment
   * Touch devices can set speed multiplier via setSpeedMultiplier()
   */
  private handleSpeedAdjustment(): void {
    const scrollDelta = this.inputManager.getScrollDelta();

    if (scrollDelta !== 0) {
      // Scroll up (negative deltaY) increases speed, scroll down decreases
      const scrollFactor = 1.0 - scrollDelta * 0.001;
      this.speedMultiplier *= scrollFactor;

      // Clamp to min/max speed range
      const minMultiplier = this.config.minSpeed / this.config.baseSpeed;
      const maxMultiplier = this.config.maxSpeed / this.config.baseSpeed;
      this.speedMultiplier = Math.max(minMultiplier, Math.min(maxMultiplier, this.speedMultiplier));
    }
  }

  /**
   * Set speed multiplier (for touch controls)
   */
  setSpeedMultiplier(multiplier: number): void {
    const minMultiplier = this.config.minSpeed / this.config.baseSpeed;
    const maxMultiplier = this.config.maxSpeed / this.config.baseSpeed;
    this.speedMultiplier = Math.max(minMultiplier, Math.min(maxMultiplier, multiplier));
  }

  private readMovementDirection(): void {
    // Calculate forward and right vectors from yaw only (ignore pitch for movement)
    this.forward.set(-Math.sin(this.yaw), 0, -Math.cos(this.yaw)).normalize();

    this.right.set(Math.cos(this.yaw), 0, -Math.sin(this.yaw)).normalize();

    // Build movement direction from input
    this.moveDirection.set(0, 0, 0);

    // Combine keyboard and touch input per direction. Touch inputs are zero
    // when inactive, so keyboard keeps working on touch-capable devices
    // (e.g. touchscreen laptops) and vice versa.
    const touchMove = this.inputManager.getMoveDirection();
    const verticalInput = this.inputManager.getVerticalInput();

    // Forward/backward (W/S or touch joystick Y)
    const forwardAmount = movementAmount(
      this.inputManager.isKeyPressed('w'),
      Math.max(touchMove.y, 0)
    );
    if (forwardAmount > 0) {
      this.moveDirection.addScaledVector(this.forward, forwardAmount);
    }
    const backwardAmount = movementAmount(
      this.inputManager.isKeyPressed('s'),
      Math.max(-touchMove.y, 0)
    );
    if (backwardAmount > 0) {
      this.moveDirection.addScaledVector(this.forward, -backwardAmount);
    }

    // Strafe left/right (A/D or touch joystick X)
    const leftAmount = movementAmount(
      this.inputManager.isKeyPressed('a'),
      Math.max(-touchMove.x, 0)
    );
    if (leftAmount > 0) {
      this.moveDirection.addScaledVector(this.right, -leftAmount);
    }
    const rightAmount = movementAmount(
      this.inputManager.isKeyPressed('d'),
      Math.max(touchMove.x, 0)
    );
    if (rightAmount > 0) {
      this.moveDirection.addScaledVector(this.right, rightAmount);
    }

    // Up/down (E for up, Q for down, or touch buttons)
    const upAmount = movementAmount(
      this.inputManager.isKeyPressed('e'),
      Math.max(verticalInput, 0)
    );
    if (upAmount > 0) {
      this.moveDirection.addScaledVector(this.up, upAmount);
    }
    const downAmount = movementAmount(
      this.inputManager.isKeyPressed('q'),
      Math.max(-verticalInput, 0)
    );
    if (downAmount > 0) {
      this.moveDirection.addScaledVector(this.up, -downAmount);
    }

    // Normalize if moving diagonally
    if (this.moveDirection.lengthSq() > 0) {
      this.moveDirection.normalize();
    }
  }

  private descentSpeedFactor(altitudeAGL: number): number {
    // Custom smooth slowdown curve (breakpoints intentionally hardcoded;
    // the floor is the configured minimum altitude, minAltitudeAGL):
    // 50m -> 5m: 100% -> 50%
    // 5m -> 1m: 50% -> 25%
    // 1m -> minAltitudeAGL: 25% -> 0%
    const minAltitude = this.config.minAltitudeAGL;
    if (altitudeAGL <= minAltitude) {
      return 0.0;
    } else if (altitudeAGL <= 1.0) {
      // 1.0m to minAltitudeAGL: maps 25% to 0%
      const t = (altitudeAGL - minAltitude) / (1.0 - minAltitude);
      return THREE.MathUtils.lerp(0.0, 0.25, t);
    } else if (altitudeAGL <= 5.0) {
      // 5.0m to 1.0m: maps 50% to 25%
      const t = (altitudeAGL - 1.0) / (5.0 - 1.0);
      return THREE.MathUtils.lerp(0.25, 0.5, t);
    } else if (altitudeAGL <= 50.0) {
      // 50m to 5.0m: maps 100% to 50%
      const t = (altitudeAGL - 5.0) / (50.0 - 5.0);
      return THREE.MathUtils.lerp(0.5, 1.0, t);
    }

    return 1;
  }

  private constrainToTerrain(terrainHeight: number | null): void {
    // Prevent collision with terrain
    if (this.chunkManager) {
      // 1. Ensure current altitude is respected (prevents sinking if terrain loads under us)
      // (the camera has not moved since terrainHeight was sampled)
      if (terrainHeight !== null) {
        const minHeight = terrainHeight + this.config.minAltitudeAGL;
        if (this.camera.position.y < minHeight) {
          this.camera.position.y = minHeight;
          // Sync targetPosition if we were forced up
          this.targetPosition.y = Math.max(this.targetPosition.y, minHeight);
        }
      }

      // 2. Check target position for future collision
      const targetTerrainHeight = this.chunkManager.getHeightAt(
        this.targetPosition.x,
        this.targetPosition.z
      );
      if (targetTerrainHeight !== null) {
        const minHeight = targetTerrainHeight + this.config.minAltitudeAGL;
        if (this.targetPosition.y < minHeight) {
          this.targetPosition.y = minHeight;

          // Zero out downward velocity component if we hit the floor
          if (this.velocity.y < 0) {
            this.velocity.y = 0;
          }
        }
      }
    }
  }
  /**
   * Handle movement input (keyboard and/or touch)
   */
  private handleMovement(deltaTime: number): void {
    this.readMovementDirection();
    // Calculate target velocity with shift speed boost
    const shiftBoost = this.inputManager.isKeyPressed('shift') ? this.shiftSpeedMultiplier : 1.0;
    const baseTargetSpeed = this.config.baseSpeed * this.speedMultiplier * shiftBoost;

    // Speed scaling based on Altitude Above Ground Level (AGL):
    // - the whole flight speed shrinks near the ground (the direction of
    //   travel is kept, so W+E or W+Q still flies the same angle)
    // - descending slows further approaching the minimum altitude
    let ySpeedFactor = 1.0;
    const terrainHeight =
      this.chunkManager?.getHeightAt(this.camera.position.x, this.camera.position.z) ?? null;
    if (terrainHeight !== null) {
      const altitudeAGL = this.camera.position.y - terrainHeight;
      this.altitudeSpeedFactor = groundSpeedFactor(altitudeAGL);

      if (this.moveDirection.y < 0) {
        ySpeedFactor = this.descentSpeedFactor(altitudeAGL);
      }
    }
    const targetSpeed = baseTargetSpeed * this.altitudeSpeedFactor;

    // (reusable vector, avoids per-frame allocation)
    this.targetVelocity.set(
      this.moveDirection.x * targetSpeed,
      this.moveDirection.y * targetSpeed * ySpeedFactor, // Vertical Y - descent also scaled by ySpeedFactor
      this.moveDirection.z * targetSpeed
    );

    // Smooth acceleration/deceleration using exponential decay
    const smoothing = 1.0 - Math.exp(-this.config.acceleration * deltaTime);
    this.velocity.lerp(this.targetVelocity, smoothing);

    // Predict next position
    this.targetPosition.copy(this.camera.position);
    this.targetPosition.addScaledVector(this.velocity, deltaTime);

    this.constrainToTerrain(terrainHeight);

    // Apply position
    this.camera.position.copy(this.targetPosition);
  }

  /**
   * Apply rotation transform to camera
   */
  private applyTransform(): void {
    // Apply rotation using YXZ order (yaw, pitch, roll)
    // This prevents gimbal lock and gives intuitive FPS-style controls
    // (reusable Euler, avoids per-frame allocation)
    this.rotationEuler.set(this.pitch, this.yaw, 0);
    this.camera.quaternion.setFromEuler(this.rotationEuler);
  }

  /**
   * Get current speed in m/s
   */
  getCurrentSpeed(): number {
    return this.velocity.length();
  }

  /**
   * Get current altitude (Y position)
   */
  getAltitude(): number {
    return this.camera.position.y;
  }

  /**
   * Get current speed multiplier
   */
  getSpeedMultiplier(): number {
    return this.speedMultiplier;
  }
}
