import {
  AdditiveBlending,
  BoxGeometry,
  BufferAttribute,
  BufferGeometry,
  CanvasTexture,
  CatmullRomCurve3,
  CylinderGeometry,
  DataTexture,
  DoubleSide,
  Group,
  LinearFilter,
  type Material,
  Mesh,
  MeshBasicMaterial,
  MeshStandardMaterial,
  type PerspectiveCamera,
  PlaneGeometry,
  RepeatWrapping,
  Sprite,
  SpriteMaterial,
  SRGBColorSpace,
  TextureLoader,
  TorusGeometry,
  TubeGeometry,
  Vector3,
} from 'three';
import type { DigSite } from '../terrain/Excavations';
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
type Height = (x: number, z: number) => number;

const up = new Vector3(0, 1, 0);

// Construct a sloping, jointed basalt fin with a broken crown. Duplicate triangle
// vertices so each exposed face has a sharp edge under the low lunar sunlight.
function rockFin(radius: number, height: number, lean: number) {
  const vertices: number[] = [];
  const rings = [0, 0.18, 0.59, 0.84, 1].map((t, row) => {
    const taper = [1, 0.94, 0.77, 0.57, 0.32][row];
    return Array.from({ length: 7 }, (_, i) => {
      const a = (i * Math.PI * 2) / 7 + 0.14;
      const irregular = 0.86 + 0.16 * Math.sin(i * 4.8 + row * 0.48);
      return new Vector3(
        Math.cos(a) * radius * taper * irregular + lean * t * t,
        height * (t + (row ? 0.03 * Math.sin(i * 2.5) : 0)),
        Math.sin(a) * radius * taper * 0.78 * irregular
      );
    });
  });
  const triangle = (a: Vector3, b: Vector3, c: Vector3) =>
    vertices.push(a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z);
  for (let i = 0; i < 7; i++) {
    const j = (i + 1) % 7;
    for (let k = 0; k < rings.length - 1; k++) {
      triangle(rings[k][i], rings[k + 1][i], rings[k][j]);
      triangle(rings[k + 1][i], rings[k + 1][j], rings[k][j]);
    }
    triangle(rings[4][j], rings[4][i], new Vector3(lean, height * 1.025, 0));
  }
  const geometry = new BufferGeometry();
  geometry.setAttribute('position', new BufferAttribute(new Float32Array(vertices), 3));
  geometry.computeVertexNormals();
  return geometry;
}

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

  private mesh(parent: Group, geo: BufferGeometry, mat: Material, x = 0, y = 0, z = 0) {
    this.resources.add(geo);
    const result = new Mesh(geo, mat);
    result.position.set(x, y, z);
    parent.add(result);
    return result;
  }
  private box(
    parent: Group,
    mat: Material,
    x: number,
    y: number,
    z: number,
    w: number,
    h: number,
    d: number
  ) {
    const part = this.mesh(parent, this.unitBox, mat, x, y, z);
    part.scale.set(w, h, d);
    return part;
  }
  private buildCable(cable: DigSite, hatch: DigSite, height: Height) {
    const dx = hatch.x - cable.x,
      dz = hatch.z - cable.z;
    const length = Math.hypot(dx, dz);
    const rightX = -dz / length,
      rightZ = dx / length;
    const foil = this.foil;
    this.entrance.add(foil);
    this.foilHeight = height(cable.x, cable.z) + 0.065;
    foil.position.set(cable.x, this.foilHeight, cable.z);
    foil.rotation.y = Math.atan2(-dx, -dz);
    for (let i = 0; i < 4; i++) {
      const strip = this.box(
        foil,
        i % 2 ? this.silver : this.amber,
        (i - 1.5) * 0.08,
        i * 0.032,
        0,
        0.095,
        0.033,
        0.3
      );
      strip.rotation.set(0.24, 0, (i % 2 ? 1 : -1) * 0.49);
    }
    for (let stage = 0; stage < 3; stage++) {
      const points = Array.from({ length: 9 }, (_, i) => {
        const t = (stage + i / 8) / 3;
        const bend = Math.sin(t * Math.PI * 3) * 0.24;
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
  private buildHatch(point: DigSite, height: Height) {
    const { x, z } = point;
    const y = height(x, z);
    this.entrance.add(this.hatch, this.beacon);
    this.hatch.position.set(x, y - 0.63, z);
    const normal = new Vector3(
      height(x - 0.5, z) - height(x + 0.5, z),
      1,
      height(x, z - 0.5) - height(x, z + 0.5)
    ).normalize();
    this.hatch.quaternion.setFromUnitVectors(up, normal);
    this.mesh(this.hatch, new CylinderGeometry(0.74, 0.76, 0.12, 24), this.gasket);
    this.mesh(this.hatch, new CylinderGeometry(0.64, 0.68, 0.105, 12), this.silver, 0, 0.105);
    const wheel = this.mesh(
      this.hatch,
      new TorusGeometry(0.22, 0.023, 6, 18),
      this.amber,
      0,
      0.257
    );
    wheel.rotation.x = Math.PI / 2;
    this.mesh(this.hatch, new CylinderGeometry(0.046, 0.05, 0.14, 8), this.steel, 0, 0.204);
    for (let i = 0; i < 3; i++) {
      this.box(this.hatch, this.amber, 0, 0.255, 0, 0.43, 0.027, 0.027).rotation.y =
        (i * Math.PI) / 3;
    }
    this.beacon.position.set(x + 1.65, height(x + 1.65, z) - 0.02, z);
    this.box(this.beacon, this.cabinet, 0, 0.11, 0, 0.52, 0.24, 0.48);
    this.mesh(this.beacon, new CylinderGeometry(0.042, 0.07, 2.5, 10), this.silver, 0, 1.46);
    this.mesh(this.beacon, new CylinderGeometry(0.14, 0.14, 0.24, 10), this.indicator, 0, 2.73);
    this.mesh(this.beacon, new CylinderGeometry(0.17, 0.16, 0.07, 10), this.steel, 0, 2.88);
    // A small lens flare keeps the porch light legible when the lens itself
    // projects to less than a pixel. Terrain still occludes it around ridges.
    const glow = new Uint8Array(32 * 32 * 4);
    for (let i = 0; i < 32 * 32; i++) {
      const radius = Math.hypot((i % 32) - 15.5, Math.floor(i / 32) - 15.5) / 15.5;
      glow.set([174, 255, 218, Math.round(170 * Math.max(0, 1 - radius) ** 3)], i * 4);
    }
    const haloMap = new DataTexture(glow, 32, 32);
    haloMap.magFilter = haloMap.minFilter = LinearFilter;
    haloMap.needsUpdate = true;
    const haloMaterial = new SpriteMaterial({
      map: haloMap,
      blending: AdditiveBlending,
      depthWrite: false,
    });
    const halo = new Sprite(haloMaterial);
    halo.position.set(0, 2.73, 0);
    halo.scale.setScalar(2.8);
    this.beacon.add(halo);
    this.resources.add(haloMap);
    this.resources.add(haloMaterial);
    const panel = this.box(this.beacon, this.finish(0x394956), -0.23, 1.9, 0, 0.63, 0.05, 0.47);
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
      const mesh = this.mesh(this.root, rockFin(r, h, sign * r * 0.32), rock, x, ground - 0.14, z);
      mesh.rotation.y = yaw;
      this.spires.push({ x, y: ground + h * 0.39, z, radius: r * 0.51, halfHeight: h * 0.39 });
    }
    const middleHeight = (this.spires[0].y + this.spires[1].y) * 0.5;
    this.gaze.set(destination.x, middleHeight, destination.z);
    // Orange volcanic beads lie in a broken seam between the two outcrops.
    const vertices: number[] = [];
    for (let i = 0; i < 19; i++) {
      const along = (i - 9) * 0.19,
        // Leave the centre free for the scoop; these grains sit on the undug lip.
        offset = 2.16 + Math.sin(i * 0.72) * 0.05;
      const x = destination.x + along * Math.cos(yaw) + offset * Math.sin(yaw),
        z = destination.z - along * Math.sin(yaw) + offset * Math.cos(yaw);
      const width = 0.08 + 0.065 * (1 + Math.sin(i * 2.3));
      for (const [dx, dz] of [
        [-0.14, -width],
        [0.16, -0.015],
        [-0.06, width],
      ]) {
        const px = x + dx * Math.cos(yaw) + dz * Math.sin(yaw),
          pz = z - dx * Math.sin(yaw) + dz * Math.cos(yaw);
        vertices.push(px, height(px, pz) + 0.038, pz);
      }
    }
    const seam = new BufferGeometry();
    seam.setAttribute('position', new BufferAttribute(new Float32Array(vertices), 3));
    seam.computeVertexNormals();
    const glass = this.finish(0xb85c2e, 0.12);
    glass.side = DoubleSide;
    this.mesh(this.root, seam, glass);
    this.root.add(this.coreTray);
    this.coreTray.position.set(
      destination.x + 2.25,
      height(destination.x + 2.25, destination.z) + 0.05,
      destination.z
    );
    this.mesh(
      this.coreTray,
      new CylinderGeometry(0.09, 0.09, 0.28, 10),
      this.silver,
      0,
      0.02
    ).rotation.z = 1.4;
  }

  private buildRoom() {
    const room = this.room;
    const front = -1.82;
    this.box(room, this.cabinet, 0, -0.09, 0, 4.7, 0.18, 4.3);
    this.box(room, this.lining, 0, 2.68, 0, 4.7, 0.16, 4.3);
    for (const side of [-1, 1]) this.box(room, this.lining, side * 2.31, 1.3, 0, 0.13, 2.76, 4.3);
    this.box(room, this.lining, 0, 0.5, front, 4.7, 1, 0.15);
    this.box(room, this.lining, 0, 2.5, front, 4.7, 0.48, 0.15);
    for (const side of [-1, 1]) {
      this.box(room, this.lining, side * 1.79, 1.63, front, 1.12, 1.32, 0.15);
      this.box(room, this.cabinet, side * 1.18, 1.62, front + 0.09, 0.11, 1.32, 0.16);
    }
    for (const y of [1, 2.26]) this.box(room, this.cabinet, 0, y, front + 0.09, 2.47, 0.11, 0.16);
    for (const z of [-1.1, 0.15, 1.4]) {
      this.box(room, this.cabinTrim, 0, 2.53, z, 4.52, 0.1, 0.1);
      for (const side of [-1, 1])
        this.box(room, this.cabinTrim, side * 2.2, 1.25, z, 0.1, 2.6, 0.1);
    }
    // Empty brackets on the bulkhead frame the canister that arrives in the rover.
    const rack = new Group();
    rack.position.set(1.57, 0.45, front + 0.25);
    room.add(rack);
    this.box(rack, this.cabinet, 0, 0.75, 0, 0.67, 1.49, 0.1);
    for (const y of [0.32, 0.89]) this.box(rack, this.silver, 0, y, 0.12, 0.63, 0.06, 0.23);
    rack.add(this.cylinder);
    this.mesh(
      this.cylinder,
      new CylinderGeometry(0.18, 0.18, 0.75, 16),
      this.indicator,
      0,
      0.71,
      0.2
    );
    this.mesh(
      this.cylinder,
      new CylinderGeometry(0.064, 0.18, 0.14, 16),
      this.silver,
      0,
      1.155,
      0.2
    );
    this.mesh(
      this.cylinder,
      new CylinderGeometry(0.105, 0.105, 0.055, 12),
      this.amber,
      0,
      1.25,
      0.2
    );
    for (const y of [0.46, 0.93])
      this.mesh(
        this.cylinder,
        new CylinderGeometry(0.184, 0.184, 0.056, 16),
        this.steel,
        0,
        y,
        0.2
      );
    this.box(room, this.cabinTrim, 0, 0.7, front + 0.19, 2.42, 0.62, 0.11);
    this.mountNotes(front + 0.25);
  }

  private mountNotes(z: number) {
    const canvas = document.createElement('canvas');
    canvas.width = 768;
    canvas.height = 190;
    const g = canvas.getContext('2d');
    if (!g) return;
    // Cloth-backed print mounts beside a pencil skyline sketch.
    g.fillStyle = '#35413c';
    g.fillRect(0, 0, 768, 190);
    g.fillStyle = '#cabda2';
    g.fillRect(10, 8, 228, 174);
    g.fillStyle = '#443e35';
    g.fillRect(18, 16, 212, 135);
    g.fillStyle = '#373d38';
    g.font = '13px monospace';
    g.fillText('SURVEY CREW   /   03', 23, 171);
    g.fillStyle = '#ded2b5';
    g.fillRect(252, 9, 505, 173);
    g.strokeStyle = '#584c3e';
    g.lineWidth = 3;
    g.beginPath();
    g.moveTo(271, 111);
    g.lineTo(333, 106);
    g.lineTo(374, 96);
    g.lineTo(392, 66);
    g.lineTo(402, 63);
    g.lineTo(418, 99);
    g.lineTo(483, 112);
    g.lineTo(546, 103);
    g.lineTo(568, 43);
    g.lineTo(587, 40);
    g.lineTo(608, 99);
    g.lineTo(663, 114);
    g.lineTo(737, 105);
    g.stroke();
    g.fillStyle = '#a64e32';
    g.beginPath();
    g.ellipse(488, 114, 13, 4, -0.15, 0, Math.PI * 2);
    g.fill();
    g.fillStyle = '#574b3e';
    g.font = '17px monospace';
    g.fillText('ORANGE SEAM  /  BETWEEN THE FINS', 271, 157);
    const texture = new CanvasTexture(canvas);
    texture.colorSpace = SRGBColorSpace;
    const mat = new MeshBasicMaterial({ map: texture });
    this.resources.add(texture);
    this.resources.add(mat);
    this.mesh(this.room, new PlaneGeometry(2.32, 0.575), mat, 0, 0.7, z + 0.005);
    const loader = new TextureLoader();
    // The print is a portrait rendered with the same pressure suits and LM as the field scene.
    const photo = loader.load(new URL('./textures/survey-crew.webp', import.meta.url).href);
    photo.colorSpace = SRGBColorSpace;
    const print = new MeshBasicMaterial({ map: photo, color: 0xe4dac3 });
    this.resources.add(photo);
    this.resources.add(print);
    this.mesh(this.room, new PlaneGeometry(0.638, 0.414), print, -0.788, 0.737, z + 0.009);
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
