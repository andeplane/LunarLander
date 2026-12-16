import { BufferAttribute, BufferGeometry, Vector3 } from 'three';

/** Triangles thinner than this (doubled area, prototype units²) are dropped. */
const DEGENERATE_AREA = 1e-9;

/** Twice the area times the unit normal, in the original triangle winding. */
export function faceNormal(
  positions: Float32Array,
  index: Uint32Array,
  i: number,
  normal: Vector3
): void {
  const a = index[i] * 3;
  const b = index[i + 1] * 3;
  const c = index[i + 2] * 3;
  const abx = positions[b] - positions[a];
  const aby = positions[b + 1] - positions[a + 1];
  const abz = positions[b + 2] - positions[a + 2];
  const acx = positions[c] - positions[a];
  const acy = positions[c + 1] - positions[a + 1];
  const acz = positions[c + 2] - positions[a + 2];
  const nx = aby * acz - abz * acy;
  const ny = abz * acx - abx * acz;
  const nz = abx * acy - aby * acx;
  normal.set(nx, ny, nz);
}

/**
 * Drop collapsed triangles (all three vertices snapped onto one edge or
 * corner). Returns the surviving indices.
 */
export function removeDegenerateTriangles(
  positions: Float32Array,
  index: Uint32Array
): Uint32Array {
  const normal = new Vector3();
  const kept = new Uint32Array(index.length);
  let write = 0;
  for (let i = 0; i < index.length; i += 3) {
    faceNormal(positions, index, i, normal);
    if (normal.lengthSq() > DEGENERATE_AREA * DEGENERATE_AREA) {
      kept[write++] = index[i];
      kept[write++] = index[i + 1];
      kept[write++] = index[i + 2];
    }
  }
  return kept.slice(0, write);
}

/** Angle between the two edges meeting at this triangle corner. */
function cornerAngle(positions: Float32Array, index: Uint32Array, corner: number): number {
  const slot = corner % 3;
  const face = corner - slot;
  const a = index[corner] * 3;
  const b = index[face + ((slot + 1) % 3)] * 3;
  const c = index[face + ((slot + 2) % 3)] * 3;
  const abx = positions[b] - positions[a];
  const aby = positions[b + 1] - positions[a + 1];
  const abz = positions[b + 2] - positions[a + 2];
  const acx = positions[c] - positions[a];
  const acy = positions[c + 1] - positions[a + 1];
  const acz = positions[c + 2] - positions[a + 2];
  const lengths = Math.hypot(abx, aby, abz) * Math.hypot(acx, acy, acz);
  if (lengths < 1e-20) {
    return 0;
  }
  return Math.acos(Math.max(-1, Math.min(1, (abx * acx + aby * acy + abz * acz) / lengths)));
}

/**
 * Build the final indexed geometry with angle-weighted vertex normals that
 * are smooth within a facet and split wherever adjacent faces meet at more
 * than the crease angle. Only vertices on such edges are duplicated, so the
 * mesh stays close to the welded vertex count while edges render crisp.
 */
export function buildCreasedGeometry(
  positions: Float32Array,
  index: Uint32Array,
  creaseAngleDeg: number
): BufferGeometry {
  const vertexCount = positions.length / 3;
  const { cornerStart, cornersOfVertex } = groupCorners(index, vertexCount);
  const groups = new SmoothingGroups(positions, index, creaseAngleDeg);
  for (let v = 0; v < vertexCount; v++) {
    groups.startVertex();
    for (let k = cornerStart[v]; k < cornerStart[v + 1]; k++) {
      groups.addCorner(cornersOfVertex[k]);
    }
  }
  return groups.geometry();
}

/** Split one welded vertex into groups sharing a representative face normal. */
class SmoothingGroups {
  private readonly normals: number[] = [];
  private readonly vertices: number[] = [];
  private readonly cosCrease: number;
  private readonly faceNormals: Float32Array;
  private readonly normal = new Vector3();
  private readonly outPositions: Float32Array;
  private readonly outNormals: Float32Array;
  private readonly outIndex: Uint32Array;
  private outCount = 0;

  constructor(
    private readonly positions: Float32Array,
    private readonly index: Uint32Array,
    creaseAngleDeg: number
  ) {
    this.cosCrease = Math.cos((creaseAngleDeg * Math.PI) / 180);
    this.faceNormals = unitNormals(positions, index);
    // Worst case every corner becomes its own vertex.
    this.outPositions = new Float32Array(index.length * 3);
    this.outNormals = new Float32Array(index.length * 3);
    this.outIndex = new Uint32Array(index.length);
  }

  startVertex(): void {
    this.normals.length = 0;
    this.vertices.length = 0;
  }

  addCorner(corner: number): void {
    const normal = this.normal.fromArray(this.faceNormals, corner - (corner % 3));
    const target = this.targetFor(this.index[corner], normal);
    const weight = cornerAngle(this.positions, this.index, corner);
    this.outNormals[target * 3] += normal.x * weight;
    this.outNormals[target * 3 + 1] += normal.y * weight;
    this.outNormals[target * 3 + 2] += normal.z * weight;
    this.outIndex[corner] = target;
  }

  private targetFor(vertex: number, normal: Vector3): number {
    const { x, y, z } = normal;
    const normals = this.normals;
    for (let g = 0; g < this.vertices.length; g++) {
      const dot = normals[g * 3] * x + normals[g * 3 + 1] * y + normals[g * 3 + 2] * z;
      if (dot >= this.cosCrease) return this.vertices[g];
    }
    const target = this.outCount++;
    normals.push(x, y, z);
    this.vertices.push(target);
    this.outPositions[target * 3] = this.positions[vertex * 3];
    this.outPositions[target * 3 + 1] = this.positions[vertex * 3 + 1];
    this.outPositions[target * 3 + 2] = this.positions[vertex * 3 + 2];
    return target;
  }

  geometry(): BufferGeometry {
    return createGeometry(
      this.outPositions.slice(0, this.outCount * 3),
      this.outNormals.slice(0, this.outCount * 3),
      this.outIndex
    );
  }
}

function unitNormals(positions: Float32Array, index: Uint32Array): Float32Array {
  const faceCount = index.length / 3;
  const normal = new Vector3();
  // Unit face normals
  const faceNormals = new Float32Array(faceCount * 3);
  for (let f = 0; f < faceCount; f++) {
    faceNormal(positions, index, f * 3, normal);
    const inv = 1 / Math.hypot(normal.x, normal.y, normal.z);
    faceNormals[f * 3] = normal.x * inv;
    faceNormals[f * 3 + 1] = normal.y * inv;
    faceNormals[f * 3 + 2] = normal.z * inv;
  }

  return faceNormals;
}

function groupCorners(index: Uint32Array, vertexCount: number) {
  const cornerCount = index.length;
  // Corners grouped per vertex (compressed rows)
  const cornerStart = new Uint32Array(vertexCount + 1);
  for (let corner = 0; corner < cornerCount; corner++) {
    cornerStart[index[corner] + 1]++;
  }
  for (let v = 0; v < vertexCount; v++) {
    cornerStart[v + 1] += cornerStart[v];
  }
  const cornersOfVertex = new Uint32Array(cornerCount);
  const fill = cornerStart.slice(0, vertexCount);
  for (let corner = 0; corner < cornerCount; corner++) {
    cornersOfVertex[fill[index[corner]]++] = corner;
  }

  return { cornerStart, cornersOfVertex };
}

function createGeometry(
  finalPositions: Float32Array,
  finalNormals: Float32Array,
  outIndex: Uint32Array
): BufferGeometry {
  const outCount = finalPositions.length / 3;
  const uvs = new Float32Array(outCount * 2);
  for (let i = 0; i < outCount; i++) {
    normalizeNormal(finalNormals, i * 3);
    // Planar footprint UVs: materials that sample by uv get something sane
    uvs[i * 2] = finalPositions[i * 3] + 0.5;
    uvs[i * 2 + 1] = finalPositions[i * 3 + 2] + 0.5;
  }

  const geometry = new BufferGeometry();
  geometry.setAttribute('position', new BufferAttribute(finalPositions, 3));
  geometry.setAttribute('normal', new BufferAttribute(finalNormals, 3));
  geometry.setAttribute('uv', new BufferAttribute(uvs, 2));
  geometry.setIndex(
    new BufferAttribute(outCount <= 65535 ? new Uint16Array(outIndex) : outIndex, 1)
  );
  geometry.computeBoundingBox();
  geometry.computeBoundingSphere();
  return geometry;
}

function normalizeNormal(normals: Float32Array, offset: number): void {
  const nx = normals[offset];
  const ny = normals[offset + 1];
  const nz = normals[offset + 2];
  const len = Math.hypot(nx, ny, nz);
  if (len > 1e-12) {
    normals[offset] = nx / len;
    normals[offset + 1] = ny / len;
    normals[offset + 2] = nz / len;
  } else {
    normals[offset + 1] = 1;
  }
}
