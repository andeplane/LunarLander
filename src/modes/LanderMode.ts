/**
 * The Lunar Lander game mode (ADR-0001..0004).
 *
 * Orchestrates: mission generation (seeded pad search on deterministic
 * terrain), the physics lander (angle-mode assisted control), cockpit/belly
 * cameras, in-world markers, HUD + screens, touchdown grading and scoring.
 */
import * as THREE from 'three';
import { LANDER_CONFIG } from '../lander/config';
import { getMissionBest, recordMissionResult } from '../lander/highscores';
import type { LanderStepSample } from '../lander/LanderBody';
import { missionParamsForIndex } from '../lander/mission';
import { type PadSearchResult, siteQualityAt } from '../lander/padSearch';
import { gradeLanding, scoreLanding } from '../lander/scoring';
import type { LanderPhase, MissionParams, TouchdownStats } from '../lander/types';
import type { BallManager } from '../physics/BallManager';
import type { PhysicsWorld } from '../physics/PhysicsWorld';
import { LanderComponents } from './LanderComponents';
import { LanderInstruments } from './LanderInstruments';
import type { LanderOptions } from './LanderOptions';
import type { GameMode } from './ModeManager';
import { planApproach } from './planApproach';

const TIP_OVER_DEG = 60;
const AFTERMATH_SECONDS = 3.5;
const EXPLORE_FOV = 70;

type CameraMode = 'cockpit' | 'belly' | 'orbit';
const CAMERA_CYCLE: readonly CameraMode[] = ['cockpit', 'belly', 'orbit'];

/** Orbit camera limits (external chase view + crash aftermath). */
const ORBIT_MIN_DIST = 6;
const ORBIT_MAX_DIST = 60;
const ORBIT_DEFAULT_DIST = 16;
const ORBIT_DEFAULT_PITCH = 0.35;
const ORBIT_MIN_PITCH = -0.35; // rad, slightly below the lander's horizon
const ORBIT_MAX_PITCH = 1.45;
const ORBIT_DRAG_SENS = 0.005; // rad per pixel
/** The orbit camera never dips closer than this to the terrain. */
const ORBIT_TERRAIN_CLEARANCE = 2.5;

export class LanderMode implements GameMode {
  private readonly camera;
  private readonly audio;
  private readonly parts: LanderComponents;
  private readonly instruments = new LanderInstruments();
  private physicsWorld: PhysicsWorld | null = null;
  private ballManager: BallManager | null = null;

  /** Leg contact seen on the previous physics step (touchdown thud edge). */
  private legsWereDown = false;

  private active = false;
  private phase: LanderPhase = 'briefing';
  private missionIndex = 0;
  private mission: MissionParams | null = null;
  private pad: PadSearchResult | null = null;
  private elapsed = 0;
  private terrainReady = false;

  // Camera state
  private cameraMode: CameraMode = 'cockpit';
  /** Any external view (belly/orbit) was used — blocks the instruments bonus */
  private usedExternalCam = false;
  private glanceBlend = 0; // 0..1, V key eases toward 1
  // Orbit camera (mouse-driven, lander-centred); also the crash aftermath shot
  private orbitYaw = 0;
  private orbitPitch = ORBIT_DEFAULT_PITCH;
  private orbitDist = ORBIT_DEFAULT_DIST;
  private orbitDragging = false;
  private lastPointerX = 0;
  private lastPointerY = 0;

  // Touchdown grading window (ADR-0004 §2)
  private windowOpen = false;
  private worstVSpeed = 0;
  private worstDrift = 0;
  private worstTilt = 0;
  private crashReason: string | null = null;
  // Cockpit camera feel: engine vibration clock and touchdown jolt envelope
  private shakeTime = 0;
  private jolt = 0;
  private restTime = 0;
  private aftermathTime = 0;

  // Scratch
  private readonly vec = new THREE.Vector3();
  private readonly quat = new THREE.Quaternion();
  private readonly eyeQuatOffset = new THREE.Quaternion();
  private readonly shakeEuler = new THREE.Euler(0, 0, 0, 'YXZ');

  /** Space is full thrust while flying — never page scroll / button click. */
  private readonly onFlightKeydown = (e: KeyboardEvent): void => {
    if (e.key === ' ' && this.phase === 'flying') {
      e.preventDefault();
    }
    if (e.key === 'm' || e.key === 'M') {
      // A key press is a user gesture, so this also unlocks audio
      this.audio.unlock();
      this.audio.toggleMuted();
    }
  };

  private orbitCameraActive(): boolean {
    return (
      this.cameraMode === 'orbit' ||
      this.phase === 'crashed' ||
      (this.phase === 'debrief' && this.aftermathTime > 0)
    );
  }

  private readonly onPointerDown = (e: PointerEvent): void => {
    if (e.button !== 0 || !this.orbitCameraActive()) return;
    // Buttons, overlays and the touch flight controls own their pointers
    if (
      (e.target as HTMLElement | null)?.closest('button, .lander-screen, .lander-touch-controls')
    ) {
      return;
    }
    this.orbitDragging = true;
    this.lastPointerX = e.clientX;
    this.lastPointerY = e.clientY;
  };

  private readonly onPointerMove = (e: PointerEvent): void => {
    if (!this.orbitDragging) return;
    if (e.pointerType === 'mouse' && (e.buttons & 1) === 0) {
      // pointerup was lost (released off-window): end the drag
      this.orbitDragging = false;
      return;
    }
    const dx = e.clientX - this.lastPointerX;
    const dy = e.clientY - this.lastPointerY;
    this.lastPointerX = e.clientX;
    this.lastPointerY = e.clientY;
    this.orbitYaw -= dx * ORBIT_DRAG_SENS;
    this.orbitPitch = Math.min(
      Math.max(this.orbitPitch + dy * ORBIT_DRAG_SENS, ORBIT_MIN_PITCH),
      ORBIT_MAX_PITCH
    );
    this.options.requestRender();
  };

  private readonly onPointerUp = (): void => {
    this.orbitDragging = false;
  };

  private readonly onWheel = (e: WheelEvent): void => {
    if (!this.orbitCameraActive()) return;
    this.orbitDist = Math.min(
      Math.max(this.orbitDist * Math.exp(e.deltaY * 0.0015), ORBIT_MIN_DIST),
      ORBIT_MAX_DIST
    );
    this.options.requestRender();
  };

  constructor(private readonly options: LanderOptions) {
    this.camera = options.camera;
    this.audio = options.audio;
    this.parts = new LanderComponents(options, {
      screens: {
        onSelectMission: (index) => this.startMission(index),
        onSelectMenu: () => this.options.onExitToMenu(),
        onLaunch: () => this.launch(),
        onRetry: () => this.startMission(this.missionIndex),
        onNextMission: () => this.startMission(this.missionIndex + 1),
        onDebriefMenu: () => this.showMissionSelect(),
      },
      onStep: (sample) => this.onPhysicsStepSample(sample),
      onSync: () => this.syncCamera(),
    });
  }
  /** Late injection: physics arrives after async Rapier init. */
  setPhysics(physicsWorld: PhysicsWorld, ballManager: BallManager): void {
    this.physicsWorld = physicsWorld;
    this.ballManager = ballManager;
  }

  // ---- GameMode ----

  private listenForFlightInput(): void {
    window.addEventListener('keydown', this.onFlightKeydown);
    window.addEventListener('pointerdown', this.onPointerDown);
    window.addEventListener('pointermove', this.onPointerMove);
    window.addEventListener('pointerup', this.onPointerUp);
    window.addEventListener('pointercancel', this.onPointerUp);
    window.addEventListener('wheel', this.onWheel, { passive: true });
  }

  enter(): void {
    this.active = true;
    this.parts.ensure(this.physicsWorld);

    // Stray Explore balls must not collide with the lander
    this.ballManager?.removeAllBalls();

    this.camera.fov = LANDER_CONFIG.cockpitFov;
    this.camera.updateProjectionMatrix();

    if (this.parts.body && this.physicsWorld) {
      this.physicsWorld.addPhysicsStepListener(this.parts.body);
    }

    this.listenForFlightInput();
    this.showMissionSelect();
  }

  private stopFlightInput(): void {
    window.removeEventListener('keydown', this.onFlightKeydown);
    window.removeEventListener('pointerdown', this.onPointerDown);
    window.removeEventListener('pointermove', this.onPointerMove);
    window.removeEventListener('pointerup', this.onPointerUp);
    window.removeEventListener('pointercancel', this.onPointerUp);
    window.removeEventListener('wheel', this.onWheel);
    this.orbitDragging = false;
  }

  exit(): void {
    this.active = false;
    this.stopFlightInput();
    if (this.parts.body && this.physicsWorld) {
      this.physicsWorld.removePhysicsStepListener(this.parts.body);
    }
    this.parts.body?.despawn();
    if (this.parts.body) {
      this.options.scene.remove(this.parts.body.rig);
    }
    this.audio.silence();
    this.parts.markers?.hidePad();
    this.parts.markers?.hideImpactReticle();
    this.parts.hud?.hide();
    this.parts.screens?.hideAll();
    this.parts.touchControls?.setVisible(false);
    this.parts.controls.reset();

    this.camera.fov = EXPLORE_FOV;
    this.camera.updateProjectionMatrix();
  }

  update(deltaTime: number): void {
    if (!this.active) return;

    // Render-on-demand: markers pulse and physics interpolates every frame
    this.options.requestRender();
    this.elapsed += deltaTime;

    this.parts.controls.captureFrameInput();

    // Touch pause button (no Esc on phones): only meaningful while flying
    if (this.parts.controls.consumePause() && this.phase === 'flying') {
      this.options.onPause();
      return;
    }

    if (this.phase === 'select') {
      // Nothing to fly yet; the selector owns the screen
      this.parts.controls.consumeRestart();
      this.parts.controls.consumeCameraCycle();
      return;
    }

    if (this.parts.controls.consumeRestart()) {
      this.startMission(this.missionIndex);
      return;
    }
    if (this.parts.controls.consumeCameraCycle() && this.phase === 'flying') {
      const next = CAMERA_CYCLE[(CAMERA_CYCLE.indexOf(this.cameraMode) + 1) % CAMERA_CYCLE.length];
      this.setCameraMode(next);
    }

    this.updateCameraFeel(deltaTime);
    if (this.phase === 'briefing') {
      this.updateBriefing();
    } else if (this.phase === 'crashed') {
      this.aftermathTime += deltaTime;
      if (this.aftermathTime >= AFTERMATH_SECONDS) {
        this.finishCrash();
      }
    }

    // Markers + HUD track the live state every frame
    this.parts.markers?.updateBeacon(this.elapsed, this.camera.position);
    this.updateMarkersAndHud();
    this.updateAudio();

    // Physics may be idle (frozen body) — camera still needs syncing when
    // something else (glance/camera cycle) changed
    this.syncCamera();
  }

  private updateCameraFeel(deltaTime: number) {
    // Camera feel clocks: vibration phase advances only while flying; the
    // touchdown jolt decays over ~0.4 s
    if (this.phase === 'flying') this.shakeTime += deltaTime;
    this.jolt = Math.max(0, this.jolt - deltaTime * 2.5);

    // Glance (V): ease extra down-pitch in and out
    const glanceTarget =
      this.options.inputManager.isKeyPressed('v') || this.parts.controls.isGlanceHeld() ? 1 : 0;
    const glanceRate = 4 * deltaTime;
    this.glanceBlend +=
      Math.sign(glanceTarget - this.glanceBlend) *
      Math.min(Math.abs(glanceTarget - this.glanceBlend), glanceRate);
  }

  // ---- Mission flow ----

  /** Mission selector: no craft in play, HUD hidden, world stays visible. */
  private showMissionSelect(): void {
    if (!this.parts.screens) return;
    this.phase = 'select';
    this.instruments.selectMission();
    this.parts.controls.reset();
    this.orbitDragging = false;
    this.cameraMode = 'cockpit';
    // Remove the (possibly wrecked) craft so it doesn't keep simulating
    // behind the selector; startMission() re-spawns it
    this.parts.body?.despawn();
    this.parts.visuals?.setExteriorVisible(false);
    this.audio.silence();
    this.parts.hud?.hide();
    this.parts.touchControls?.setVisible(false);
    this.parts.markers?.hidePad();
    this.parts.markers?.hideImpactReticle();
    this.parts.screens.showMissionSelect();
  }

  private resetFlightState(): void {
    this.phase = 'briefing';
    this.terrainReady = false;
    this.cameraMode = 'cockpit';
    this.usedExternalCam = false;
    this.orbitDragging = false;
    this.legsWereDown = false;
    this.audio.silence();
    this.glanceBlend = 0;
    this.windowOpen = false;
    this.worstVSpeed = 0;
    this.worstDrift = 0;
    this.worstTilt = 0;
    this.crashReason = null;
    this.jolt = 0;
    this.restTime = 0;
    this.aftermathTime = 0;
    this.elapsed = 0;
    this.parts.controls.reset();
  }

  private startMission(index: number): void {
    if (!this.parts.sampler || !this.parts.markers || !this.parts.screens) return;
    // Physics not ready yet: stay in a briefing-like limbo; enter() retries
    // via updateBriefing() polling for the craft
    this.parts.ensure(this.physicsWorld);

    this.missionIndex = index;
    this.mission = missionParamsForIndex(index);
    this.resetFlightState();
    this.parts.screens.hideAll();
    this.parts.markers.hideImpactReticle();
    this.parts.hud?.show();
    this.parts.touchControls?.setVisible(true);

    const { pad, spawnX, spawnY, spawnZ, velocity, yawHeading, fuelKg } = planApproach(
      index,
      this.mission,
      this.parts.sampler,
      this.options
    );
    this.pad = pad;
    this.parts.markers.setPad(
      pad.x,
      pad.y,
      pad.z,
      this.mission.padRadius,
      this.mission.padMultiplier
    );

    if (this.parts.body) {
      this.parts.body.spawn({
        position: new THREE.Vector3(spawnX, spawnY, spawnZ),
        yawHeading,
        velocity,
        fuelCapacityKg: fuelKg,
      });
      if (!this.parts.body.rig.parent) {
        this.options.scene.add(this.parts.body.rig);
      }
    }

    // Teleport the camera to the cockpit now — streaming and terrain
    // colliders build around the spawn during the briefing screen
    this.syncCamera();

    this.parts.screens.showBriefing(index, {
      preparingTerrain: true,
      fuelKg: Math.round(fuelKg),
      padDistanceM: Math.round(this.mission.spawnDistance),
      padMultiplier: this.mission.padMultiplier,
    });
  }

  /** Briefing phase: wait until physics + a collider under the spawn exist. */
  private updateBriefing(): void {
    if (!this.parts.body) {
      // Rapier finished initializing after enter()
      this.parts.ensure(this.physicsWorld);
      if (this.parts.body && this.physicsWorld) {
        this.physicsWorld.addPhysicsStepListener(this.parts.body);
        this.startMission(this.missionIndex);
      }
      return;
    }
    if (!this.terrainReady) {
      const agl = this.parts.body.raycastAltitudeAGL();
      if (agl !== null && agl > 0) {
        this.terrainReady = true;
        this.parts.screens?.updateBriefing({ preparingTerrain: false });
      }
    }
  }

  private launch(): void {
    if (!this.terrainReady || !this.parts.body || this.phase !== 'briefing') return;
    this.parts.screens?.hideAll();
    this.phase = 'flying';
    // LAUNCH is a click/Enter: the gesture browsers need to start audio
    this.audio.unlock();
    this.parts.body.launch();
  }

  // ---- Touchdown grading (runs on the fixed physics step) ----

  private onPhysicsStepSample(sample: LanderStepSample): void {
    if (this.phase !== 'flying') return;

    // Immediate crash conditions
    if (sample.bodyContact || sample.tiltDeg > TIP_OVER_DEG) {
      this.beginCrash(
        sample.bodyContact
          ? `Hull struck the surface at ${sample.impactVerticalSpeed.toFixed(1)} m/s`
          : `Tipped over — ${sample.tiltDeg.toFixed(0)}° from upright`
      );
      return;
    }

    const legsDown = sample.legContactCount > 0;
    if (legsDown && !this.legsWereDown) {
      this.audio.touchdown(sample.impactVerticalSpeed);
      // Camera jolt scaled by impact speed (a perfect 1 m/s touchdown is a
      // nudge, a 3 m/s 'good' limit landing is a proper thump)
      this.jolt = Math.min(1, Math.max(0, sample.impactVerticalSpeed) / 3);
    }
    this.legsWereDown = legsDown;

    this.trackTouchdown(sample, legsDown);
  }

  private trackTouchdown(sample: LanderStepSample, legsDown: boolean) {
    if (legsDown) {
      this.windowOpen = true;
      this.worstVSpeed = Math.max(this.worstVSpeed, sample.impactVerticalSpeed);
      this.worstDrift = Math.max(this.worstDrift, sample.impactDriftSpeed);
    }
    if (!this.windowOpen) return;
    this.worstTilt = Math.max(this.worstTilt, sample.tiltDeg);

    // Rest detection: any leg down + a full second of near-zero speed.
    // (On rough heightfield terrain the craft legitimately rests on 2–3
    // feet; requiring more would leave landed craft waiting forever.
    // A perched/wedged rest still grades — tilt exposes it.)
    if (sample.legContactCount >= 1 && sample.speed < LANDER_CONFIG.touchdown.restSpeed) {
      this.restTime += sample.dt;
      if (this.restTime >= LANDER_CONFIG.touchdown.stabilityTimeS) {
        this.evaluateLanding();
      }
    } else {
      this.restTime = 0;
    }
  }

  private buildStats({
    bodyContact,
    tippedOver,
  }: Pick<TouchdownStats, 'bodyContact' | 'tippedOver'>): TouchdownStats {
    const body = this.parts.body;
    const sampler = this.parts.sampler;
    const pad = this.pad;
    const x = body ? body.rig.position.x : 0;
    const z = body ? body.rig.position.z : 0;
    const padDist = pad ? Math.hypot(x - pad.x, z - pad.z) : Infinity;
    const onPad = this.mission !== null && padDist <= this.mission.padRadius;
    return {
      maxVerticalSpeed: this.worstVSpeed,
      maxDriftSpeed: this.worstDrift,
      maxTiltDeg: this.worstTilt,
      slopeDeg: sampler ? sampler.slopeAt(x, z) : 0,
      distanceToPadCenter: padDist,
      onPad,
      siteQuality: sampler ? siteQualityAt(sampler, x, z) : 0,
      fuelFraction: body ? body.getEngine().getFuelFraction() : 0,
      usedHoverHold: body ? body.getEngine().wasHoverHoldUsed() : false,
      usedBellyCam: this.usedExternalCam,
      bodyContact,
      tippedOver,
    };
  }

  private evaluateLanding(): void {
    if (!this.mission) return;
    const stats = this.buildStats({ bodyContact: false, tippedOver: false });
    const grade = gradeLanding(stats);
    if (grade === 'crash') {
      const limits = LANDER_CONFIG.touchdown;
      const causes: string[] = [];
      if (stats.maxVerticalSpeed > limits.hardFactor * limits.goodVSpeed) {
        causes.push(`came down at ${stats.maxVerticalSpeed.toFixed(1)} m/s`);
      }
      if (stats.maxDriftSpeed > limits.hardFactor * limits.goodDrift) {
        causes.push(`drifting ${stats.maxDriftSpeed.toFixed(1)} m/s sideways`);
      }
      if (stats.maxTiltDeg > limits.hardFactor * limits.goodTiltDeg) {
        causes.push(`tilted ${stats.maxTiltDeg.toFixed(0)}°`);
      }
      const detail = causes.length > 0 ? causes.join(', ') : 'impact beyond limits';
      this.beginCrash(`Landing gear collapsed — ${detail}`);
      return;
    }
    this.phase = 'landed';
    this.showDebrief(stats);
  }

  private beginCrash(reason: string): void {
    console.log(`[Lander] Crash: ${reason}`);
    this.crashReason = reason;
    this.phase = 'crashed';
    this.aftermathTime = 0;
    this.audio.crash();
    // Detach the camera: the aftermath is the orbit view, seeded from
    // behind the craft so the wreck sits centre-frame. The orbit camera is
    // terrain-clamped, so a belly/cockpit view never ends up underground.
    if (this.cameraMode !== 'orbit') this.seedOrbitBehindCraft();
  }

  private finishCrash(): void {
    if (this.phase !== 'crashed' || !this.mission) return;
    const stats = this.buildStats({ bodyContact: true, tippedOver: this.worstTilt > TIP_OVER_DEG });
    this.phase = 'debrief';
    this.showDebrief(stats);
  }

  private showDebrief(stats: TouchdownStats): void {
    if (!this.mission || !this.parts.screens) return;
    const score = scoreLanding(stats, this.mission);
    const best = getMissionBest(this.missionIndex);
    const isNewBest =
      score.grade !== 'crash' && recordMissionResult(this.missionIndex, score.total, score.stars);
    this.phase = 'debrief';
    this.parts.screens.showDebrief({
      score,
      stats,
      missionIndex: this.missionIndex,
      bestScore: best?.score ?? null,
      bestStars: best?.stars ?? null,
      isNewBest,
      crashReason: score.grade === 'crash' ? this.crashReason : null,
    });
  }

  // ---- Audio ----

  /** Engine rumble follows effective throttle; RCS hiss follows attitude input. */
  private updateAudio(): void {
    if (this.phase !== 'flying' || !this.parts.body) {
      this.audio.update(0, 0);
      return;
    }
    const cmd = this.parts.controls.getAttitudeCommand();
    const rcs = Math.min(1, Math.hypot(cmd.tiltX, cmd.tiltY) + Math.abs(cmd.yaw));
    this.audio.update(this.parts.body.getEffectiveThrottle(), rcs);
  }

  // ---- Camera & HUD ----

  private setCameraMode(mode: CameraMode): void {
    if (mode === this.cameraMode) return;
    this.cameraMode = mode;
    if (mode !== 'cockpit') this.usedExternalCam = true;
    if (mode === 'orbit') this.seedOrbitBehindCraft();
  }

  /** Default orbit framing: behind the craft, looking along its heading. */
  private seedOrbitBehindCraft(): void {
    if (!this.parts.body) return;
    this.orbitYaw = this.parts.body.getHeading() + Math.PI;
    this.orbitPitch = ORBIT_DEFAULT_PITCH;
    this.orbitDist = ORBIT_DEFAULT_DIST;
  }

  /** Lander-centred orbit camera: mouse drag orbits, wheel zooms. */
  private syncOrbitCamera(): void {
    if (!this.parts.body) return;
    const target = this.parts.body.rig.position;
    const cosP = Math.cos(this.orbitPitch);
    // Yaw 0 looks along -Z (the heading-0 forward); yaw = heading + π
    // therefore places the camera behind the craft
    this.vec.set(
      -Math.sin(this.orbitYaw) * cosP,
      Math.sin(this.orbitPitch),
      -Math.cos(this.orbitYaw) * cosP
    );
    this.camera.position.copy(target).addScaledVector(this.vec, this.orbitDist);
    if (this.parts.sampler) {
      const floor =
        this.parts.sampler.heightAt(this.camera.position.x, this.camera.position.z) +
        ORBIT_TERRAIN_CLEARANCE;
      if (this.camera.position.y < floor) this.camera.position.y = floor;
    }
    this.camera.lookAt(target);
  }

  /** Copy the interpolated rig transform into the scene-root camera. */
  private syncCamera(): void {
    if (!this.active || !this.parts.body || this.phase === 'select') return;

    // Cockpit and belly cameras sit inside the model's hull/descent stage
    // (bloomed white walls otherwise) — only the orbit camera shows it
    this.parts.visuals?.setExteriorVisible(this.orbitCameraActive());

    if (this.orbitCameraActive()) {
      this.syncOrbitCamera();
      return;
    }

    const rig = this.parts.body.rig;
    if (this.cameraMode === 'belly') {
      // Under the hull, looking straight down, heading-aligned
      this.vec.set(0, -LANDER_CONFIG.bodyHalfExtents.y - 0.25, 0).applyQuaternion(rig.quaternion);
      this.camera.position.copy(rig.position).add(this.vec);
      this.quat.setFromEuler(new THREE.Euler(-Math.PI / 2, this.parts.body.getHeading(), 0, 'YXZ'));
      this.camera.quaternion.copy(this.quat);
    } else {
      const eye = LANDER_CONFIG.eyeOffset;
      this.vec.set(eye.x, eye.y, eye.z).applyQuaternion(rig.quaternion);
      this.camera.position.copy(rig.position).add(this.vec);
      const pitch = -LANDER_CONFIG.cockpitViewPitchRad - this.glanceBlend * 0.85;
      this.eyeQuatOffset.setFromAxisAngle(AXIS_X, pitch);
      this.camera.quaternion.copy(rig.quaternion).multiply(this.eyeQuatOffset);
      this.applyCockpitFeel();
    }
  }

  /**
   * Sell the engine from inside the cockpit: a small high-frequency
   * rotational vibration proportional to effective throttle (~0.2° at full
   * thrust), a short vertical thump on touchdown, and a 1.5° FOV widening at
   * full throttle. Applied after the rig transform so physics is untouched.
   */
  private applyCockpitFeel(): void {
    if (!this.parts.body) return;
    const throttle = this.phase === 'flying' ? this.parts.body.getEffectiveThrottle() : 0;
    const t = this.shakeTime;

    // Two incommensurate sines per axis read as noise, without allocations
    const nx = Math.sin(t * 31.0) * 0.6 + Math.sin(t * 17.3) * 0.4;
    const ny = Math.sin(t * 27.1) * 0.6 + Math.sin(t * 13.7) * 0.4;
    const amp = 0.0035 * throttle + 0.012 * this.jolt;
    if (amp > 0) {
      this.shakeEuler.set(nx * amp, ny * amp, 0);
      this.quat.setFromEuler(this.shakeEuler);
      this.camera.quaternion.multiply(this.quat);
    }
    if (this.jolt > 0) {
      // Seat drops then settles: damped half-sine on the up axis
      this.vec
        .set(0, -0.06 * this.jolt * Math.sin(this.jolt * Math.PI), 0)
        .applyQuaternion(this.parts.body.rig.quaternion);
      this.camera.position.add(this.vec);
    }

    const fov = LANDER_CONFIG.cockpitFov + 1.5 * throttle;
    if (Math.abs(this.camera.fov - fov) > 0.02) {
      this.camera.fov = fov;
      this.camera.updateProjectionMatrix();
    }
  }

  private updateMarkersAndHud(): void {
    if (!this.mission || !this.pad || this.phase === 'select') return;
    this.instruments.update(this.parts, this.phase, this.pad, this.camera);
  }

  dispose(): void {
    this.audio.dispose();
    this.parts.dispose();
  }
}

const AXIS_X = new THREE.Vector3(1, 0, 0);
