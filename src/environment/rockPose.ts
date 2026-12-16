import { Matrix3, Vector3 } from 'three';
import type { CutBody } from './rockBody';
import { getBaseSphere, POSE_REFERENCE_DETAIL } from './rockSphere';

/**
 * Inertia tensor of a point cloud about its centroid (unit mass per point).
 * I_ij = Σ [δ_ij·r² − x_i·x_j]
 */
export function inertiaTensor(points: ArrayLike<number>, count: number): Matrix3 {
  let cx = 0;
  let cy = 0;
  let cz = 0;
  for (let i = 0; i < count; i++) {
    cx += points[i * 3];
    cy += points[i * 3 + 1];
    cz += points[i * 3 + 2];
  }
  cx /= count;
  cy /= count;
  cz /= count;

  let Ixx = 0;
  let Iyy = 0;
  let Izz = 0;
  let Ixy = 0;
  let Ixz = 0;
  let Iyz = 0;
  for (let i = 0; i < count; i++) {
    const x = points[i * 3] - cx;
    const y = points[i * 3 + 1] - cy;
    const z = points[i * 3 + 2] - cz;
    const r2 = x * x + y * y + z * z;
    Ixx += r2 - x * x;
    Iyy += r2 - y * y;
    Izz += r2 - z * z;
    Ixy -= x * y;
    Ixz -= x * z;
    Iyz -= y * z;
  }
  const invN = 1 / count;
  return new Matrix3().set(
    Ixx * invN,
    Ixy * invN,
    Ixz * invN,
    Ixy * invN,
    Iyy * invN,
    Iyz * invN,
    Ixz * invN,
    Iyz * invN,
    Izz * invN
  );
}

/**
 * Deterministic restart directions for power iteration, tried in order when
 * the iterated vector collapses to zero (initial guess orthogonal to the
 * dominant eigenvector). Math.random() here would make rock orientations
 * differ between sessions.
 */
const POWER_ITERATION_RESTARTS: readonly Vector3[] = [
  new Vector3(0, 1, 0),
  new Vector3(0, 0, 1),
  new Vector3(1, 1, 1).normalize(),
];

/** Eigenvector of the largest eigenvalue, by power iteration. */
export function principalAxis(tensor: Matrix3): Vector3 {
  const v = new Vector3(1, 0, 0);
  const temp = new Vector3();
  const e = tensor.elements;
  let restartCount = 0;

  for (let iter = 0; iter < 20; iter++) {
    temp.set(
      e[0] * v.x + e[3] * v.y + e[6] * v.z,
      e[1] * v.x + e[4] * v.y + e[7] * v.z,
      e[2] * v.x + e[5] * v.y + e[8] * v.z
    );
    const len = temp.length();
    if (len < 1e-6) {
      v.copy(POWER_ITERATION_RESTARTS[restartCount % POWER_ITERATION_RESTARTS.length]);
      restartCount++;
      continue;
    }
    v.copy(temp).multiplyScalar(1 / len);
  }
  return v.normalize();
}

/**
 * Rotation (rows = new X, Y, Z axes) that stands a shape on its broadest
 * face: the stable axis becomes +Y, pointing away from the flatter end.
 * Computed from a fixed coarse sampling of the analytic body, so every
 * detail tier of a shape gets exactly the same pose.
 */
export function restingRotation(body: CutBody): number[] {
  const reference = getBaseSphere(POSE_REFERENCE_DETAIL).directions;
  const count = reference.length / 3;
  const direction = new Vector3();
  const cloud = new Float32Array(reference.length);
  const [sx, sy, sz] = body.stretch;
  for (let i = 0; i < count; i++) {
    const ux = reference[i * 3];
    const uy = reference[i * 3 + 1];
    const uz = reference[i * 3 + 2];
    const r = body.radius(direction.set(ux, uy, uz));
    cloud[i * 3] = ux * r * sx;
    cloud[i * 3 + 1] = uy * r * sy;
    cloud[i * 3 + 2] = uz * r * sz;
  }

  const up = principalAxis(inertiaTensor(cloud, count));

  // The broad face goes down: compare how many samples sit near each end
  let min = Number.POSITIVE_INFINITY;
  let max = Number.NEGATIVE_INFINITY;
  for (let i = 0; i < count; i++) {
    const t = cloud[i * 3] * up.x + cloud[i * 3 + 1] * up.y + cloud[i * 3 + 2] * up.z;
    min = Math.min(min, t);
    max = Math.max(max, t);
  }
  const band = (max - min) * 0.15;
  let nearMin = 0;
  let nearMax = 0;
  for (let i = 0; i < count; i++) {
    const t = cloud[i * 3] * up.x + cloud[i * 3 + 1] * up.y + cloud[i * 3 + 2] * up.z;
    if (t < min + band) {
      nearMin++;
    }
    if (t > max - band) {
      nearMax++;
    }
  }
  if (nearMax > nearMin) {
    up.negate();
  }

  // Right-handed basis around `up` (X × Y = Z keeps the triangle winding)
  const helper = Math.abs(up.x) < 0.9 ? new Vector3(1, 0, 0) : new Vector3(0, 0, 1);
  const axisX = helper.sub(up.clone().multiplyScalar(helper.dot(up))).normalize();
  const axisZ = new Vector3().crossVectors(axisX, up);
  return [axisX.x, axisX.y, axisX.z, up.x, up.y, up.z, axisZ.x, axisZ.y, axisZ.z];
}
