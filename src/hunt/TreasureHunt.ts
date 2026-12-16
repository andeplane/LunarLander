import RAPIER from '@dimforge/rapier3d-compat';
import { Vector3 } from 'three';
import { castEnvironmentRay, type RoverBody } from '../rover/RoverBody';
import type { RoverHUD } from '../rover/RoverHUD';
import type { RoverModel } from '../rover/RoverModel';
import type { RoverOptions } from '../rover/RoverOptions';
import type { RockGenerationConfig } from '../types';
import {
  type Deposit,
  distance,
  dockingRadius,
  type Expedition,
  roverWorkRange,
} from './Expedition';
import { FieldModels } from './FieldModels';
import { HuntHUD } from './HuntHUD';

import { drivingGuidance, roomGuidance, sampleAction, shelterAction } from './huntActions';
import { ShelterModels } from './ShelterModels';
import { openValley, valleyBase } from './valleyLayout';

interface HuntEquipment {
  rover: RoverBody;
  model: RoverModel;
  dashboard: RoverHUD;
  world: RAPIER.World;
  config: RockGenerationConfig;
}
interface HuntFrame {
  dt: number;
  bearing: number;
  forward: number;
  turn: number;
}

interface HuntActions {
  used: boolean;
  cacheAction: boolean;
  takeBearing: boolean;
  assay: boolean;
  bottle: boolean;
}

const HABITAT = { radius: 2.5, halfHeight: 1.4 };
const LANDER = { radius: 2.3, halfHeight: 1.8 };
const CUT_DEPTH = 0.32;
const MAX_PARKED_SPEED = 0.65;
const HUD_INTERVAL = 0.1;
const SIGNAL_RANGE = 180;
const SIGNAL_FLOOR = 0.3;
const SIGNAL_DIRECTIONAL_GAIN = 0.7;
const SIGNAL_INTERVAL = 5;
const SIGNAL_DELAY = 6;
const WALK = {
  turnRate: 2.2,
  swingTime: 0.55,
  maxStepTime: 0.12,
  speed: 2.35,
  probeHeight: 0.65,
  clearance: 0.22,
  roverClearance: 1.45,
  strideRate: 8,
};
const FOOT_CAMERA = { distance: 3.7, eyeHeight: 1.55, response: 9, clearance: 0.3 };
const BASE_CAMERA = { x: 0.05, eyeHeight: 1.58, z: 1.45, targetHeight: 1.45, targetZ: -1.3 };
const GROUND_HEIGHT = 3;
const WAKE_BODY = true;

export class TreasureHunt {
  private readonly mission: Expedition;
  private readonly field: FieldModels;
  private readonly hud: HuntHUD;
  private readonly shelter: ShelterModels;
  private insideShelter = false;
  private pulseIn = 2;
  private receiverStatus = '';
  private readonly home: Vector3;
  private readonly ground = new Float32Array(GROUND_HEIGHT + 1);
  private readonly look = new Vector3();
  private readonly goal = new Vector3();
  private readonly ray = new RAPIER.Ray({ x: 0, y: 0, z: 0 }, { x: 0, y: 0, z: -1 });
  private readonly stationColliders: RAPIER.Collider[] = [];
  private readonly sampler;
  private readonly ordinarySurvey;
  private stride = 0;
  private swing = 0;
  private yaw = 0;
  private refresh = 0;

  private readonly rover: RoverBody;
  private readonly model: RoverModel;
  private readonly dashboard: RoverHUD;
  private readonly world: RAPIER.World;

  constructor(
    private readonly o: RoverOptions,
    equipment: HuntEquipment
  ) {
    const { rover, model, dashboard, world, config } = equipment;
    this.rover = rover;
    this.model = model;
    this.dashboard = dashboard;
    this.world = world;
    this.home = rover.position.clone();
    const valley = openValley(o.chunks, config);
    this.mission = valley.mission;
    this.sampler = valley.sampler;
    this.ordinarySurvey = valley.ordinarySurvey;
    const { x, z } = valleyBase;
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
      if (site.strokes) o.chunks.setExcavationDepth(site, site.strokes * CUT_DEPTH);
    for (const part of ['cable', 'hatch'] as const) {
      const strokes = this.mission.story[`${part}Strokes`];
      if (strokes) o.chunks.setExcavationDepth(this.mission.landmarks[part], strokes * CUT_DEPTH);
    }
    o.scene.add(this.field.root, this.shelter.root);
    this.addStationColliders();
    this.hud = new HuntHUD(this.sampler.heightAt);
    dashboard.root.classList.add('hunt-rover');
    this.enterBase();
  }

  private addStationColliders() {
    for (const spire of this.shelter.spires) {
      this.stationColliders.push(
        this.world.createCollider(
          RAPIER.ColliderDesc.cylinder(spire.halfHeight, spire.radius).setTranslation(
            spire.x,
            spire.y,
            spire.z
          )
        )
      );
    }
    for (const { position, radius, halfHeight } of [
      { position: this.field.habitat.position, ...HABITAT },
      { position: this.field.lander.group.position, ...LANDER },
    ] as const) {
      const y = this.surface(position.x, position.z) + halfHeight;
      this.stationColliders.push(
        this.world.createCollider(
          RAPIER.ColliderDesc.cylinder(halfHeight, radius).setTranslation(position.x, y, position.z)
        )
      );
    }
  }

  private surface = (x: number, z: number) =>
    this.o.chunks.sampleVisibleGround(x, z, this.ground, 0)
      ? this.ground[GROUND_HEIGHT]
      : this.sampler.heightAt(x, z);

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
    this.rover.chassis.setLinvel({ x: 0, y: 0, z: 0 }, WAKE_BODY);
    this.rover.chassis.setAngvel({ x: 0, y: 0, z: 0 }, WAKE_BODY);
    this.rover.chassis.lockTranslations(locked, WAKE_BODY);
    this.rover.chassis.lockRotations(locked, WAKE_BODY);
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

  private walk({ dt, turn, forward }: HuntFrame) {
    const boots = this.field.boots;
    this.yaw -= turn * WALK.turnRate * dt;
    boots.rotation.y = -this.yaw;
    this.swing = Math.max(0, this.swing - dt / WALK.swingTime);
    if (forward && !this.swing) {
      const step = Math.min(dt, WALK.maxStepTime) * forward * WALK.speed;
      const dx = Math.sin(this.yaw),
        dz = -Math.cos(this.yaw);
      const x = boots.position.x + dx * step,
        z = boots.position.z + dz * step;
      this.ray.origin = {
        x: boots.position.x,
        y: boots.position.y + WALK.probeHeight,
        z: boots.position.z,
      };
      this.ray.dir = { x: dx * Math.sign(step), y: 0, z: dz * Math.sign(step) };
      const clear = !castEnvironmentRay(
        this.world,
        this.ray,
        Math.abs(step) + WALK.clearance,
        this.rover
      );
      if (
        clear &&
        distance({ x, z }, this.rover.position) > WALK.roverClearance &&
        this.o.chunks.sampleVisibleGround(x, z, this.ground, 0)
      ) {
        boots.position.set(x, this.ground[GROUND_HEIGHT], z);
        this.stride += WALK.strideRate * dt;
      }
    }
    boots.position.y = this.surface(boots.position.x, boots.position.z);
    this.field.animate(this.stride, !!forward, this.swing);
  }

  private readActions(): HuntActions {
    const { hud } = this;
    const used = this.o.input.isKeyJustPressed('e') || hud.requested;
    hud.requested = false;
    const cacheAction = hud.cacheRequested || this.o.input.isKeyJustPressed('g');
    const takeBearing = hud.bearingRequested || this.o.input.isKeyJustPressed('f');
    const assay = hud.assayRequested;
    const bottle = hud.bottleRequested;
    hud.cacheRequested = hud.bearingRequested = hud.assayRequested = hud.bottleRequested = false;
    return { used, cacheAction, takeBearing, assay, bottle };
  }

  private updateBase({ used, assay, bottle }: HuntActions) {
    const { mission, rover } = this;
    if (assay || bottle) {
      if (assay) mission.assayGlass();
      if (bottle) mission.toggleBottle();
      this.field.syncSamples(mission, this.model.root);
      this.hud.showBase(mission);
      return;
    }
    if (
      !used ||
      !this.o.chunks.sampleVisibleGround(rover.position.x, rover.position.z, this.ground, 0)
    )
      return;
    this.refreshSurvey();
    this.board();
  }

  private refreshSurvey() {
    const { mission } = this;
    if (mission.sites.every((site) => site.mineral === 'glass' || site.location === 'base')) {
      for (const site of mission.sites)
        if (site.mineral !== 'glass' && site.strokes) this.o.chunks.setExcavationDepth(site, 0);
      mission.refreshSurvey(this.ordinarySurvey(Math.random() * 2 * Math.PI));
      this.field.setSites(mission, (x, z) => this.sampler.heightAt(x, z));
    }
  }

  private updateReceiver({ dt, bearing }: HuntFrame, { takeBearing }: HuntActions) {
    const { mission, rover } = this;
    this.pulseIn -= dt;
    if (takeBearing) this.receiverStatus = mission.recordBearing(rover.position);
    if (this.pulseIn > 0 && !takeBearing) return;
    const source = mission.landmarks.cable;
    const strength = Math.max(0, 1 - distance(rover.position, source) / SIGNAL_RANGE);
    const direction = Math.atan2(source.x - rover.position.x, rover.position.z - source.z);
    const alignment = (1 + Math.cos(direction - bearing)) / 2;
    if (strength > 0)
      this.o.audio.surveySignal(strength * (SIGNAL_FLOOR + SIGNAL_DIRECTIONAL_GAIN * alignment));
    this.pulseIn = SIGNAL_INTERVAL + (1 - strength) * SIGNAL_DELAY;
  }

  update(frame: HuntFrame) {
    const { mission, rover } = this;
    const actions = this.readActions();
    if (!(this.insideShelter && mission.story.cacheInstalled) && mission.tick(frame.dt)) {
      rover.reset(this.home);
      this.enterBase();
      return;
    }
    if (mission.phase === 'base') return this.updateBase(actions);
    this.updateField(frame, actions);
  }

  private updateField(frame: HuntFrame, actions: HuntActions) {
    const { mission } = this;
    if (this.driving && !mission.story.visited) this.updateReceiver(frame, actions);
    if (this.o.input.isKeyJustPressed('m') && !this.insideShelter) this.hud.toggleMap();
    if (mission.phase === 'eva' && !this.insideShelter) this.walk(frame);
    this.updateDisplay(frame, actions);
  }

  private updateDisplay(frame: HuntFrame, actions: HuntActions) {
    this.refresh -= frame.dt;
    if (this.refresh > 0 && !actions.used && !actions.takeBearing && !actions.cacheAction) return;
    const { bearing } = frame;
    this.refresh = HUD_INTERVAL;
    const outputs = this.insideShelter
      ? this.roomInteraction(actions)
      : this.driving
        ? this.driveInteraction(actions, bearing)
        : this.onFootInteraction(actions);
    this.hud.update(
      this.mission,
      outputs.guidance,
      outputs.action,
      this.receiverStatus,
      this.insideShelter
    );
    if (!this.insideShelter)
      this.hud.map.draw(
        this.mission,
        this.surfacePosition,
        this.rover.position,
        this.driving ? bearing : this.yaw
      );
  }

  private roomInteraction({ used: exit, cacheAction: service }: HuntActions) {
    const mission = this.mission;
    const boots = this.field.boots.position;
    const canUnload = distance(this.rover.position, mission.landmarks.hatch) <= roverWorkRange;
    const guidance = roomGuidance(mission, { canUnload });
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

  private useShelter(kind: NonNullable<ReturnType<typeof shelterAction>>['kind']) {
    const m = this.mission;
    const boots = this.field.boots.position;
    if (kind === 'enter') {
      m.visitShelter(boots);
      this.insideShelter = true;
      this.field.boots.visible = false;
      this.syncShelter();
      return;
    }
    if (kind === 'follow' || this.swing || !m.digStory(kind, boots)) return;
    const point = m.landmarks[kind];
    this.yaw = Math.atan2(point.x - boots.x, boots.z - point.z);
    this.o.chunks.setExcavationDepth(point, m.story[`${kind}Strokes`] * CUT_DEPTH);
    this.swing = 1;
    this.syncShelter();
  }

  private driveInteraction({ used }: HuntActions, bearing: number) {
    const { mission, rover } = this;
    const car = rover.position;
    const guidance = drivingGuidance(mission, car);
    if (Math.abs(rover.speed) > MAX_PARKED_SPEED || rover.grounded < 2)
      return { action: '', guidance: `${guidance} Brake to stop.` };
    if (distance(car, mission.base) <= dockingRadius) {
      if (used) {
        mission.dock(car);
        this.enterBase();
      }
      return { action: 'Enter base', guidance };
    }
    if (used) this.leaveRover(bearing);
    return { action: 'Step out', guidance };
  }

  private workSite(site: Deposit) {
    if (this.swing) return;
    const boots = this.field.boots;
    this.yaw = Math.atan2(site.x - boots.position.x, boots.position.z - site.z);
    boots.rotation.y = -this.yaw;
    const cut = this.mission.workSite(boots.position, this.rover.position);
    if (!cut) return;
    if (cut.strokes === 1)
      this.field.burySample(this.mission.sites.indexOf(cut), this.surface(cut.x, cut.z));
    this.o.chunks.setExcavationDepth(cut, cut.strokes * CUT_DEPTH);
    this.swing = 1;
  }

  private onFootInteraction({ used }: HuntActions) {
    const { mission, rover } = this;
    const boots = this.field.boots.position;
    const shelter = shelterAction(mission, boots, rover.position);
    if (shelter) {
      if (used) this.useShelter(shelter.kind);
      return shelter;
    }
    const sample = sampleAction(mission, boots, rover.position);
    if (!used) return sample;
    switch (sample.kind) {
      case 'load':
        mission.load(rover.position, boots);
        break;
      case 'work':
        this.workSite(sample.site);
        break;
      case 'board':
        this.board();
        break;
      case 'walk':
        break;
    }
    this.field.syncSamples(mission, this.model.root);
    this.syncShelter();
    return sample;
  }

  updateCamera(dt: number) {
    const cam = this.o.camera;
    if (this.insideShelter) {
      this.shelter.setInteriorCamera(cam);
    } else if (this.mission.phase === 'base') {
      const { x, y, z } = this.field.habitat.position;
      cam.position.set(x + BASE_CAMERA.x, y + BASE_CAMERA.eyeHeight, z + BASE_CAMERA.z);
      cam.lookAt(x + BASE_CAMERA.x, y + BASE_CAMERA.targetHeight, z + BASE_CAMERA.targetZ);
    } else {
      this.look.copy(this.field.boots.position);
      this.look.y += 1;
      this.goal.copy(this.look);
      this.goal.x -= Math.sin(this.yaw) * FOOT_CAMERA.distance;
      this.goal.z += Math.cos(this.yaw) * FOOT_CAMERA.distance;
      this.goal.y += FOOT_CAMERA.eyeHeight;
      cam.position.lerp(this.goal, 1 - Math.exp(-FOOT_CAMERA.response * dt));
      cam.position.y = Math.max(
        cam.position.y,
        this.surface(cam.position.x, cam.position.z) + FOOT_CAMERA.clearance
      );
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
    for (const c of this.stationColliders) this.world.removeCollider(c, WAKE_BODY);
  }
}
