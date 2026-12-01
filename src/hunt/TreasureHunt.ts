import RAPIER from '@dimforge/rapier3d-compat';
import { type PerspectiveCamera, type Scene, Vector3 } from 'three';
import type { InputManager } from '../core/InputManager';
import { findLandingPad } from '../lander/padSearch';
import { rocksInArea } from '../lander/rockQuery';
import type { LanderAudio } from '../lander/LanderAudio';
import type { SunShadows } from '../rendering/SunShadows';
import { castEnvironmentRay, type RoverBody } from '../rover/RoverBody';
import type { RoverTrail } from '../rover/RoverTrail';
import type { DigSite } from '../terrain/Excavations';
import type { RoverHUD } from '../rover/RoverHUD';
import type { RoverModel } from '../rover/RoverModel';
import type { ChunkManager } from '../terrain/ChunkManager';
import { createHeightSampler } from '../terrain/heightSampler';
import type { RockGenerationConfig } from '../types';
import {
  cargoCapacity,
  distance,
  Expedition,
  minerals,
  survey,
  uncoverStrokes,
} from './Expedition';
import { FieldModels } from './FieldModels';
import { ShelterModels } from './ShelterModels';
import { valleyBase, valleyLandmarks } from './valleyLayout';
import { HuntHUD } from './HuntHUD';

interface HuntOptions {
  chunks: ChunkManager;
  shadows: SunShadows;
  audio: LanderAudio;
  input: InputManager;
  scene: Scene;
  camera: PerspectiveCamera;
}

export class TreasureHunt {
  private readonly mission: Expedition;
  private readonly field: FieldModels;
  private readonly hud: HuntHUD;
  private readonly shelter: ShelterModels;
  private insideShelter = false;
  private pulseIn = 2;
  private receiverStatus = '';
  private readonly home: Vector3;
  private readonly ground = new Float32Array(4);
  private pitch = 0;
  private readonly stationGaze = new Vector3(-0.05, 1.38, -1.45);
  private readonly gazeTarget = new Vector3();
  private readonly reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
  private readonly ray = new RAPIER.Ray({ x: 0, y: 0, z: 0 }, { x: 0, y: 0, z: -1 });
  private readonly stationColliders: RAPIER.Collider[] = [];
  private readonly sampler;
  private readonly rocks;
  private stride = 0;
  private swing = 0;
  private yaw = 0;
  private refresh = 0;

  constructor(
    private readonly o: HuntOptions,
    private readonly rover: RoverBody,
    private readonly model: RoverModel,
    private readonly trail: RoverTrail,
    private readonly dashboard: RoverHUD,
    private readonly world: RAPIER.World,
    config: RockGenerationConfig
  ) {
    this.home = rover.position.clone();
    const args = o.chunks.getBaseTerrainArgs();
    this.sampler = createHeightSampler(args);
    const { x, z } = valleyBase;
    this.rocks = rocksInArea(args, config, 0, x - 215, x + 215, z - 215, z + 215);
    const landmarks = valleyLandmarks(this.sampler, this.rocks);
    this.mission = Expedition.open(
      valleyBase,
      () => [
        ...this.ordinarySurvey(),
        { ...landmarks.destination, mineral: 'glass', strokes: 0, location: 'ground' },
      ],
      () => landmarks
    );
    this.receiverStatus = [
      'Three repeating clicks. Record their bearing, then cross the signal from another ridge.',
      'First bearing saved. Drive across that line and take a second reading.',
      'Both bearings are saved. Search where the dashed lines cross.',
    ][this.mission.story.bearings.length];
    this.hud = new HuntHUD(this.sampler.heightAt, () => o.audio.unlock());
    this.field = new FieldModels(x, z, this.surface, this.hud.map.canvas);
    // Lay out specimens and the hatch against untouched ground before restoring pits.
    this.field.setSites(this.mission, this.sampler.heightAt);
    this.shelter = new ShelterModels(this.mission.landmarks, this.sampler.heightAt);
    for (const site of this.mission.sites)
      if (site.strokes) o.chunks.setExcavationDepth(site, site.strokes * 0.32);
    for (const part of ['cable', 'hatch'] as const) {
      const strokes = this.mission.story[`${part}Strokes`];
      if (strokes) o.chunks.setExcavationDepth(this.mission.landmarks[part], strokes * 0.32);
    }
    o.scene.add(this.field.root, this.shelter.root);
    for (const spire of this.shelter.spires) {
      this.stationColliders.push(
        world.createCollider(
          RAPIER.ColliderDesc.cylinder(spire.halfHeight, spire.radius).setTranslation(
            spire.x,
            spire.y,
            spire.z
          )
        )
      );
    }
    for (const [position, radius, halfHeight] of [
      [this.field.habitat.position, 2.5, 1.4],
      [this.field.lander.group.position, 2.3, 1.8],
    ] as const) {
      const y = this.surface(position.x, position.z) + halfHeight;
      this.stationColliders.push(
        world.createCollider(
          RAPIER.ColliderDesc.cylinder(halfHeight, radius).setTranslation(position.x, y, position.z)
        )
      );
    }
    dashboard.root.classList.add('hunt-rover');
    this.enterBase();
  }

  private surface = (x: number, z: number) =>
    this.o.chunks.sampleVisibleGround(x, z, this.ground, 0)
      ? this.ground[3]
      : this.sampler.heightAt(x, z);

  private findSite = (x: number, z: number) => {
    const pad = findLandingPad({
      sampler: this.sampler,
      centerX: x,
      centerZ: z,
      searchRadius: 12,
      padRadius: 2,
      maxSlopeDeg: 25,
      maxHeightSpread: 1.4,
      rocks: this.rocks,
      blockingRockDiameter: 0.5,
      rng: Math.random,
    });
    return pad ?? { x, z };
  };

  private ordinarySurvey(rotation = 0) {
    const sites = survey(valleyBase, this.findSite, rotation);
    sites[0].mineral = 'xenotime';
    return sites;
  }

  private syncShelter() {
    this.model.root.visible = !this.insideShelter;
    this.shelter.sync({
      ...this.mission.story,
      inside: this.insideShelter,
      glassCollected: this.mission.sites.some(
        (site) => site.mineral === 'glass' && site.location !== 'ground'
      ),
    });
    this.dashboard.root.classList.toggle('hunt-shelter', this.insideShelter);
  }

  get walking() {
    return this.mission.phase === 'eva' && !this.insideShelter;
  }
  get view() {
    return this.insideShelter && this.mission.phase !== 'lost' ? 'shelter' : this.mission.phase;
  }
  get driving() {
    return this.mission.phase === 'drive';
  }
  get surfacePosition() {
    return this.mission.phase === 'eva' ? this.field.boots.position : this.rover.position;
  }

  private park(locked: boolean) {
    this.rover.throttle = this.rover.steer = 0;
    this.rover.brake = true;
    this.rover.chassis.setLinvel({ x: 0, y: 0, z: 0 }, true);
    this.rover.chassis.setAngvel({ x: 0, y: 0, z: 0 }, true);
    this.rover.chassis.lockTranslations(locked, true);
    this.rover.chassis.lockRotations(locked, true);
  }
  private enterBase() {
    this.dashboard.root.hidden = false;
    this.insideShelter = false;
    this.syncShelter();
    this.park(true);
    this.field.boots.visible = false;
    this.model.setOccupied(false);
    this.dashboard.root.classList.remove('hunt-eva');
    this.dashboard.root.classList.add('hunt-base');
    this.field.showVault(this.mission);
    this.o.shadows.setMovingCaster(null);
    this.hud.showBase(this.mission);
    this.stride = this.swing = 0;
    this.field.syncSamples(this.mission, this.model.root);
  }
  private board() {
    this.o.audio.unlock();
    this.mission.launch();
    this.field.showVault(this.mission);
    this.field.syncSamples(this.mission, this.model.root);
    this.park(false);
    this.field.boots.visible = false;
    this.model.setOccupied(true);
    this.o.shadows.setMovingCaster(this.model.root);
    this.dashboard.root.classList.remove('hunt-base', 'hunt-eva');
    this.dashboard.setWalking(false);
    this.hud.showField();
  }
  private leaveRover(bearing: number) {
    const p = this.rover.position;
    const boots = this.field.boots;
    this.yaw = bearing;
    this.pitch = 0;
    const x = p.x - 2 * Math.cos(bearing),
      z = p.z - 2 * Math.sin(bearing);
    boots.position.set(x, this.surface(x, z), z);
    boots.rotation.y = -bearing;
    boots.visible = true;
    this.model.setOccupied(false);
    this.park(true);
    this.mission.phase = 'eva';
    this.dashboard.root.classList.add('hunt-eva');
    this.dashboard.setWalking(true);
    this.o.shadows.setMovingCaster(this.field.boots);
  }

  lookBy(dx: number, dy: number) {
    this.yaw += dx * 0.0025;
    this.pitch = Math.max(-1.48, Math.min(1.48, this.pitch - dy * 0.0025));
  }

  private walk(dt: number, strafe: number, forward: number) {
    const boots = this.field.boots;
    boots.rotation.y = -this.yaw;
    this.swing = Math.max(0, this.swing - dt / 0.55);
    const magnitude = Math.hypot(forward, strafe);
    if (magnitude && !this.swing) {
      const step = Math.min(dt, 0.12) * 2.35;
      const sin = Math.sin(this.yaw),
        cos = Math.cos(this.yaw);
      const dx = (sin * forward + cos * strafe) / magnitude;
      const dz = (-cos * forward + sin * strafe) / magnitude;
      const x = boots.position.x + dx * step,
        z = boots.position.z + dz * step;
      this.ray.origin = { x: boots.position.x, y: boots.position.y + 0.65, z: boots.position.z };
      this.ray.dir = { x: dx, y: 0, z: dz };
      const clear = !castEnvironmentRay(this.world, this.ray, step + 0.22, this.rover);
      if (
        clear &&
        distance({ x, z }, this.rover.position) > 1.45 &&
        this.o.chunks.sampleVisibleGround(x, z, this.ground, 0)
      ) {
        boots.position.set(x, this.ground[3], z);
        this.stride += 8 * dt;
      }
    }
    boots.position.y = this.surface(boots.position.x, boots.position.z);
    this.field.animate(this.stride, !!magnitude, this.swing);
  }

  update(dt: number, bearing: number, forward: number, strafe: number) {
    const { mission, rover, hud } = this;
    const used = this.o.input.isKeyJustPressed('e') || hud.requested;
    hud.requested = false;
    const cacheAction = hud.cacheRequested || this.o.input.isKeyJustPressed('g');
    const takeBearing = hud.bearingRequested || this.o.input.isKeyJustPressed('f');
    const assay = hud.assayRequested;
    const bottle = hud.bottleRequested;
    hud.cacheRequested = hud.bearingRequested = hud.assayRequested = hud.bottleRequested = false;
    if (mission.phase === 'lost') {
      if (hud.returnRequested) {
        hud.returnRequested = false;
        mission.returnToStation();
        rover.reset(this.home);
        this.enterBase();
      }
      return;
    }
    if (!(this.insideShelter && mission.story.cacheInstalled) && mission.tick(dt)) {
      this.park(true);
      this.dashboard.root.hidden = true;
      hud.showLoss();
      return;
    }
    if (mission.phase === 'base') {
      if (assay || bottle) {
        if (assay) mission.assayGlass();
        if (bottle) mission.toggleBottle();
        this.field.syncSamples(mission, this.model.root);
        this.hud.showBase(mission);
        this.field.showVault(mission);
        return;
      }
      if (
        used &&
        this.o.chunks.sampleVisibleGround(rover.position.x, rover.position.z, this.ground, 0)
      ) {
        if (mission.sites.every((site) => site.mineral === 'glass' || site.location === 'base')) {
          for (const site of mission.sites)
            if (site.mineral !== 'glass' && site.strokes) this.excavate(site, 0);
          mission.refreshSurvey(this.ordinarySurvey(Math.random() * 2 * Math.PI));
          this.field.setSites(mission, (x, z) => this.sampler.heightAt(x, z));
        }
        this.board();
      }
      return;
    }

    if (mission.phase === 'drive' && !mission.story.visited) {
      this.pulseIn -= dt;
      if (takeBearing) this.receiverStatus = mission.recordBearing(rover.position);
      if (this.pulseIn <= 0 || takeBearing) {
        const strength = Math.max(0, 1 - distance(rover.position, mission.landmarks.cable) / 180);
        const source = mission.landmarks.cable;
        const direction = Math.atan2(source.x - rover.position.x, rover.position.z - source.z);
        const alignment = (1 + Math.cos(direction - bearing)) / 2;
        if (strength > 0) this.o.audio.surveySignal(strength * (0.3 + 0.7 * alignment));
        this.pulseIn = 5 + (1 - strength) * 6;
      }
    }
    if (this.o.input.isKeyJustPressed('m') && !this.insideShelter) hud.toggleMap();
    if (mission.phase === 'eva' && !this.insideShelter) this.walk(dt, strafe, forward);
    this.refresh -= dt;
    if (this.refresh > 0 && !used && !takeBearing && !cacheAction) return;
    this.refresh = 0.1;
    const outputs = this.insideShelter
      ? this.roomInteraction(used, cacheAction)
      : this.interaction(used, bearing);
    hud.update(mission, outputs.guidance, outputs.action, this.receiverStatus, this.insideShelter);
    if (!this.insideShelter)
      hud.map.draw(
        mission,
        this.surfacePosition,
        rover.position,
        this.driving ? bearing : this.yaw
      );
  }

  private roomInteraction(exit: boolean, service: boolean) {
    const mission = this.mission;
    const boots = this.field.boots.position;
    const canUnload = distance(this.rover.position, mission.landmarks.hatch) <= 14;
    let guidance =
      'The crew sketched the notch between the twin spires. Look for orange soil at their feet.';
    if (!mission.story.cacheInstalled) {
      if (!mission.bottlePacked)
        guidance += ' The oxygen rack needs a bottle from the field station.';
      else if (!canUnload)
        guidance = 'Park the rover within 14 m of the hatch to unload its oxygen bottle.';
    }
    if (service && !exit) {
      if (mission.story.cacheInstalled) mission.refillCache(boots);
      else if (canUnload) mission.installCache(boots);
      this.field.syncSamples(mission, this.model.root);
    }
    if (exit) {
      this.insideShelter = false;
      this.field.boots.visible = true;
      const target = mission.landmarks.destination;
      this.yaw = Math.atan2(target.x - boots.x, boots.z - target.z);
      this.field.boots.rotation.y = -this.yaw;
    }
    this.syncShelter();
    return { action: 'Exit shelter', guidance };
  }

  private shelterInteraction(used: boolean) {
    const m = this.mission,
      boots = this.field.boots.position;
    const hatch = distance(boots, m.landmarks.hatch) <= 2.8;
    const cable = distance(boots, m.landmarks.cable) <= 2.8;
    if (hatch && m.story.hatchStrokes >= uncoverStrokes) {
      if (used) {
        m.visitShelter(boots);
        this.insideShelter = true;
        this.field.boots.visible = false;
        this.syncShelter();
      }
      return { action: 'Enter shelter', guidance: 'A handwheel is set into the hatch.' };
    }
    if (m.hand) return;
    const part =
      cable && m.story.cableStrokes < uncoverStrokes
        ? 'cable'
        : hatch && m.story.cableStrokes >= uncoverStrokes
          ? 'hatch'
          : undefined;
    if (part) {
      if (used && !this.swing && m.digStory(part, boots)) {
        const point = m.landmarks[part];
        this.excavate(point, m.story[`${part}Strokes`] * 0.32);
        this.swing = 1;
        this.syncShelter();
      }
      return {
        action: part === 'cable' ? 'Uncover cable' : 'Clear hatch',
        guidance:
          part === 'cable'
            ? 'A strip of foil protrudes through the dust.'
            : 'The buried conduit ends at a metal plate.',
      };
    }
    if (cable && distance(boots, this.rover.position) > 3.6)
      return { action: '', guidance: 'Follow the exposed cable to its far end.' };
  }

  private interaction(used: boolean, bearing: number) {
    const { mission, rover } = this;
    const car = rover.position,
      boots = this.field.boots.position;
    const atCar = distance(car, boots) <= 3.6;
    let action = '',
      guidance = '';
    if (mission.phase === 'drive') {
      const homeDistance = distance(car, mission.base);
      const sites = mission.sites.filter(
        (site) => site.location === 'ground' && site.mineral !== 'glass'
      );
      const nearest = sites.sort((a, b) => distance(car, a) - distance(car, b))[0];
      const goHome = !nearest || mission.cargoUsed >= cargoCapacity || mission.oxygen < 45;
      const cacheDistance = distance(car, mission.landmarks.hatch);
      if (mission.oxygen < 45 && mission.story.cacheInstalled && cacheDistance < homeDistance)
        guidance = `Low oxygen. Shelter O₂ · ${Math.round(cacheDistance)} m. Refill at the rack.`;
      else if (goHome) guidance = `Return to base B · ${Math.round(homeDistance)} m`;
      else
        guidance = `Signal ${mission.sites.indexOf(nearest) + 1} · ${Math.round(distance(car, nearest))} m. Park nearby to dig.`;
      if (Math.abs(rover.speed) > 0.65 || rover.grounded < 2)
        return { action, guidance: `${guidance} Brake to stop.` };
      if (homeDistance <= 9) {
        action = 'Enter base';
        if (used) {
          mission.dock(car);
          this.enterBase();
        }
      } else {
        action = 'Step out';
        if (used) this.leaveRover(bearing);
      }
    } else {
      const shelterAction = this.shelterInteraction(used);
      if (shelterAction) return shelterAction;
      const site = mission.nearbySite(boots);
      if (mission.hand) {
        guidance = `Carry ${minerals[mission.hand.mineral].name} to the rover · ${Math.round(distance(car, boots))} m`;
        if (atCar) {
          action = 'Load sample';
          if (used) mission.load(car, boots);
        }
      } else if (site && mission.cargoUsed < cargoCapacity && distance(car, site) <= 14) {
        const exposed = site.strokes >= uncoverStrokes;
        guidance = exposed
          ? `${minerals[site.mineral].name} exposed`
          : site.mineral === 'glass'
            ? `Orange grains in the soil · ${site.strokes}/${uncoverStrokes}`
            : `Excavating signal ${mission.sites.indexOf(site) + 1} · ${site.strokes}/${uncoverStrokes}`;
        action = exposed ? 'Pick up sample' : 'Dig';
        if (used && !this.swing) {
          const cut = mission.workSite(boots, car);
          if (cut) {
            if (cut.strokes === 1)
              this.field.burySample(mission.sites.indexOf(cut), this.surface(cut.x, cut.z));
            this.excavate(cut, cut.strokes * 0.32);
            this.swing = 1;
          }
        }
      } else {
        guidance =
          mission.cargoUsed >= cargoCapacity
            ? 'Cargo full. Drive back to base B.'
            : site
              ? 'Park the rover within 14 m of this signal.'
              : 'Walk to a numbered survey stake.';
        if (atCar) {
          action = 'Board rover';
          if (used) this.board();
        }
      }
      if (used) {
        this.field.syncSamples(mission, this.model.root);
        this.syncShelter();
      }
    }
    return { action, guidance };
  }

  updateCamera(dt: number) {
    if (this.mission.phase === 'lost') return;
    const cam = this.o.camera;
    if (this.insideShelter) {
      this.shelter.setInteriorCamera(cam);
    } else if (this.mission.phase === 'base') {
      const { x, y, z } = this.field.habitat.position;
      cam.position.set(x - 0.85, y + 1.54, z + 0.9);
      const focus = this.hud.stationFocus;
      if (focus === 'bench') this.gazeTarget.set(-0.73, 0.92, -1.06);
      else if (focus === 'vault') this.gazeTarget.set(0.98, 1.4, -1.2);
      else this.gazeTarget.set(-0.05, 1.38, -1.45);
      this.stationGaze.lerp(
        this.gazeTarget,
        this.reducedMotion.matches ? 1 : 1 - Math.exp(-6 * dt)
      );
      cam.lookAt(x + this.stationGaze.x, y + this.stationGaze.y, z + this.stationGaze.z);
    } else {
      cam.position.copy(this.field.boots.position);
      cam.position.y += 1.63;
      cam.rotation.set(this.pitch, -this.yaw, 0, 'YXZ');
    }
  }

  private excavate(site: DigSite, cut: number) {
    const radius = this.o.chunks.setExcavationDepth(site, cut);
    this.trail.erase(site, radius);
  }
  private clearPits() {
    for (const site of this.mission.sites)
      if (site.strokes) this.o.chunks.setExcavationDepth(site, 0);
  }
  dispose() {
    this.model.root.visible = true;
    this.clearPits();
    for (const part of ['cable', 'hatch'] as const)
      if (this.mission.story[`${part}Strokes`])
        this.o.chunks.setExcavationDepth(this.mission.landmarks[part], 0);
    this.shelter.dispose();
    this.hud.dispose();
    this.field.dispose();
    for (const c of this.stationColliders) this.world.removeCollider(c, true);
  }
}
