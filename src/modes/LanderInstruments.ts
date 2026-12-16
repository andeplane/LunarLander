import * as THREE from 'three';
import { DEFAULT_PLANET_RADIUS } from '../core/EngineSettings';
import { bearingRelativeToHeading } from '../lander/bearing';
import { LANDER_CONFIG } from '../lander/config';
import type { LanderBody } from '../lander/LanderBody';
import type { PadSearchResult } from '../lander/padSearch';
import type { LanderHudData, LanderPhase } from '../lander/types';
import type { LanderComponents } from './LanderComponents';

/** Reuse scratch space while projecting the pad and updating cockpit instruments. */
export class LanderInstruments {
  private readonly vec = new THREE.Vector3();
  private readonly vec2 = new THREE.Vector3();
  private readonly hudData: LanderHudData = {
    phase: 'briefing',
    altitudeAGL: null,
    verticalSpeed: 0,
    driftSpeed: 0,
    driftDirection: 0,
    throttle: 0,
    hoverThrottle: 0.45,
    hoverHold: false,
    hoverHoldUsed: false,
    fuelFraction: 1,
    fuelBurnTimeS: null,
    pitchDeg: 0,
    rollDeg: 0,
    padDistance: 0,
    padScreen: null,
    padBearing: 0,
    readiness: null,
    slopeWarning: false,
  };
  private readonly pitchRoll = { pitch: 0, roll: 0 };

  selectMission(): void {
    this.hudData.phase = 'select';
  }

  update(
    parts: LanderComponents,
    phase: LanderPhase,
    pad: PadSearchResult,
    camera: THREE.PerspectiveCamera
  ): void {
    const { body, hud, markers, sampler, touchControls } = parts;
    if (!body || !hud) return;
    const engine = body.getEngine();
    body.getVelocity(this.vec2);
    const velocity = this.vec2;

    // Impact reticle (flying only, when meaningful descent exists)
    if (phase === 'flying' && sampler && velocity.y < -0.5) {
      markers?.updateImpactReticle(body.rig.position, velocity, (x, z) => sampler.heightAt(x, z));
    } else {
      markers?.hideImpactReticle();
    }

    // Touch UI live state
    touchControls?.setHoverThrottle(body.getHoverThrottle());
    touchControls?.setHoverHoldActive(engine.isHoverHold());

    // --- HUD data ---
    const data = this.hudData;
    data.phase = phase;
    data.altitudeAGL = body.raycastAltitudeAGL();
    data.verticalSpeed = velocity.y;
    data.driftSpeed = Math.hypot(velocity.x, velocity.z);

    const heading = body.getHeading();
    // Drift direction relative to the nose: 0 = toward lander-forward
    data.driftDirection = bearingRelativeToHeading(velocity.x, velocity.z, heading);

    // Show what the engine is actually doing (full-thrust punch and
    // hover-hold included), not just the lever position
    data.throttle = phase === 'flying' ? body.getEffectiveThrottle() : engine.getLever();
    data.hoverThrottle = body.getHoverThrottle();
    data.hoverHold = engine.isHoverHold();
    data.hoverHoldUsed = engine.wasHoverHoldUsed();
    data.fuelFraction = engine.getFuelFraction();
    // Burn time from the throttle actually burning fuel (data.throttle is the
    // effective throttle while flying), not the lever - under hover-hold or a
    // full-thrust punch the lever can read 0% while the tank is draining.
    data.fuelBurnTimeS =
      data.throttle > 0.01
        ? engine.getFuelKg() / (data.throttle * LANDER_CONFIG.maxBurnRate)
        : null;

    body.getPitchRollDeg(this.pitchRoll);
    data.pitchDeg = this.pitchRoll.pitch;
    data.rollDeg = this.pitchRoll.roll;

    this.projectPad(pad, camera, heading);
    this.updateReadiness(parts, body, phase);
    hud.update(data);
  }

  private projectPad(pad: PadSearchResult, camera: THREE.PerspectiveCamera, heading: number) {
    const data = this.hudData;
    // Pad projection: use the visually-curved position (terrain drops by
    // d²/2R relative to the camera — ADR-0003 §3)
    const dx = pad.x - camera.position.x;
    const dz = pad.z - camera.position.z;
    const distSq = dx * dx + dz * dz;
    const curvatureDrop = distSq / (2 * DEFAULT_PLANET_RADIUS);
    this.vec.set(pad.x, pad.y - curvatureDrop, pad.z);
    data.padDistance = Math.sqrt(distSq);
    this.vec.project(camera);
    if (this.vec.z < 1) {
      data.padScreen = {
        x: this.vec.x,
        y: this.vec.y,
        onScreen: Math.abs(this.vec.x) <= 1 && Math.abs(this.vec.y) <= 1,
      };
    } else {
      data.padScreen = null;
    }
    data.padBearing = bearingRelativeToHeading(dx, dz, heading);
  }
  private updateReadiness({ sampler }: LanderComponents, body: LanderBody, phase: LanderPhase) {
    const data = this.hudData;
    const velocity = this.vec2;
    // Readiness pips below the reveal altitude
    const cfg = LANDER_CONFIG.touchdown;
    if (
      data.altitudeAGL !== null &&
      data.altitudeAGL < LANDER_CONFIG.hud.readinessRevealAGL &&
      phase === 'flying'
    ) {
      data.readiness = {
        vspeed: -velocity.y <= cfg.goodVSpeed,
        drift: data.driftSpeed <= cfg.goodDrift,
        tilt: body.getTiltDeg() <= cfg.goodTiltDeg,
      };
      data.slopeWarning =
        sampler !== null &&
        sampler.slopeAt(body.rig.position.x, body.rig.position.z) > cfg.goodSlopeDeg;
    } else {
      data.readiness = null;
      data.slopeWarning = false;
    }
  }
}
