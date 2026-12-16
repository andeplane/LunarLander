import { Vector3 } from 'three';
import type { RockArchetype } from './rockPrototypes';
import { getBaseSphere, POSE_REFERENCE_DETAIL } from './rockSphere';

type Direction = readonly [number, number, number];
type Feature = { a: number; b: number; c: number };

/**
 * The convex body a rock is cut from: the unit sphere clipped by half-spaces
 * n·p <= d, then stretched per axis. Because it is described analytically,
 * every detail tier of a shape samples the very same silhouette.
 */
export class CutBody {
  /** Flat [nx, ny, nz, d] per plane. */
  private planes: number[] = [];
  /** Per-axis stretch applied after cutting. */
  stretch: [number, number, number] = [1, 1, 1];

  /** First clipping plane on the last ray, or -1 where the sphere wins. */
  nearestPlane = -1;

  addPlane([nx, ny, nz]: Direction, distance: number): void {
    const inv = 1 / Math.hypot(nx, ny, nz);
    this.planes.push(nx * inv, ny * inv, nz * inv, distance);
  }

  /** Radius and first clipping plane along a unit direction. */
  radius(direction: Vector3): number {
    const { x: ux, y: uy, z: uz } = direction;
    const planes = this.planes;
    let nearest = Number.POSITIVE_INFINITY;
    let first = -1;
    for (let i = 0; i < planes.length; i += 4) {
      const along = planes[i] * ux + planes[i + 1] * uy + planes[i + 2] * uz;
      if (along <= 1e-9) continue;
      const hit = planes[i + 3] / along;
      if (hit < nearest) {
        first = i;
        nearest = hit;
      }
    }
    this.nearestPlane = nearest <= 1 ? first : -1;
    return Math.min(1, nearest);
  }

  /** Flat copy of the planes ([nx, ny, nz, d] per plane, unit-sphere space). */
  getPlanes(): readonly number[] {
    return this.planes;
  }

  /** Whether a point (unit-sphere space) lies inside or on the body. */
  private contains({ x, y, z }: Vector3): boolean {
    const len = Math.hypot(x, y, z);
    if (len < 1e-9) {
      return true;
    }
    return this.radius(CutBody.unit.set(x / len, y / len, z / len)) >= len * (1 - 1e-6);
  }

  /**
   * Move a surface point lying on plane `a` (flat index) onto the edge it
   * shares with plane `b`, or onto the corner shared with `b` and `c` when
   * `c` is given (>= 0). The point at positions[offset..+2] is only replaced
   * when the target lies on the body and within `limit` of the point.
   */
  snapToFeature(positions: Float32Array, offset: number, feature: Feature, limit: number): boolean {
    const { a, b, c } = feature;
    const planes = this.planes;
    const px = positions[offset];
    const py = positions[offset + 1];
    const pz = positions[offset + 2];

    if (c >= 0) {
      const corner = CutBody.scratch;
      if (
        intersectThreePlanes(planes, feature, corner) &&
        Math.hypot(corner.x - px, corner.y - py, corner.z - pz) < limit &&
        this.contains(corner)
      ) {
        positions[offset] = corner.x;
        positions[offset + 1] = corner.y;
        positions[offset + 2] = corner.z;
        return true;
      }
    }

    // Edge: slide within plane a, straight towards plane b
    const cosAB =
      planes[a] * planes[b] + planes[a + 1] * planes[b + 1] + planes[a + 2] * planes[b + 2];
    const sinSq = 1 - cosAB * cosAB;
    if (sinSq < 1e-4) {
      return false;
    }
    const gap = planes[b + 3] - (planes[b] * px + planes[b + 1] * py + planes[b + 2] * pz);
    if (Math.abs(gap) / Math.sqrt(sinSq) >= limit) {
      return false;
    }
    const s = gap / sinSq;
    const ex = px + s * (planes[b] - cosAB * planes[a]);
    const ey = py + s * (planes[b + 1] - cosAB * planes[a + 1]);
    const ez = pz + s * (planes[b + 2] - cosAB * planes[a + 2]);
    if (!this.contains(CutBody.scratch.set(ex, ey, ez))) {
      return false;
    }
    positions[offset] = ex;
    positions[offset + 1] = ey;
    positions[offset + 2] = ez;
    return true;
  }

  private static readonly scratch = new Vector3();
  private static readonly unit = new Vector3();
}

/** Solve the intersection point of three planes (Cramer's rule). */
function intersectThreePlanes(
  planes: readonly number[],
  { a, b, c }: Feature,
  out: Vector3
): boolean {
  const ax = planes[a];
  const ay = planes[a + 1];
  const az = planes[a + 2];
  const bx = planes[b];
  const by = planes[b + 1];
  const bz = planes[b + 2];
  const cx = planes[c];
  const cy = planes[c + 1];
  const cz = planes[c + 2];
  // b × c, c × a, a × b
  const bcx = by * cz - bz * cy;
  const bcy = bz * cx - bx * cz;
  const bcz = bx * cy - by * cx;
  const det = ax * bcx + ay * bcy + az * bcz;
  if (Math.abs(det) < 1e-3) {
    return false;
  }
  const cax = cy * az - cz * ay;
  const cay = cz * ax - cx * az;
  const caz = cx * ay - cy * ax;
  const abx = ay * bz - az * by;
  const aby = az * bx - ax * bz;
  const abz = ax * by - ay * bx;
  const da = planes[a + 3];
  const db = planes[b + 3];
  const dc = planes[c + 3];
  out.x = (da * bcx + db * cax + dc * abx) / det;
  out.y = (da * bcy + db * cay + dc * aby) / det;
  out.z = (da * bcz + db * caz + dc * abz) / det;
  return true;
}

/** Random unit vector into out, uniform on the sphere. */
export function randomDirection(random: () => number, out: [number, number, number]): void {
  const y = random() * 2 - 1;
  const angle = random() * Math.PI * 2;
  const ring = Math.sqrt(Math.max(0, 1 - y * y));
  out[0] = Math.cos(angle) * ring;
  out[1] = y;
  out[2] = Math.sin(angle) * ring;
}

/** Add a plane whose normal is (nx, ny, nz) tilted randomly by up to `tilt` (rad-ish). */
function addJitteredPlane(
  body: CutBody,
  random: () => number,
  normal: Direction,
  { tilt, distance }: { tilt: number; distance: number }
): void {
  const [nx, ny, nz] = normal;
  const jitter: [number, number, number] = [0, 0, 0];
  randomDirection(random, jitter);
  const amount = tilt * random();
  body.addPlane(
    [nx + jitter[0] * amount, ny + jitter[1] * amount, nz + jitter[2] * amount],
    distance
  );
}

export function range(random: () => number, min: number, max: number): number {
  return min + (max - min) * random();
}

/** Large random cuts that slice whole corners or sides off. */
function addObliqueCuts(
  body: CutBody,
  random: () => number,
  count: number,
  [min, max]: readonly [number, number]
): void {
  const direction: [number, number, number] = [0, 0, 0];
  for (let i = 0; i < count; i++) {
    randomDirection(random, direction);
    body.addPlane(direction, range(random, min, max));
  }
}

/**
 * Small cuts placed where the body sticks out the most (its corners and
 * edges), like chips knocked off by impacts.
 */
function addChips(body: CutBody, random: () => number, count: number): void {
  const direction = new Vector3();
  const candidate: [number, number, number] = [0, 0, 0];
  const best: [number, number, number] = [0, 0, 0];
  for (let i = 0; i < count; i++) {
    let bestRadius = -1;
    for (let attempt = 0; attempt < 8; attempt++) {
      randomDirection(random, candidate);
      const r = body.radius(direction.fromArray(candidate));
      if (r > bestRadius) {
        bestRadius = r;
        best[0] = candidate[0];
        best[1] = candidate[1];
        best[2] = candidate[2];
      }
    }
    addJitteredPlane(body, random, best, {
      tilt: 0.35,
      distance: bestRadius * range(random, 0.8, 0.93),
    });
  }
}

/**
 * Cut off thin spikes. Where few planes meet at a shallow angle the body can
 * reach far out in a narrow tip that coarse meshes cannot represent (it shows
 * up as a random spike). Any direction reaching beyond `limitRatio` times the
 * mean radius gets a blunt cut across it.
 */
function trimSpikes(body: CutBody, random: () => number, limitRatio: number): void {
  const reference = getBaseSphere(POSE_REFERENCE_DETAIL).directions;
  const direction = new Vector3();
  const count = reference.length / 3;
  for (let pass = 0; pass < 8; pass++) {
    let sum = 0;
    let worst = -1;
    let worstRadius = 0;
    for (let i = 0; i < count; i++) {
      const r = body.radius(direction.fromArray(reference, i * 3));
      sum += r;
      if (r > worstRadius) {
        worstRadius = r;
        worst = i;
      }
    }
    const limit = (sum / count) * limitRatio;
    if (worstRadius <= limit) {
      return;
    }
    addJitteredPlane(
      body,
      random,
      [reference[worst * 3], reference[worst * 3 + 1], reference[worst * 3 + 2]],
      { tilt: 0.3, distance: limit * range(random, 0.8, 0.95) }
    );
  }
}

/** Build the cut planes and stretch for one shape. */
export function createCutBody(
  archetype: RockArchetype | 'fragment',
  heightRatio: number,
  random: () => number
): CutBody {
  const body = new CutBody();

  switch (archetype) {
    case 'fragment': {
      // A few deep breaks leave an asymmetric section of the parent rock. Shallow
      // cuts chip its remaining rim without creating pairs of parallel faces.
      addObliqueCuts(body, random, 2 + Math.floor(random() * 3), [0.45, 0.72]);
      addObliqueCuts(body, random, 4 + Math.floor(random() * 4), [0.72, 0.94]);
      addChips(body, random, 3);
      body.stretch = [1, heightRatio * range(random, 0.9, 1.25), range(random, 0.61, 0.96)];
      break;
    }
    case 'block':
    case 'slab': {
      // An irregular hexahedron: six roughly axis-aligned faces, each tilted
      const tilt = archetype === 'slab' ? 0.16 : 0.26;
      const axes: readonly (readonly [number, number, number])[] = [
        [1, 0, 0],
        [-1, 0, 0],
        [0, 1, 0],
        [0, -1, 0],
        [0, 0, 1],
        [0, 0, -1],
      ];
      for (const axis of axes) {
        addJitteredPlane(body, random, axis, {
          tilt: axis[1] !== 0 ? tilt * 0.6 : tilt,
          distance: range(random, 0.45, 0.6),
        });
      }
      addObliqueCuts(body, random, 1 + Math.floor(random() * 3), [0.52, 0.7]);
      addChips(body, random, 3 + Math.floor(random() * 4));
      body.stretch = [1, heightRatio * range(random, 0.95, 1.05), range(random, 0.62, 0.95)];
      break;
    }
    case 'wedge': {
      cutWedge(body, random);
      break;
    }
    default: {
      // Many shallow cuts: a worn, many-faceted cobble that keeps some of the
      // sphere between its facets
      addObliqueCuts(body, random, 12 + Math.floor(random() * 5), [0.72, 0.9]);
      addChips(body, random, 2);
      body.stretch = [1, heightRatio * range(random, 1.1, 1.25), range(random, 0.75, 0.95)];
    }
  }
  return body;
}

function cutWedge(body: CutBody, random: () => number): void {
  // A base plus three or four inward-leaning sides, optionally truncated
  addJitteredPlane(body, random, [0, -1, 0], { tilt: 0.1, distance: range(random, 0.34, 0.44) });
  const sides = 3 + Math.floor(random() * 2);
  const startAngle = random() * Math.PI * 2;
  for (let i = 0; i < sides; i++) {
    const azimuth = startAngle + (i / sides) * Math.PI * 2 + range(random, -0.3, 0.3);
    const lean = range(random, 0.35, 0.8);
    body.addPlane(
      [Math.cos(azimuth) * Math.cos(lean), Math.sin(lean), Math.sin(azimuth) * Math.cos(lean)],
      range(random, 0.3, 0.45)
    );
  }
  addJitteredPlane(body, random, [0, 1, 0], { tilt: 0.45, distance: range(random, 0.5, 0.85) });
  addObliqueCuts(body, random, 1, [0.5, 0.7]);
  addChips(body, random, 2 + Math.floor(random() * 3));
  trimSpikes(body, random, 1.6);
  body.stretch = [1, range(random, 0.85, 1.05), range(random, 0.7, 1)];
}
