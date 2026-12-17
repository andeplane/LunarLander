import {
  type BufferGeometry,
  CylinderGeometry,
  IcosahedronGeometry,
  type Material,
  Mesh,
  type Object3D,
  OctahedronGeometry,
  type Vector3Tuple,
} from 'three';
import type { Mineral } from './Expedition';

export interface BoxPlacement {
  at: Vector3Tuple;
  size: [width: number, height: number, depth: number];
}

/** Attach a model part in parent-local coordinates. The caller owns the geometry and material. */
export function attachPart<M extends Material>(
  parent: Object3D,
  geometry: BufferGeometry,
  material: M,
  at: Vector3Tuple
) {
  const part = new Mesh(geometry, material);
  part.position.set(...at);
  parent.add(part);
  return part;
}

/** The sample vault and the field specimens share one geometry per mineral. */
export function createSpecimens(): Record<Mineral, BufferGeometry> {
  return {
    monazite: new IcosahedronGeometry(0.21, 0).scale(0.85, 1.05, 0.78),
    xenotime: new CylinderGeometry(0.07, 0.15, 0.32, 4).rotateZ(0.22),
    gold: new IcosahedronGeometry(0.2, 0).scale(1.22, 0.72, 0.85),
    diamond: new OctahedronGeometry(0.21),
    glass: new IcosahedronGeometry(0.18, 1).scale(1.23, 0.64, 0.85),
  };
}
