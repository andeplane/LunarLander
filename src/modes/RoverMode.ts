import RAPIER from '@dimforge/rapier3d-compat';
import { MathUtils, Quaternion, Vector2, Vector3 } from 'three';
import { TreasureHunt } from '../hunt/TreasureHunt';
import { valleyBase } from '../hunt/valleyLayout';
import type { PhysicsWorld } from '../physics/PhysicsWorld';
import { castEnvironmentRay, RoverBody, WHEELS } from '../rover/RoverBody';
import { RoverHUD } from '../rover/RoverHUD';
import { RoverModel } from '../rover/RoverModel';
import type { RoverOptions } from '../rover/RoverOptions';
import { RoverRocks } from '../rover/RoverRocks';
import { RoverTrail } from '../rover/RoverTrail';
import type { RockGenerationConfig } from '../types';
import type { GameMode } from './ModeManager';

type GroundPoint = Pick<Vector3, 'x' | 'z'>;
const PARKING_OFFSETS = [
  [0, 0],
  [3, 0],
  [-3, 0],
  [0, 3],
  [0, -3],
  [4, 4],
  [-4, -4],
  [-4, 4],
  [4, -4],
  [12, 0],
  [-12, 0],
  [0, 12],
  [0, -12],
] as const;
const SUPPORT_POINTS = [{ x: 0, z: 0 }, ...WHEELS];
const PARKING = { probeHeight: 15, tolerance: 0.5, distancePenalty: 0.025, height: 0.67 };
const DEFAULT_AZIMUTH = 2.2;
const DEFAULT_ELEVATION = 0.22;
const VALLEY_START_HEIGHT = 5;
const CAMERA = {
  lookResponse: 10,
  positionResponse: 7,
  headX: -0.33,
  headY: 1.12,
  headZ: 0.08,
  azimuth: 0.38,
  azimuthDrag: 0.008,
  elevationDrag: 0.005,
  minElevation: 0.03,
  maxElevation: 0.98,
  minFollowSpeed: 0.35,
  followAzimuth: 0.21,
  followDamping: 1.25,
  distance: 4.15,
  minAspect: 0.95,
  targetHeight: 0.46,
  minDistance: 0.35,
  hitMargin: 0.22,
  clearance: 0.2,
};
const HUD_INTERVAL = 0.1;
const TERRAIN_HEIGHT_INDEX = 3;
const CAB_LOOK_LIMIT = MathUtils.degToRad(15);
const CAB_REST_PITCH = Math.atan2(-1.38, 8.08);

export class RoverMode implements GameMode {
  private physics?: PhysicsWorld;
  private physicsFailed = false;
  private body?: RoverBody;
  private model?: RoverModel;
  private trail?: RoverTrail;
  private obstacles?: RoverRocks;
  private hud?: RoverHUD;
  private savedPosition = new Vector3();
  private savedRotation = new Quaternion();
  private spawn = new Vector3();
  private readonly cameraGoal = new Vector3();
  private readonly cameraTarget = new Vector3();
  private readonly forward = new Vector3();
  private readonly sample = new Float32Array(TERRAIN_HEIGHT_INDEX + 1);
  private readonly ray = new RAPIER.Ray({ x: 0, y: 0, z: 0 }, { x: 0, y: -1, z: 0 });
  private cab = false;
  private readonly lookAngles = new Vector2();
  private readonly lookTarget = new Vector2();
  private cameraSnap = true;
  private azimuth = DEFAULT_AZIMUTH;
  private elevation = DEFAULT_ELEVATION;
  private drag?: { id: number; x: number; y: number };
  private touchedOrbit = false;
  private hudTime = 0;
  private hunt?: TreasureHunt;
  constructor(
    private readonly o: RoverOptions,
    private readonly surveyRocks?: RockGenerationConfig
  ) {}

  setPhysics(physics: PhysicsWorld) {
    this.physics = physics;
  }
  reportPhysicsFailure() {
    this.physicsFailed = true;
    if (this.hud) this.hud.status.textContent = 'Driving physics could not start. Reload to retry.';
  }

  enter() {
    const { camera, canvas, input } = this.o;
    this.savedPosition.copy(camera.position);
    this.savedRotation.copy(camera.quaternion);
    if (this.surveyRocks) camera.position.set(valleyBase.x, VALLEY_START_HEIGHT, valleyBase.z);
    this.spawn.copy(camera.position);
    this.hud = new RoverHUD(
      this.toggleCamera,
      this.recover,
      this.o.onPause,
      input.getIsTouchDevice()
    );
    this.hud.status.textContent = this.physicsFailed
      ? 'Driving physics could not start. Reload to retry.'
      : 'Preparing rover…';
    this.cab = false;
    this.cameraSnap = true;
    this.touchedOrbit = false;
    this.azimuth = DEFAULT_AZIMUTH;
    this.elevation = DEFAULT_ELEVATION;
    this.hudTime = 0;
    canvas.style.touchAction = 'none';
    canvas.addEventListener('pointerdown', this.onDown);
    canvas.addEventListener('pointermove', this.onMove);
    canvas.addEventListener('pointerleave', this.centerLook);
    window.addEventListener('blur', this.centerLook);
    canvas.addEventListener('lostpointercapture', this.onUp);
  }

  private onDown = (e: PointerEvent) => {
    if (this.cab || this.drag || e.button !== 0) return;
    this.o.canvas.setPointerCapture(e.pointerId);
    this.drag = { id: e.pointerId, x: e.clientX, y: e.clientY };
  };
  private onMove = (e: PointerEvent) => {
    if (this.cab) {
      if (!this.o.settings.cockpitLook || e.pointerType !== 'mouse') return;
      const { left, top, width, height } = this.o.canvas.getBoundingClientRect();
      if (width && height) {
        this.lookTarget.set(
          MathUtils.clamp((2 * (e.clientX - left)) / width - 1, -1, 1) * CAB_LOOK_LIMIT,
          MathUtils.clamp(1 - (2 * (e.clientY - top)) / height, -1, 1) * CAB_LOOK_LIMIT
        );
      }
      return;
    }
    if (this.drag?.id !== e.pointerId || !this.drag) return;
    this.azimuth -= (e.clientX - this.drag.x) * CAMERA.azimuthDrag;
    this.elevation = MathUtils.clamp(
      this.elevation + (e.clientY - this.drag.y) * CAMERA.elevationDrag,
      CAMERA.minElevation,
      CAMERA.maxElevation
    );
    this.drag.x = e.clientX;
    this.drag.y = e.clientY;
    this.touchedOrbit = true;
  };
  private onUp = () => {
    this.drag = undefined;
  };
  private centerLook = () => {
    this.lookTarget.set(0, 0);
  };
  private toggleCamera = () => {
    if (this.hunt && !this.hunt.driving) return;
    this.cab = !this.cab;
    this.centerLook();
    this.lookAngles.set(0, 0);
    this.cameraSnap = true;
    this.azimuth = CAMERA.azimuth;
    this.elevation = DEFAULT_ELEVATION;
    this.touchedOrbit = false;
    this.refreshCameraHint();
    this.model?.setDriverView(this.cab);
  };

  refreshCameraHint(): void {
    this.hud?.setCamera(this.cab, this.o.settings.cockpitLook);
  }

  private ground({ x, z }: GroundPoint) {
    return this.o.chunks.sampleVisibleGround(x, z, this.sample, 0)
      ? this.sample[TERRAIN_HEIGHT_INDEX]
      : null;
  }

  // Check the streamed collision surface before creating or recovering a body.
  // Also reject boulders and prefer a gentle patch directly around the driver.
  private findParking({ x, z }: GroundPoint) {
    if (!this.physics) return null;
    const world = this.physics.getWorld();
    world.updateSceneQueries();
    this.ray.dir = { x: 0, y: -1, z: 0 };
    let best: Vector3 | null = null,
      bestScore = Infinity;
    for (const [ox, oz] of PARKING_OFFSETS) {
      const point = { x: x + ox, z: z + oz };
      const support = this.parkingSupport(world, point);
      if (!support) continue;
      const score = support.high - support.low + PARKING.distancePenalty * Math.hypot(ox, oz);
      if (score < bestScore) {
        best = new Vector3(point.x, support.high + PARKING.height, point.z);
        bestScore = score;
      }
    }
    return best;
  }
  private parkingSupport(world: RAPIER.World, point: GroundPoint) {
    let low = Infinity;
    let high = -Infinity;
    for (const offset of SUPPORT_POINTS) {
      const x = point.x + offset.x;
      const z = point.z + offset.z;
      const h = this.ground({ x, z });
      if (h === null) return null;
      this.ray.origin = { x, y: h + PARKING.probeHeight, z };
      const hit = castEnvironmentRay(world, this.ray, 2 * PARKING.probeHeight, this.body);
      if (!hit || Math.abs(PARKING.probeHeight - hit.toi) > PARKING.tolerance) return null;
      const y = h + PARKING.probeHeight - hit.toi;
      low = Math.min(low, y);
      high = Math.max(high, y);
    }
    return { low, high };
  }

  private recover = () => {
    if (!this.body || (this.hunt && !this.hunt.driving)) return;
    const p = this.body.position;
    const parking = this.findParking(p) ?? (this.hunt ? null : this.findParking(this.spawn));
    if (!parking) return;
    this.forward.set(0, 0, -1).applyQuaternion(this.body.rotation);
    this.body.reset(parking, Math.atan2(-this.forward.x, -this.forward.z));
    this.spawn.copy(parking);
    this.cameraSnap = true;
  };

  private spawnRover(physics: PhysicsWorld, hud: RoverHUD, dt: number) {
    const { scene, chunks } = this.o;
    this.obstacles ??= new RoverRocks(physics.getWorld(), chunks, this.o.rocks);
    this.obstacles.update(this.spawn.x, this.spawn.z, dt);
    const park = this.findParking(this.spawn);
    if (!park) return;
    this.spawn.copy(park);
    this.body = new RoverBody(physics.getWorld(), park);
    physics.addPhysicsStepListener(this.body);
    this.model = new RoverModel(this.o.shadows);
    this.trail = new RoverTrail(chunks.sampleVisibleGround);
    scene.add(this.model.root, this.trail.root);
    if (this.surveyRocks) {
      this.hunt = new TreasureHunt(this.o, {
        rover: this.body,
        model: this.model,
        dashboard: hud,
        world: physics.getWorld(),
        config: this.surveyRocks,
      });
    } else this.o.shadows.setMovingCaster(this.model.root);
    hud.status.textContent = '';
    return this.body;
  }

  private applyControls(b: RoverBody, hud: RoverHUD, dt: number) {
    const { input } = this.o;
    const surfacePosition = this.hunt?.surfacePosition ?? b.position;
    this.obstacles?.update(surfacePosition.x, surfacePosition.z, dt);
    if (input.isKeyJustPressed('c')) this.toggleCamera();
    if (input.isKeyJustPressed('r')) this.recover();
    const held = (action: string, ...keys: string[]) =>
      hud.held(action) || keys.some((k) => input.isKeyPressed(k));
    const throttle =
      Number(held('drive', 'w', 'arrowup')) - Number(held('reverse', 's', 'arrowdown'));
    const steer = Number(held('left', 'a', 'arrowleft')) - Number(held('right', 'd', 'arrowright'));
    this.forward.set(0, 0, -1).applyQuaternion(b.rotation);
    const bearing = Math.atan2(this.forward.x, -this.forward.z);
    this.hunt?.update({ dt, bearing, forward: throttle, turn: steer });
    const driving = !this.hunt || this.hunt.driving;
    b.throttle = driving ? throttle : 0;
    b.steer = driving ? steer : 0;
    b.brake = !driving || held('brake', ' ');
    return { bearing, driving };
  }

  update(dt: number) {
    const { hud, physics } = this;
    if (!hud || !physics) return;
    const b = this.body ?? this.spawnRover(physics, hud, dt);
    if (!b) return;
    const { bearing, driving } = this.applyControls(b, hud, dt);
    const ground = this.ground(b.position);
    if (ground !== null && b.position.y < ground - 2) this.recover();
    this.model?.sync(b);
    this.trail?.update(b);
    if (this.hunt && !driving) {
      this.hunt.updateCamera(dt);
      this.cameraSnap = true;
    } else this.updateCamera(b, { bearing, dt }, physics.getWorld());
    this.hudTime -= dt;
    if (this.hudTime <= 0) {
      hud.update(b.speed, b.distance, MathUtils.radToDeg(bearing));
      this.model?.panel.update(b.speed, MathUtils.radToDeg(bearing), b.distance);
      this.hudTime = HUD_INTERVAL;
    }
    this.o.requestRender();
  }

  private updateCamera(
    b: RoverBody,
    { bearing, dt }: { bearing: number; dt: number },
    world: RAPIER.World
  ) {
    const cam = this.o.camera;
    if (this.cab) {
      this.cameraGoal
        .set(CAMERA.headX, CAMERA.headY, CAMERA.headZ)
        .applyQuaternion(b.rotation)
        .add(b.position);
      if (!this.o.settings.cockpitLook) this.centerLook();
      this.lookAngles.lerp(this.lookTarget, 1 - Math.exp(-CAMERA.lookResponse * dt));
      const yaw = this.lookAngles.x;
      const pitch = CAB_REST_PITCH + this.lookAngles.y;
      this.cameraTarget
        .set(Math.sin(yaw) * Math.cos(pitch), Math.sin(pitch), -Math.cos(yaw) * Math.cos(pitch))
        .applyQuaternion(b.rotation)
        .add(this.cameraGoal);
    } else {
      if (!this.drag && !this.touchedOrbit && Math.abs(b.speed) > CAMERA.minFollowSpeed)
        this.azimuth = MathUtils.damp(this.azimuth, CAMERA.followAzimuth, CAMERA.followDamping, dt);
      const distance = CAMERA.distance * Math.max(1, CAMERA.minAspect / cam.aspect);
      const az = this.azimuth - bearing;
      this.cameraTarget.copy(b.position);
      this.cameraTarget.y += CAMERA.targetHeight;
      this.cameraGoal
        .set(
          Math.sin(az) * Math.cos(this.elevation),
          Math.sin(this.elevation),
          Math.cos(az) * Math.cos(this.elevation)
        )
        .multiplyScalar(distance)
        .add(this.cameraTarget);
      // Shorten the boom at hills or boulders instead of putting the camera inside them.
      const dir = this.forward.copy(this.cameraGoal).sub(this.cameraTarget).normalize();
      this.ray.origin = this.cameraTarget;
      this.ray.dir = dir;
      const hit = castEnvironmentRay(world, this.ray, distance, b);
      if (hit)
        this.cameraGoal
          .copy(this.cameraTarget)
          .addScaledVector(dir, Math.max(CAMERA.minDistance, hit.toi - CAMERA.hitMargin));
    }
    cam.position.lerp(
      this.cameraGoal,
      this.cab || this.cameraSnap ? 1 : 1 - Math.exp(-CAMERA.positionResponse * dt)
    );
    const floor = this.ground(cam.position);
    if (floor !== null) cam.position.y = Math.max(cam.position.y, floor + CAMERA.clearance);
    cam.lookAt(this.cameraTarget);
    this.cameraSnap = false;
  }

  exit() {
    const { canvas, camera } = this.o;
    if (this.drag && canvas.hasPointerCapture(this.drag.id))
      canvas.releasePointerCapture(this.drag.id);
    this.drag = undefined;
    canvas.removeEventListener('pointerdown', this.onDown);
    canvas.removeEventListener('pointermove', this.onMove);
    canvas.removeEventListener('pointerleave', this.centerLook);
    window.removeEventListener('blur', this.centerLook);
    canvas.removeEventListener('lostpointercapture', this.onUp);
    canvas.style.removeProperty('touch-action');
    this.hunt?.dispose();
    this.hunt = undefined;
    if (this.body) {
      this.physics?.removePhysicsStepListener(this.body);
      this.body.dispose();
    }
    this.obstacles?.dispose();
    this.o.shadows.setMovingCaster(null);
    this.model?.dispose();
    this.trail?.dispose();
    this.trail = undefined;
    this.hud?.dispose();
    this.body = undefined;
    this.obstacles = undefined;
    this.model = undefined;
    this.hud = undefined;
    camera.position.copy(this.savedPosition);
    camera.quaternion.copy(this.savedRotation);
    this.o.requestRender();
  }
}
