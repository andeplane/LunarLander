import alea from 'alea';
import { createNoise3D } from 'simplex-noise';
import { type BufferGeometry, Vector3 } from 'three';
import { type CutBody, createCutBody } from './rockBody';
import { buildCreasedGeometry, faceNormal, removeDegenerateTriangles } from './rockGeometry';
import { inertiaTensor, principalAxis, restingRotation } from './rockPose';
import { type RockArchetype, rockArchetype, rockHeightRatio } from './rockPrototypes';
import { type BaseSphere, getBaseSphere, meanEdgeLength } from './rockSphere';
import { BEVEL_STRIP, RockSurface, SNAP_STRIP_RATIO } from './rockSurface';

/**
 * Options controlling procedural rock generation.
 * Shared by generate(), generateLibrary() and createLibraryBuilder().
 */
export interface RockLibraryOptions {
  /** Small broken fragments have oblique fracture faces and an uneven crown. */
  archetype?: RockArchetype | 'fragment';
  /**
   * Icosphere subdivision frequency of the starting mesh. The result has at
   * most 20·(detail+1)² triangles (fewer once collapsed ones are removed).
   */
  detail?: number;
  /** Scale of the surface relief (undulation, ledges, dents, pits, grain; default 1, 0 = none). */
  roughness?: number;
  /** Scale of the edge rounding width (default 1, 0 = razor-sharp polytope edges). */
  bevel?: number;
  /** Faces meeting at more than this angle (degrees) get a hard edge (default 38). */
  creaseAngle?: number;
  /**
   * How far (as a fraction of the mesh edge length) a vertex may move to land
   * exactly on an edge or corner of the cut body (default 1.5, 0 disables).
   * Only edges whose rounding is narrower than the mesh spacing are snapped:
   * wider, worn edges are resolved by the plain sampling.
   */
  edgeSnap?: number;
}

/**
 * Incremental rock-library builder returned by RockBuilder.createLibraryBuilder().
 * Builds one prototype per buildNext() call so the work can be spread across
 * idle time instead of blocking the main thread in one long synchronous burst.
 *
 * Prototype i is identical to generateLibrary(count, options)[i] and to
 * generate(i, options): generation is seeded per index.
 */
export interface RockLibraryBuilder {
  /** Number of prototypes built so far. */
  readonly builtCount: number;
  /** Total number of prototypes this builder will produce. */
  readonly total: number;
  /**
   * Build the next prototype in sequence.
   * Returns null once the library is complete (or the builder was disposed).
   */
  buildNext(): BufferGeometry | null;
  /** Stop the builder without finishing the library. */
  dispose(): void;
}

const DEFAULT_DETAIL = 3;
const DEFAULT_CREASE_ANGLE_DEG = 38;
const DEFAULT_EDGE_SNAP = 1.5;
const UNFOLD_PASSES = 4;
const INWARD_TOLERANCE = 1e-12;
const MIN_SURFACE_RADIUS = 0.05;
const MIN_EXTENT = 1e-9;

/**
 * Sample the body along every icosphere direction and pull the mesh onto the
 * body's edges: wherever a mesh edge connects two different cut planes, both
 * its ends are moved onto the line (or corner) where those planes meet.
 * Facets therefore end in a straight edge instead of a zig-zag of triangles
 * straddling it. Edges whose rounding is wider than the mesh spacing are
 * left alone: plain sampling already resolves them.
 *
 * Positions are written in unit-sphere space on the sharp body; generate()
 * then moves each vertex along its (stretched) direction onto the rounded,
 * relief-covered surface.
 */
function sampleBody(
  body: CutBody,
  surface: RockSurface,
  base: BaseSphere,
  edgeSnap: number,
  positions: Float32Array
): void {
  const { directions } = base;
  const vertexCount = directions.length / 3;
  // Flat index of the plane each vertex lies on (-1: the uncut sphere)
  const direction = new Vector3();
  const plane = new Int32Array(vertexCount);
  for (let i = 0; i < vertexCount; i++) {
    sampleRay(body, directions, positions, i * 3, direction);
    plane[i] = body.nearestPlane;
  }
  if (edgeSnap <= 0) {
    return;
  }

  const snapDistance = edgeSnap * meanEdgeLength(vertexCount);
  excludeWideBevels(body, surface, base, positions, plane);
  const { otherA, otherB } = adjacentPlanes(plane, base.index);
  const feature = { a: -1, b: -1, c: -1 };
  for (let i = 0; i < vertexCount; i++) {
    if (otherA[i] < 0) {
      continue;
    }
    const o = i * 3;
    const limit = snapDistance * Math.hypot(positions[o], positions[o + 1], positions[o + 2]);
    feature.a = plane[i];
    feature.b = otherA[i];
    feature.c = otherB[i];
    if (!body.snapToFeature(positions, o, feature, limit) && feature.c >= 0) {
      feature.b = feature.c;
      feature.c = -1;
      body.snapToFeature(positions, o, feature, limit);
    }
  }
  unfoldSnappedTriangles(body, base, positions);
}

function excludeWideBevels(
  body: CutBody,
  surface: RockSurface,
  base: BaseSphere,
  positions: Float32Array,
  plane: Int32Array
): void {
  const vertexCount = plane.length;
  const { directions } = base;
  const meshEdge = meanEdgeLength(vertexCount);
  const [sx, sy, sz] = body.stretch;
  const meanStretch = (sx + sy + sz) / 3;
  const direction = new Vector3();
  // Vertices on edges that are rounded wider than the mesh spacing stay put
  for (let i = 0; i < vertexCount; i++) {
    if (plane[i] < 0) {
      continue;
    }
    const o = i * 3;
    direction.set(directions[o] * sx, directions[o + 1] * sy, directions[o + 2] * sz);
    direction.multiplyScalar(1 / Math.hypot(direction.x, direction.y, direction.z));
    const strip = BEVEL_STRIP * surface.bevelAt(direction);
    const spacing =
      meshEdge * meanStretch * Math.hypot(positions[o], positions[o + 1], positions[o + 2]);
    if (strip > SNAP_STRIP_RATIO * spacing) {
      plane[i] = -1;
    }
  }
}

function adjacentPlanes(plane: Int32Array, index: Uint32Array) {
  const vertexCount = plane.length;
  // Up to two other planes reached through a mesh edge, per vertex
  const otherA = new Int32Array(vertexCount).fill(-1);
  const otherB = new Int32Array(vertexCount).fill(-1);
  for (let i = 0; i < index.length; i += 3) {
    for (let k = 0; k < 3; k++) {
      const v = index[i + k];
      const neighbourPlane = plane[index[i + ((k + 1) % 3)]];
      const own = plane[v];
      if (own < 0 || neighbourPlane < 0 || neighbourPlane === own) {
        continue;
      }
      if (otherA[v] < 0) {
        otherA[v] = neighbourPlane;
      } else if (otherA[v] !== neighbourPlane && otherB[v] < 0) {
        otherB[v] = neighbourPlane;
      }
    }
  }

  return { otherA, otherB };
}

/**
 * Snapping can drag a vertex across its neighbours and turn a triangle
 * inside out. The body is convex around the origin, so such a triangle is
 * easy to spot: its normal points inwards. Its vertices are put back on
 * their plain radial sample, repeating until no folded triangle is left.
 */
function unfoldSnappedTriangles(body: CutBody, base: BaseSphere, positions: Float32Array): void {
  const { directions, index } = base;
  const normal = new Vector3();
  const direction = new Vector3();
  for (let pass = 0; pass < UNFOLD_PASSES; pass++) {
    let folded = false;
    for (let i = 0; i < index.length; i += 3) {
      const a = index[i] * 3;
      faceNormal(positions, index, i, normal);
      const outward =
        normal.x * positions[a] + normal.y * positions[a + 1] + normal.z * positions[a + 2];
      if (outward < -INWARD_TOLERANCE) {
        folded = true;
        for (let k = 0; k < 3; k++) {
          const o = index[i + k] * 3;
          sampleRay(body, directions, positions, o, direction);
        }
      }
    }
    if (!folded) {
      return;
    }
  }
}

function sampleRay(
  body: CutBody,
  directions: Float32Array,
  positions: Float32Array,
  offset: number,
  direction: Vector3
): void {
  direction.fromArray(directions, offset);
  const radius = body.radius(direction);
  direction.multiplyScalar(radius).toArray(positions, offset);
}

function projectSurface(point: Vector3, body: CutBody, surface: RockSurface): void {
  const [sx, sy, sz] = body.stretch;
  // Direction of the (snapped) sample in the shape's proportions
  let x = point.x * sx;
  let y = point.y * sy;
  let z = point.z * sz;
  const len = Math.hypot(x, y, z);
  if (len > 1e-9) {
    // Onto the rounded body, then out or in by the relief: both radial,
    // so the surface stays star-shaped around the center
    const vx = x / len;
    const vy = y / len;
    const vz = z / len;
    point.set(vx, vy, vz);
    const r = surface.shapeRadius(point, surface.bevelAt(point));
    const radius = Math.max(MIN_SURFACE_RADIUS, r + surface.relief(point.multiplyScalar(r)));
    x = vx * radius;
    y = vy * radius;
    z = vz * radius;
  }

  point.set(x, y, z);
}

function rotateToRest(point: Vector3, rotation: number[]): void {
  const { x, y, z } = point;
  point.set(
    rotation[0] * x + rotation[1] * y + rotation[2] * z,
    rotation[3] * x + rotation[4] * y + rotation[5] * z,
    rotation[6] * x + rotation[7] * y + rotation[8] * z
  );
}

function normalizeFootprint(
  positions: Float32Array,
  min: Vector3,
  max: Vector3,
  heightRatio: number
): void {
  const vertexCount = positions.length / 3;
  // Normalize: unit footprint, base on y = 0, canonical height
  const horizontalScale = 1 / Math.max(max.x - min.x, max.z - min.z, MIN_EXTENT);
  const verticalScale = heightRatio / Math.max(max.y - min.y, MIN_EXTENT);
  const centerX = (min.x + max.x) / 2;
  const centerZ = (min.z + max.z) / 2;
  for (let i = 0; i < vertexCount; i++) {
    const o = i * 3;
    positions[o] = (positions[o] - centerX) * horizontalScale;
    positions[o + 1] = (positions[o + 1] - min.y) * verticalScale;
    positions[o + 2] = (positions[o + 2] - centerZ) * horizontalScale;
  }
}

/**
 * RockBuilder generates procedural lunar boulders.
 *
 * Algorithm
 * 1. Describe the rock as a convex body: the unit sphere clipped by random
 *    half-spaces (big cuts make the faces, small "chip" cuts knock corners
 *    off), stretched per axis into a block, slab, wedge or cobble.
 * 2. Turn it into a natural surface (RockSurface): edges and corners
 *    rounded by a smooth-min of the plane distances, worn on some edges and
 *    crisp on others, plus radial relief (face undulation, fracture ledges,
 *    spall scars, zap pits, joint cracks, grain) band-limited to the mesh
 *    resolution.
 * 3. Sample that surface along the directions of a welded icosphere of the
 *    requested detail, snapping vertices onto the body's edges and corners
 *    where the rounding is narrower than the mesh spacing, so crisp edges
 *    stay straight at any triangle count.
 * 4. Stand the rock on its broadest face (stable axis → +Y), put its base
 *    on y = 0 and normalize it to a unit footprint and the shape's
 *    canonical height (see rockHeightRatio).
 * 5. Compute normals that are smooth across rounded edges and relief and
 *    hard across crisp edges.
 *
 * Everything is seeded: the same (seed, detail) always yields the same
 * mesh, and all details of a seed share one surface, silhouette and pose
 * (coarse details sample it more coarsely).
 */
// biome-ignore lint/complexity/noStaticOnlyClass: Static class kept as the public namespace used across the app
export class RockBuilder {
  /**
   * Generate a single rock prototype.
   *
   * The result rests on y = 0 with +Y up, is centered in X/Z, has a largest
   * horizontal extent of 1 and a height of rockHeightRatio(seed).
   *
   * @param seed - Shape id / random seed for this rock
   * @param options - Rock generation options
   */
  static generate(seed: number, options: RockLibraryOptions = {}): BufferGeometry {
    const {
      detail = DEFAULT_DETAIL,
      roughness = 1,
      bevel = 1,
      creaseAngle = DEFAULT_CREASE_ANGLE_DEG,
      edgeSnap = DEFAULT_EDGE_SNAP,
    } = options;

    const random = alea(seed);
    const noise3D = createNoise3D(random);
    const heightRatio = rockHeightRatio(seed);
    const body = createCutBody(options.archetype ?? rockArchetype(seed), heightRatio, random);
    const rotation = restingRotation(body);

    const base = getBaseSphere(detail);
    const vertexCount = base.directions.length / 3;
    const positions = new Float32Array(vertexCount * 3);

    const [sx, sy, sz] = body.stretch;

    // Drawn after the body so the body (and with it the pose) does not
    // depend on the surface parameters
    const surface = new RockSurface(body, noise3D, random, { roughness, bevel });
    const meshEdge = meanEdgeLength(vertexCount);
    surface.setSpacing(meshEdge * 0.5 * ((sx + sy + sz) / 3));

    sampleBody(body, surface, base, edgeSnap, positions);

    const min = new Vector3().setScalar(Number.POSITIVE_INFINITY);
    const max = new Vector3().setScalar(Number.NEGATIVE_INFINITY);
    const point = new Vector3();
    for (let i = 0; i < positions.length; i += 3) {
      point.fromArray(positions, i);
      projectSurface(point, body, surface);
      rotateToRest(point, rotation);
      point.toArray(positions, i);
      // Keep full precision for bounds before normalizing the Float32 samples.
      min.min(point);
      max.max(point);
    }
    normalizeFootprint(positions, min, max, heightRatio);
    const index = removeDegenerateTriangles(positions, base.index);
    return buildCreasedGeometry(positions, index, creaseAngle);
  }

  /**
   * Calculate the stable axis of a rock geometry: the principal axis with
   * the largest moment of inertia, i.e. the direction along which the rock
   * is flattest and that points up when it rests on its broadest face.
   *
   * @param geometry - BufferGeometry to analyze
   * @returns Normalized Vector3 representing the stable axis
   */
  static calculateStableAxis(geometry: BufferGeometry): Vector3 {
    const position = geometry.getAttribute('position');
    return principalAxis(inertiaTensor(position.array, position.count));
  }

  /**
   * Generate a library of rock prototype geometries (seeds 0..count-1).
   *
   * @param count - Number of prototypes to generate
   * @param options - Rock generation options (optional)
   */
  static generateLibrary(count: number, options?: RockLibraryOptions): BufferGeometry[] {
    const builder = RockBuilder.createLibraryBuilder(count, options);
    const library: BufferGeometry[] = [];
    let geometry = builder.buildNext();
    while (geometry) {
      library.push(geometry);
      geometry = builder.buildNext();
    }
    return library;
  }

  /**
   * Create an incremental library builder that produces the exact same
   * prototypes as generateLibrary(count, options), one buildNext() call at
   * a time, so callers can spread the work across idle callbacks or frames.
   *
   * @param count - Number of prototypes the builder will produce
   * @param options - Rock generation options (optional)
   */
  static createLibraryBuilder(count: number, options?: RockLibraryOptions): RockLibraryBuilder {
    let next = 0;
    let disposed = false;
    return {
      total: count,
      get builtCount(): number {
        return next;
      },
      buildNext(): BufferGeometry | null {
        if (disposed || next >= count) {
          return null;
        }
        return RockBuilder.generate(next++, options);
      },
      dispose(): void {
        disposed = true;
      },
    };
  }
}
