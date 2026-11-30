import RAPIER from '@dimforge/rapier3d-compat';
import { type PerspectiveCamera, type Scene, Vector3 } from 'three';
import type { InputManager } from '../core/InputManager';
import { findLandingPad } from '../lander/padSearch';
import { rocksInArea } from '../lander/rockQuery';
import type { LanderAudio } from '../lander/LanderAudio';
import type { SunShadows } from '../rendering/SunShadows';
import { castEnvironmentRay, type RoverBody } from '../rover/RoverBody';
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
  private readonly look = new Vector3();
  private readonly goal = new Vector3();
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
    this.field = new FieldModels(x, z, this.surface);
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
    this.hud = new HuntHUD(this.sampler.heightAt);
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
    this.field.syncSamples(this.mission, this.model.root);
  }
  private board() {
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

  private walk(dt: number, turn: number, forward: number) {
    const boots = this.field.boots;
    this.yaw -= turn * 2.2 * dt;
    boots.rotation.y = -this.yaw;
    this.swing = Math.max(0, this.swing - dt / 0.55);
    if (forward && !this.swing) {
      const step = Math.min(dt, 0.12) * forward * 2.35;
      const dx = Math.sin(this.yaw),
        dz = -Math.cos(this.yaw);
      const x = boots.position.x + dx * step,
        z = boots.position.z + dz * step;
      this.ray.origin = { x: boots.position.x, y: boots.position.y + 0.65, z: boots.position.z };
      this.ray.dir = { x: dx * Math.sign(step), y: 0, z: dz * Math.sign(step) };
      const clear = !castEnvironmentRay(this.world, this.ray, Math.abs(step) + 0.22, this.rover);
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
    this.field.animate(this.stride, !!forward, this.swing);
  }

  update(dt: number, bearing: number, forward: number, turn: number) {
    const { mission, rover, hud } = this;
    const used = this.o.input.isKeyJustPressed('e') || hud.requested;
    hud.requested = false;
    const cacheAction = hud.cacheRequested || this.o.input.isKeyJustPressed('g');
    const takeBearing = hud.bearingRequested || this.o.input.isKeyJustPressed('f');
    const assay = hud.assayRequested;
    const bottle = hud.bottleRequested;
    hud.cacheRequested = hud.bearingRequested = hud.assayRequested = hud.bottleRequested = false;
    if (!(this.insideShelter && mission.story.cacheInstalled) && mission.tick(dt)) {
      rover.reset(this.home);
      this.enterBase();
      return;
    }
    if (mission.phase === 'base') {
      if (assay || bottle) {
        if (assay) mission.assayGlass();
        if (bottle) mission.toggleBottle();
        this.field.syncSamples(mission, this.model.root);
        this.hud.showBase(mission);
        return;
      }
      if (
        used &&
        this.o.chunks.sampleVisibleGround(rover.position.x, rover.position.z, this.ground, 0)
      ) {
        if (mission.sites.every((site) => site.mineral === 'glass' || site.location === 'base')) {
          for (const site of mission.sites)
            if (site.mineral !== 'glass' && site.strokes) this.o.chunks.setExcavationDepth(site, 0);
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
    if (mission.phase === 'eva' && !this.insideShelter) this.walk(dt, turn, forward);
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
        this.yaw = Math.atan2(point.x - boots.x, boots.z - point.z);
        this.o.chunks.setExcavationDepth(point, m.story[`${part}Strokes`] * 0.32);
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
          this.yaw = Math.atan2(site.x - boots.x, boots.z - site.z);
          this.field.boots.rotation.y = -this.yaw;
          const cut = mission.workSite(boots, car);
          if (cut) {
            if (cut.strokes === 1)
              this.field.burySample(mission.sites.indexOf(cut), this.surface(cut.x, cut.z));
            this.o.chunks.setExcavationDepth(cut, cut.strokes * 0.32);
            this.swing = 1;
          }
        }
      } else {
        guidance =
          mission.cargoUsed >= cargoCapacity
            ? 'Cargo full. Drive back to base B.'
            : site
              ? 'Park the rover within 14 m of this signal.'
              : 'Walk to a numbered survey stake. W/S walk · A/D turn.';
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
    const cam = this.o.camera;
    if (this.insideShelter) {
      this.shelter.setInteriorCamera(cam);
    } else if (this.mission.phase === 'base') {
      const { x, y, z } = this.field.habitat.position;
      cam.position.set(x + 0.05, y + 1.58, z + 1.45);
      cam.lookAt(x + 0.05, y + 1.45, z - 1.3);
    } else {
      this.look.copy(this.field.boots.position);
      this.look.y += 1;
      this.goal.copy(this.look);
      this.goal.x -= Math.sin(this.yaw) * 3.7;
      this.goal.z += Math.cos(this.yaw) * 3.7;
      this.goal.y += 1.55;
      cam.position.lerp(this.goal, 1 - Math.exp(-9 * dt));
      cam.position.y = Math.max(cam.position.y, this.surface(cam.position.x, cam.position.z) + 0.3);
      cam.lookAt(this.look);
    }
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
