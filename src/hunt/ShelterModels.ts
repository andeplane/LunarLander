import {
  BoxGeometry,
  type BufferGeometry,
  CatmullRomCurve3,
  CylinderGeometry,
  DoubleSide,
  Group,
  type Material,
  type Mesh,
  MeshBasicMaterial,
  MeshStandardMaterial,
  type PerspectiveCamera,
  PlaneGeometry,
  RepeatWrapping,
  SRGBColorSpace,
  TextureLoader,
  TorusGeometry,
  TubeGeometry,
  Vector3,
  type Vector3Tuple,
} from 'three';
import type { DigSite } from '../terrain/Excavations';
import type { TerrainHeightSampler } from '../terrain/heightSampler';
import { attachPart, type BoxPlacement } from './modelParts';
import { beaconHalo, beaconLightY, shelterSketch } from './shelterDecor';
import { glassSeam, rockFin } from './shelterRidge';
import type { Landmarks } from './valleySave';

interface ShelterView {
  cableStrokes: number;
  hatchStrokes: number;
  cacheInstalled: boolean;
  inside: boolean;
  glassCollected: boolean;
}
interface RockCore {
  x: number;
  y: number;
  z: number;
  radius: number;
  halfHeight: number;
}
type Height = TerrainHeightSampler['heightAt'];

const up = new Vector3(0, 1, 0);

/** Surface clues and viewing room for the earlier expedition. The room is a cutaway:
 * only its recessed hatch is drawn outside, while its viewport looks into the real valley. */
export class ShelterModels {
  readonly root = new Group();
  readonly spires: RockCore[] = [];
  private readonly room = new Group();
  private readonly entrance = new Group();
  private readonly cableSections: Mesh[] = [];
  private readonly hatch = new Group();
  private readonly foil = new Group();
  private foilHeight = 0;
  private readonly beacon = new Group();
  private readonly cylinder = new Group();
  private readonly coreTray = new Group();
  private readonly resources = new Set<{ dispose(): void }>();
  private readonly eye = new Vector3();
  private readonly gaze = new Vector3();
  private readonly steel = this.finish(0x515d60);
  private readonly silver = this.finish(0xb7aea1);
  private readonly amber = this.finish(0xce7c38);
  private readonly gasket = this.finish(0x272d32);
  private readonly lining = this.finish(0xa49f91, 0.32);
  private readonly cabinTrim = this.finish(0x535c5b, 0.34);
  private readonly cabinet = this.finish(0x2c3436, 0.38);
  private readonly indicator = this.finish(0x9ff5cf, 1.1);
  private readonly unitBox = new BoxGeometry(1, 1, 1);

  constructor(landmarks: Landmarks, height: Height) {
    const { cable, hatch, destination } = landmarks;
    const heading = Math.atan2(hatch.x - destination.x, hatch.z - destination.z);
    this.root.add(this.entrance, this.room);
    this.buildCable(cable, hatch, height);
    this.buildHatch(hatch, height);
    // A sealed viewing cutaway above the undisturbed surface avoids rendering
    // heightfield triangles through the floor, even on sloping ground.
    let floor = height(hatch.x, hatch.z);
    for (const x of [-2.3, 0, 2.3])
      for (const z of [-2, 0, 2]) {
        const px = hatch.x + Math.cos(heading) * x + Math.sin(heading) * z;
        const pz = hatch.z - Math.sin(heading) * x + Math.cos(heading) * z;
        floor = Math.max(floor, height(px, pz));
      }
    this.room.position.set(hatch.x, floor + 0.09, hatch.z);
    this.room.rotation.y = heading;
    this.room.updateMatrixWorld(true);
    this.eye.copy(this.room.localToWorld(new Vector3(0, 1.46, 1.7)));
    this.buildRidge(hatch, destination, heading, height);
    this.buildRoom();
    this.sync({
      cableStrokes: 0,
      hatchStrokes: 0,
      cacheInstalled: false,
      inside: false,
      glassCollected: false,
    });
  }

  private finish(color: number, glow = 0) {
    const mat = new MeshStandardMaterial({
      color,
      roughness: 0.83,
      metalness: 0.1,
      emissive: color,
      emissiveIntensity: glow,
    });
    this.resources.add(mat);
    return mat;
  }

  private mesh(parent: Group, geo: BufferGeometry, mat: Material, at: Vector3Tuple = [0, 0, 0]) {
    this.resources.add(geo);
    return attachPart(parent, geo, mat, at);
  }

  private box(parent: Group, mat: Material, { at, size }: BoxPlacement) {
    const part = this.mesh(parent, this.unitBox, mat, at);
    part.scale.set(...size);
    return part;
  }

  private buildCable(cable: DigSite, hatch: DigSite, height: Height) {
    const dx = hatch.x - cable.x,
      dz = hatch.z - cable.z;
    const length = Math.hypot(dx, dz);
    const rightX = -dz / length,
      rightZ = dx / length;
    this.buildFoil(cable, height, Math.atan2(-dx, -dz));
    const stages = 3,
      segments = 8;
    for (let stage = 0; stage < stages; stage++) {
      const points = Array.from({ length: segments + 1 }, (_, i) => {
        const t = (stage + i / segments) / stages;
        const bend = Math.sin(t * Math.PI * stages) * 0.24;
        const x = cable.x + dx * t + rightX * bend,
          z = cable.z + dz * t + rightZ * bend;
        const inset = 0.24 * Math.max(0, 1 - t * length) + 0.36 * Math.max(0, 1 - (1 - t) * length);
        return new Vector3(x, height(x, z) + 0.045 - inset, z);
      });
      const path = new CatmullRomCurve3(points);
      this.cableSections.push(
        this.mesh(this.entrance, new TubeGeometry(path, 16, 0.044, 6, false), this.amber)
      );
    }
  }

  private buildFoil(cable: DigSite, height: Height, heading: number) {
    const foil = this.foil;
    this.entrance.add(foil);
    this.foilHeight = height(cable.x, cable.z) + 0.065;
    foil.position.set(cable.x, this.foilHeight, cable.z);
    foil.rotation.y = heading;
    for (let i = 0; i < 4; i++) {
      const strip = this.box(foil, i % 2 ? this.silver : this.amber, {
        at: [(i - 1.5) * 0.08, i * 0.032, 0],
        size: [0.095, 0.033, 0.3],
      });
      strip.rotation.set(0.24, 0, (i % 2 ? 1 : -1) * 0.49);
    }
  }

  private buildHatch(point: DigSite, height: Height) {
    const { x, z } = point;
    const y = height(x, z);
    this.entrance.add(this.hatch, this.beacon);
    this.hatch.position.set(x, y - 0.63, z);
    const probe = 0.5;
    const normal = new Vector3(
      height(x - probe, z) - height(x + probe, z),
      1,
      height(x, z - probe) - height(x, z + probe)
    ).normalize();
    this.hatch.quaternion.setFromUnitVectors(up, normal);
    this.mesh(this.hatch, new CylinderGeometry(0.74, 0.76, 0.12, 24), this.gasket);
    this.mesh(this.hatch, new CylinderGeometry(0.64, 0.68, 0.105, 12), this.silver, [0, 0.105, 0]);
    const wheel = this.mesh(
      this.hatch,
      new TorusGeometry(0.22, 0.023, 6, 18),
      this.amber,
      [0, 0.257, 0]
    );
    wheel.rotation.x = Math.PI / 2;
    this.mesh(this.hatch, new CylinderGeometry(0.046, 0.05, 0.14, 8), this.steel, [0, 0.204, 0]);
    const spokes = 3;
    for (let i = 0; i < spokes; i++) {
      this.box(this.hatch, this.amber, {
        at: [0, 0.255, 0],
        size: [0.43, 0.027, 0.027],
      }).rotation.y = (i * Math.PI) / spokes;
    }
    this.buildBeacon({ x: x + 1.65, z }, height);
  }

  private buildBeacon({ x, z }: DigSite, height: Height) {
    this.beacon.position.set(x, height(x, z) - 0.02, z);
    this.box(this.beacon, this.cabinet, { at: [0, 0.11, 0], size: [0.52, 0.24, 0.48] });
    this.mesh(this.beacon, new CylinderGeometry(0.042, 0.07, 2.5, 10), this.silver, [0, 1.46, 0]);
    this.mesh(this.beacon, new CylinderGeometry(0.14, 0.14, 0.24, 10), this.indicator, [
      0,
      beaconLightY,
      0,
    ]);
    this.mesh(this.beacon, new CylinderGeometry(0.17, 0.16, 0.07, 10), this.steel, [0, 2.88, 0]);
    const { halo, haloMap, haloMaterial } = beaconHalo();
    this.beacon.add(halo);
    this.resources.add(haloMap);
    this.resources.add(haloMaterial);
    const panel = this.box(this.beacon, this.finish(0x394956), {
      at: [-0.23, 1.9, 0],
      size: [0.63, 0.05, 0.47],
    });
    panel.rotation.z = 0.47;
  }

  private buildRidge(hatch: DigSite, destination: DigSite, yaw: number, height: Height) {
    const distance = Math.hypot(destination.x - hatch.x, destination.z - hatch.z);
    const spacing = Math.max(2.5, distance * 0.055);
    const rock = this.finish(0x716e68);
    for (const sign of [-1, 1]) {
      const x = destination.x + sign * spacing * Math.cos(yaw) - 2 * Math.sin(yaw);
      const z = destination.z - sign * spacing * Math.sin(yaw) - 2 * Math.cos(yaw);
      const ground = height(x, z);
      let crest = ground + Math.max(3, distance * (sign > 0 ? 0.096 : 0.065));
      // The shelter viewport and field sketch both point at these fins. Make
      // their crowns break the intervening skyline from that particular seat.
      for (let t = 0.06; t < 1; t += 0.04) {
        const h = height(this.eye.x + (x - this.eye.x) * t, this.eye.z + (z - this.eye.z) * t);
        crest = Math.max(
          crest,
          this.eye.y + (h - this.eye.y) / t + distance * (sign > 0 ? 0.07 : 0.04)
        );
      }
      const h = crest - ground,
        r = Math.min(spacing * 0.73, Math.max(1.15, h * 0.35));
      const mesh = this.mesh(
        this.root,
        rockFin({ radius: r, height: h, lean: sign * r * 0.32 }),
        rock,
        [x, ground - 0.14, z]
      );
      mesh.rotation.y = yaw;
      const halfHeight = h * 0.39;
      this.spires.push({ x, y: ground + halfHeight, z, radius: r * 0.51, halfHeight });
    }
    const middleHeight = (this.spires[0].y + this.spires[1].y) * 0.5;
    this.gaze.set(destination.x, middleHeight, destination.z);
    const seam = glassSeam(destination, yaw, height);
    const glass = this.finish(0xb85c2e, 0.12);
    glass.side = DoubleSide;
    this.mesh(this.root, seam, glass);
    const trayX = destination.x + 2.25;
    this.root.add(this.coreTray);
    this.coreTray.position.set(trayX, height(trayX, destination.z) + 0.05, destination.z);
    this.mesh(
      this.coreTray,
      new CylinderGeometry(0.09, 0.09, 0.28, 10),
      this.silver,
      [0, 0.02, 0]
    ).rotation.z = 1.4;
  }

  private buildRoom() {
    const room = this.room;
    const front = -1.82,
      width = 4.7,
      depth = 4.3;
    const trimZ = front + 0.09,
      windowHeight = 1.32,
      panelDepth = 0.15;
    this.box(room, this.cabinet, { at: [0, -0.09, 0], size: [width, 0.18, depth] });
    this.box(room, this.lining, { at: [0, 2.68, 0], size: [width, 0.16, depth] });
    for (const side of [-1, 1])
      this.box(room, this.lining, { at: [side * 2.31, 1.3, 0], size: [0.13, 2.76, depth] });
    this.box(room, this.lining, { at: [0, 0.5, front], size: [width, 1, panelDepth] });
    this.box(room, this.lining, { at: [0, 2.5, front], size: [width, 0.48, panelDepth] });
    for (const side of [-1, 1]) {
      this.box(room, this.lining, {
        at: [side * 1.79, 1.63, front],
        size: [1.12, windowHeight, panelDepth],
      });
      this.box(room, this.cabinet, {
        at: [side * 1.18, 1.62, trimZ],
        size: [0.11, windowHeight, 0.16],
      });
    }
    for (const y of [1, 2.26])
      this.box(room, this.cabinet, { at: [0, y, trimZ], size: [2.47, 0.11, 0.16] });
    for (const z of [-1.1, 0.15, 1.4]) {
      this.box(room, this.cabinTrim, { at: [0, 2.53, z], size: [4.52, 0.1, 0.1] });
      for (const side of [-1, 1])
        this.box(room, this.cabinTrim, { at: [side * 2.2, 1.25, z], size: [0.1, 2.6, 0.1] });
    }
    const mountingZ = front + 0.25;
    this.buildRack(mountingZ);
    this.box(room, this.cabinTrim, { at: [0, 0.7, front + 0.19], size: [2.42, 0.62, 0.11] });
    this.mountNotes(mountingZ);
  }

  private buildRack(mountingZ: number) {
    // Empty brackets on the bulkhead frame the canister that arrives in the rover.
    const rack = new Group();
    rack.position.set(1.57, 0.45, mountingZ);
    this.room.add(rack);
    this.box(rack, this.cabinet, { at: [0, 0.75, 0], size: [0.67, 1.49, 0.1] });
    for (const y of [0.32, 0.89])
      this.box(rack, this.silver, { at: [0, y, 0.12], size: [0.63, 0.06, 0.23] });
    rack.add(this.cylinder);
    const tankZ = 0.2,
      tankRadius = 0.18;
    this.mesh(
      this.cylinder,
      new CylinderGeometry(tankRadius, tankRadius, 0.75, 16),
      this.indicator,
      [0, 0.71, tankZ]
    );
    this.mesh(this.cylinder, new CylinderGeometry(0.064, tankRadius, 0.14, 16), this.silver, [
      0,
      1.155,
      tankZ,
    ]);
    this.mesh(this.cylinder, new CylinderGeometry(0.105, 0.105, 0.055, 12), this.amber, [
      0,
      1.25,
      tankZ,
    ]);
    for (const y of [0.46, 0.93])
      this.mesh(this.cylinder, new CylinderGeometry(0.184, 0.184, 0.056, 16), this.steel, [
        0,
        y,
        tankZ,
      ]);
  }

  private mountNotes(z: number) {
    const texture = shelterSketch();
    if (!texture) return;
    const mat = new MeshBasicMaterial({ map: texture });
    this.resources.add(texture);
    this.resources.add(mat);
    this.mesh(this.room, new PlaneGeometry(2.32, 0.575), mat, [0, 0.7, z + 0.005]);
    const loader = new TextureLoader();
    // The print is a portrait rendered with the same pressure suits and LM as the field scene.
    const photo = loader.load(new URL('./textures/survey-crew.webp', import.meta.url).href);
    photo.colorSpace = SRGBColorSpace;
    const print = new MeshBasicMaterial({ map: photo, color: 0xe4dac3 });
    this.resources.add(photo);
    this.resources.add(print);
    this.mesh(this.room, new PlaneGeometry(0.638, 0.414), print, [-0.788, 0.737, z + 0.009]);
    const cloth = loader.load(new URL('../rover/textures/beta-cloth.webp', import.meta.url).href);
    cloth.colorSpace = SRGBColorSpace;
    cloth.wrapS = cloth.wrapT = RepeatWrapping;
    cloth.repeat.set(2, 1);
    this.lining.map = cloth;
    this.lining.emissiveMap = cloth;
    this.lining.bumpMap = cloth;
    this.lining.bumpScale = 0.002;
    this.resources.add(cloth);
  }

  sync(state: ShelterView) {
    this.room.visible = state.inside;
    this.entrance.visible = !state.inside;
    this.cableSections.forEach((section, i) => {
      section.visible = state.cableStrokes > i || state.hatchStrokes > 0;
    });
    this.foil.position.y = this.foilHeight - (state.cableStrokes ? 0.25 : 0);
    this.hatch.visible = state.hatchStrokes > 0;
    this.beacon.visible = state.cacheInstalled;
    this.cylinder.visible = state.cacheInstalled;
    this.coreTray.visible = state.glassCollected;
  }

  setInteriorCamera(camera: PerspectiveCamera) {
    camera.position.copy(this.eye);
    camera.lookAt(this.gaze);
  }

  dispose() {
    this.root.removeFromParent();
    for (const resource of this.resources) resource.dispose();
  }
}
