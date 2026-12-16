import { IcosahedronGeometry } from 'three';
import { mergeVertices } from 'three/examples/jsm/utils/BufferGeometryUtils.js';

/** Unit-sphere vertex directions and triangle indices of a welded icosphere. */
export interface BaseSphere {
  readonly directions: Float32Array;
  readonly index: Uint32Array;
}

/** Detail of the coarse point cloud used to find a shape's resting pose. */
export const POSE_REFERENCE_DETAIL = 3;
/** Welded icospheres are immutable and tiny, so they are shared per detail. */
const baseSphereCache = new Map<number, BaseSphere>();

export function getBaseSphere(detail: number): BaseSphere {
  const cached = baseSphereCache.get(detail);
  if (cached) {
    return cached;
  }
  const raw = new IcosahedronGeometry(1, detail);
  // Weld on position only: the UV seam would otherwise keep duplicate
  // vertices that tear open as soon as they are displaced differently
  raw.deleteAttribute('uv');
  raw.deleteAttribute('normal');
  const merged = mergeVertices(raw, 1e-5);
  const position = merged.getAttribute('position');
  const directions = new Float32Array(position.count * 3);
  for (let i = 0; i < position.count; i++) {
    const x = position.getX(i);
    const y = position.getY(i);
    const z = position.getZ(i);
    const inv = 1 / Math.hypot(x, y, z);
    directions[i * 3] = x * inv;
    directions[i * 3 + 1] = y * inv;
    directions[i * 3 + 2] = z * inv;
  }
  const mergedIndex = merged.getIndex();
  const index = new Uint32Array(mergedIndex ? mergedIndex.count : 0);
  if (mergedIndex) {
    for (let i = 0; i < index.length; i++) {
      index[i] = mergedIndex.getX(i);
    }
  }
  raw.dispose();
  merged.dispose();
  const base: BaseSphere = { directions, index };
  baseSphereCache.set(detail, base);
  return base;
}

/** Mean edge length of the welded icosphere on the unit sphere. */
export function meanEdgeLength(vertexCount: number): number {
  return 1.07 * Math.sqrt((4 * Math.PI) / vertexCount);
}
