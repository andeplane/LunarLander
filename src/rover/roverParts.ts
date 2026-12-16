import {
  BoxGeometry,
  type BufferGeometry,
  CatmullRomCurve3,
  CylinderGeometry,
  Euler,
  Group,
  LatheGeometry,
  type Material,
  Mesh,
  Quaternion,
  SphereGeometry,
  TubeGeometry,
  Vector2,
  Vector3,
} from 'three';
import { RoundedBoxGeometry } from 'three/addons/geometries/RoundedBoxGeometry.js';
import { mergeGeometries, mergeVertices } from 'three/addons/utils/BufferGeometryUtils.js';
export type Point = [number, number, number];
const up = new Vector3(0, 1, 0);

// Bake fixed components by finish. Hundreds of tubes, fittings and treads
// then cost one draw per material, and each wheel assembly stays articulated.
export class Parts {
  private batches = new Map<Material, BufferGeometry[]>();

  add(geo: BufferGeometry, mat: Material, at: Point, rotation?: Euler | Quaternion) {
    if (rotation instanceof Euler) geo.rotateX(rotation.x).rotateY(rotation.y).rotateZ(rotation.z);
    else if (rotation) geo.applyQuaternion(rotation);
    geo.translate(...at);
    const batch = this.batches.get(mat) ?? [];
    batch.push(geo);
    this.batches.set(mat, batch);
  }

  box(mat: Material, at: Point, size: Point, tilt = 0) {
    const radius = Math.min(...size) * 0.11;
    if (radius > 0.006) {
      const corners = new RoundedBoxGeometry(...size, 2, Math.min(radius, 0.035));
      this.add(mergeVertices(corners), mat, at, new Euler(tilt, 0, 0));
      corners.dispose();
    } else this.add(new BoxGeometry(...size), mat, at, new Euler(tilt, 0, 0));
  }

  tube(mat: Material, a: Point, b: Point, radius: number, endRadius = radius, sides = 8) {
    const axis = new Vector3(...b).sub(new Vector3(...a));
    const geo = new CylinderGeometry(endRadius, radius, axis.length(), sides);
    this.add(
      geo,
      mat,
      [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2, (a[2] + b[2]) / 2],
      new Quaternion().setFromUnitVectors(up, axis.normalize())
    );
  }

  sleeve(mat: Material, a: Point, b: Point, start: number, end: number) {
    const axis = new Vector3(...b).sub(new Vector3(...a));
    const length = axis.length(),
      profile: Vector2[] = [];
    for (let i = 0; i <= 36; i++) {
      const t = i / 36,
        taper = 0.83 + 0.17 * Math.sin(Math.PI * t);
      const folds = 1 + Math.sin(t * 37 + 0.7 * Math.sin(t * 13)) * 0.074;
      profile.push(new Vector2((start + (end - start) * t) * folds * taper, length * t));
    }
    this.add(
      new LatheGeometry(profile, 18),
      mat,
      a,
      new Quaternion().setFromUnitVectors(up, axis.normalize())
    );
  }

  hose(mat: Material, points: Point[], radius: number) {
    const path = new CatmullRomCurve3(points.map((point) => new Vector3(...point)));
    this.add(new TubeGeometry(path, 24, radius, 7, false), mat, [0, 0, 0]);
  }

  oval(mat: Material, at: Point, radii: Point, tilt = 0) {
    this.add(new SphereGeometry(1, 24, 16).scale(...radii), mat, at, new Euler(tilt, 0, 0));
  }

  finish() {
    const group = new Group();
    for (const [mat, parts] of this.batches) {
      const geo = mergeGeometries(parts);
      for (const part of parts) part.dispose();
      if (!geo) throw new Error('Incompatible rover geometry');
      const mesh = new Mesh(geo, mat);
      group.add(mesh);
    }
    return group;
  }
}
