import {
  BoxGeometry,
  type BufferGeometry,
  CylinderGeometry,
  Group,
  Mesh,
  MeshStandardMaterial,
  type Object3D,
  SphereGeometry,
  type Vector3Tuple,
} from 'three';
import { LANDER_CONFIG } from '../lander/config';
import { LanderVisuals } from '../lander/LanderVisuals';
import type { TerrainHeightSampler } from '../terrain/heightSampler';
import { type Expedition, type Mineral, minerals } from './Expedition';
import { attachPart, type BoxPlacement, createSpecimens } from './modelParts';

const SHELL_WHITE = 0xd5d2c5;
const JOINT_DARK = 0x524e49;
const DISPLAY_Z = -1.18;
const ROVER_CARGO_Z = 0.94;
const POLE_OFFSET = 2;

export class FieldModels {
  readonly root = new Group();
  readonly boots = new Group();
  readonly lander = new LanderVisuals();
  readonly habitat = new Group();
  private readonly cargoBottle = new Group();
  private readonly shovelArm = new Group();
  private readonly legs = [new Group(), new Group()];
  private readonly resources = new Set<{ dispose(): void }>();
  private readonly shell = new Group();
  private readonly interior = new Group();
  private readonly specimens = createSpecimens();
  private readonly displaySamples = new Map<Mineral, Mesh>();
  private readonly signals = new Group();
  private readonly samples: Mesh[] = [];
  private readonly buriedY: number[] = [];
  private readonly held = new Group();
  private readonly poles: Group[] = [];

  private part(parent: Object3D, geo: BufferGeometry, color: number, at: Vector3Tuple) {
    const material = new MeshStandardMaterial({ color, roughness: 0.78 });
    this.resources.add(geo);
    this.resources.add(material);
    return attachPart(parent, geo, material, at);
  }

  private box(parent: Object3D, color: number, { at, size }: BoxPlacement) {
    return this.part(parent, new BoxGeometry(...size), color, at);
  }

  private oval(
    parent: Object3D,
    color: number,
    { at, radii }: { at: Vector3Tuple; radii: Vector3Tuple }
  ) {
    const mesh = this.part(parent, new SphereGeometry(1, 16, 12), color, at);
    mesh.scale.set(...radii);
    return mesh;
  }

  constructor(baseX: number, baseZ: number, height: TerrainHeightSampler['heightAt']) {
    this.root.add(this.boots, this.lander.group, this.habitat, this.signals);
    this.lander.setExteriorVisible(true);
    const landerX = baseX - 8;
    const habitatX = baseX - 6,
      habitatZ = baseZ + 8;
    this.lander.group.position.set(
      landerX,
      height(landerX, baseZ) + LANDER_CONFIG.gearHeight,
      baseZ
    );
    this.habitat.position.set(habitatX, height(habitatX, habitatZ), habitatZ);
    this.buildHabitat();
    this.buildCargoBottle();
    this.buildSuit();
  }

  private buildHabitat() {
    const radius = 2.4;
    this.habitat.add(this.shell);
    this.part(this.shell, new CylinderGeometry(radius, 2.6, 2.4, 12), SHELL_WHITE, [0, 1.15, 0]);
    this.oval(this.shell, SHELL_WHITE, { at: [0, 2.35, 0], radii: [radius, 0.95, radius] });
    this.box(this.shell, JOINT_DARK, { at: [2.4, 0.9, 0], size: [0.45, 1.9, 1.2] });
    this.box(this.shell, 0xe2aa5a, { at: [2.64, 1.1, 0], size: [0.06, 1.3, 0.86] });
    this.buildVault();
  }

  private buildCargoBottle() {
    const radius = 0.11;
    this.part(
      this.cargoBottle,
      new CylinderGeometry(radius, radius, 0.38, 16),
      0xe2e7df,
      [0, 0.2, 0]
    );
    this.oval(this.cargoBottle, 0xb1d6d1, { at: [0, 0.39, 0], radii: [radius, 0.075, radius] });
    this.part(
      this.cargoBottle,
      new CylinderGeometry(0.045, 0.045, 0.065, 12),
      0x437665,
      [0, 0.48, 0]
    );
    this.cargoBottle.position.set(-0.33, 0.68, ROVER_CARGO_Z);
    this.cargoBottle.rotation.z = Math.PI / 2;
  }

  /** A standing pressure suit with a gold visor, life-support pack and articulated spade. */
  private buildSuit() {
    const helmetY = 1.63;
    this.oval(this.boots, SHELL_WHITE, { at: [0, 1.06, 0], radii: [0.28, 0.43, 0.2] });
    this.box(this.boots, 0xb4ad98, { at: [0, 1.14, 0.22], size: [0.4, 0.54, 0.25] });
    this.box(this.boots, JOINT_DARK, { at: [0, 1.23, -0.18], size: [0.27, 0.15, 0.08] });
    this.oval(this.boots, SHELL_WHITE, { at: [0, helmetY, 0], radii: [0.239, 0.25, 0.225] });
    this.oval(this.boots, 0x77552a, { at: [0, helmetY, -0.125], radii: [0.21, 0.177, 0.145] });
    const hipOffset = 0.145;
    this.legs.forEach((leg, i) => {
      const x = i ? hipOffset : -hipOffset;
      this.boots.add(leg);
      leg.position.set(x, 0.78, 0);
      this.oval(leg, SHELL_WHITE, { at: [0, -0.32, 0], radii: [0.127, 0.37, 0.127] });
      this.oval(leg, JOINT_DARK, { at: [0, -0.68, -0.045], radii: [0.13, 0.1, 0.19] });
      const arm = i ? this.shovelArm : new Group();
      this.boots.add(arm);
      arm.position.set(x * 2, 1.37, 0);
      this.oval(arm, SHELL_WHITE, { at: [0, -0.21, 0], radii: [0.095, 0.25, 0.1] });
      this.oval(arm, 0xad422c, { at: [0, -0.15, 0], radii: [0.099, 0.04, 0.102] });
      this.oval(arm, JOINT_DARK, { at: [0, -0.45, -0.04], radii: [0.078, 0.09, 0.075] });
      if (!i) arm.add(this.held);
    });
    this.held.position.set(-0.07, -0.52, -0.04);
    this.buildSpade();
    this.boots.visible = false;
  }

  private buildSpade() {
    const spade = new Group();
    spade.position.set(0.01, -0.41, -0.05);
    spade.rotation.x = 0.52;
    this.shovelArm.add(spade);
    this.part(spade, new CylinderGeometry(0.022, 0.022, 1.15, 8), 0x99938a, [0, -0.27, 0]);
    this.oval(spade, 0xaaa49a, { at: [0, -0.88, 0], radii: [0.12, 0.2, 0.045] });
  }

  private buildVault() {
    this.habitat.add(this.interior);
    const lining = 0xa3afa9,
      steel = 0x354247,
      trim = 0x73827e;
    const width = 3.85,
      depth = 3.8,
      sideX = 1.9;
    const bulkhead = -1.55,
      frameZ = -1.45,
      wallThickness = 0.12,
      frameDepth = 0.15;
    // Leave an observation window in the forward bulkhead, looking toward the LM.
    this.box(this.interior, lining, { at: [0, 0.45, bulkhead], size: [width, 0.9, wallThickness] });
    this.box(this.interior, lining, {
      at: [0, 2.41, bulkhead],
      size: [width, 0.55, wallThickness],
    });
    this.box(this.interior, lining, {
      at: [-1.78, 1.53, bulkhead],
      size: [0.32, 1.25, wallThickness],
    });
    this.box(this.interior, lining, {
      at: [1.03, 1.53, bulkhead],
      size: [1.8, 1.25, wallThickness],
    });
    for (const y of [0.9, 2.12])
      this.box(this.interior, steel, { at: [-0.73, y, frameZ], size: [1.85, 0.08, frameDepth] });
    for (const x of [-1.63, 0.17])
      this.box(this.interior, steel, { at: [x, 1.51, frameZ], size: [0.075, 1.27, frameDepth] });
    for (const side of [-1, 1])
      this.box(this.interior, lining, {
        at: [side * sideX, 1.4, 0],
        size: [wallThickness, 2.8, 3.1],
      });
    this.box(this.interior, steel, { at: [0, 0.08, 0], size: [width, 0.16, depth] });
    this.box(this.interior, lining, { at: [0, 2.68, 0], size: [width, 0.14, depth] });
    for (const z of [-1, 0, 1])
      this.box(this.interior, trim, { at: [0, 2.57, z], size: [sideX * 2, 0.11, 0.12] });
    this.buildDisplays({ steel, trim });
    this.interior.traverse((part) => {
      if (part instanceof Mesh) {
        part.material.emissive.copy(part.material.color);
        part.material.emissiveIntensity = 0.43;
      }
    });
  }

  private buildDisplays({ steel, trim }: { steel: number; trim: number }) {
    const rackX = 0.98;
    this.box(this.interior, steel, { at: [rackX, 1.4, -1.4], size: [1.53, 1.47, 0.14] });
    for (const y of [0.75, 1.43, 2.1])
      this.box(this.interior, trim, { at: [rackX, y, -1.2], size: [1.57, 0.06, 0.45] });
    for (const x of [0.21, rackX, 1.75])
      this.box(this.interior, trim, { at: [x, 1.44, -1.19], size: [0.05, 1.39, 0.46] });
    (Object.keys(minerals) as Mineral[]).forEach((key, i) => {
      const x = key === 'glass' ? -0.55 : 0.59 + (i % 2) * 0.77,
        y = key === 'glass' ? 0.925 : 1.46 - Math.floor(i / 2) * 0.68;
      this.part(this.interior, new CylinderGeometry(0.205, 0.23, 0.055, 20), trim, [
        x,
        y + 0.024,
        DISPLAY_Z,
      ]);
      const sample = this.part(this.interior, this.specimens[key], 0xffffff, [
        x,
        y + 0.205,
        DISPLAY_Z,
      ]);
      sample.material.color.set(minerals[key].color);
      this.displaySamples.set(key, sample);
    });
  }

  showVault(mission: Expedition) {
    this.interior.visible = mission.phase === 'base';
    this.shell.visible = !this.interior.visible;
    for (const [key, mesh] of this.displaySamples) mesh.visible = mission.collection[key] > 0;
  }

  setSites(mission: Expedition, height: TerrainHeightSampler['heightAt']) {
    // Reuse four survey markers and specimens between surveys.
    for (const [i, site] of mission.sites.entries()) {
      if (!this.samples[i]) {
        const pole = new Group();
        this.signals.add(pole);
        this.part(pole, new CylinderGeometry(0.024, 0.038, 1.15, 8), 0xb8b6a5, [0, 0.575, 0]);
        this.box(pole, 0xe4aa52, { at: [0, 1.08, 0], size: [0.32, 0.18, 0.1] });
        this.poles.push(pole);
        this.samples.push(this.part(this.root, this.specimens[site.mineral], 0xffffff, [0, 0, 0]));
      }
      this.burySample(i, height(site.x, site.z));
      const pole = this.poles[i];
      pole.position.set(site.x + POLE_OFFSET, height(site.x + POLE_OFFSET, site.z), site.z);
      this.samples[i].geometry = this.specimens[site.mineral];
      (this.samples[i].material as MeshStandardMaterial).color.set(minerals[site.mineral].color);
    }
  }
  burySample(index: number, surface: number) {
    this.buriedY[index] = surface - 0.73;
  }
  syncSamples(mission: Expedition, rover: Group) {
    if (this.cargoBottle.parent !== rover) rover.add(this.cargoBottle);
    this.cargoBottle.visible = mission.bottlePacked;
    let slot = mission.bottlePacked ? 1 : 0;
    mission.sites.forEach((site, i) => {
      const mesh = this.samples[i];
      this.poles[i].visible = site.location === 'ground' && site.mineral !== 'glass';
      mesh.visible =
        site.location === 'cargo' ||
        site.location === 'hand' ||
        (site.location === 'ground' && site.strokes > 0);
      if (site.location === 'ground') {
        this.root.add(mesh);
        // The specimen stays buried at its original elevation as the surface lowers.
        mesh.position.set(site.x, this.buriedY[i], site.z);
      } else if (site.location === 'hand') {
        this.held.add(mesh);
        mesh.position.set(0, 0, 0);
      } else if (site.location === 'cargo') {
        rover.add(mesh);
        mesh.position.set((slot++ - 1) * 0.3, 0.76, ROVER_CARGO_Z);
      } else this.root.add(mesh);
    });
  }
  animate(stride: number, moving: boolean, swing: number) {
    this.legs.forEach((leg, i) => {
      leg.rotation.x = moving ? Math.sin(stride + i * Math.PI) * 0.43 : 0;
    });
    this.shovelArm.rotation.x = -0.2 + Math.sin(swing * Math.PI * 2) * 0.86;
  }
  dispose() {
    this.cargoBottle.removeFromParent();
    for (const sample of this.samples) sample.removeFromParent();
    this.root.removeFromParent();
    this.lander.dispose();
    for (const resource of this.resources) resource.dispose();
  }
}
