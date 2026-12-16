import { type InstancedBufferGeometry, type Mesh, PerspectiveCamera, Vector3 } from 'three';
import { describe, expect, it, type Mock, vi } from 'vitest';
import { getSharedPebbleStamps, MoonMaterial } from '../shaders/MoonMaterial';
import { MEDIUM_PEBBLE_FREQUENCY, patchTransform } from '../shaders/regolithTiling';
import { type PebbleGroundSampler, PebbleSurface } from './PebbleSurface';
import { PEBBLE_TEXTURE_PX, pebbleInWindow, pebbleView } from './pebbleLod';
import { PebbleAtlas, type PlacedPebble } from './pebblePlacement';

function atlasError(p: PlacedPebble) {
  const f = MEDIUM_PEBBLE_FREQUENCY;
  const u = p.x * f + 0.37,
    v = p.z * f + 0.11;
  const bx = Math.floor((u - 0.57735027 * v) * 3.464),
    bz = Math.floor(v * 1.15470054 * 3.464);
  let error = Infinity;
  for (const x of [bx, bx + 1])
    for (const z of [bz, bz + 1]) {
      const t = patchTransform(x, z);
      const du = t.c * u - t.s * v + t.u - p.stamp.u,
        dv = t.s * u + t.c * v + t.v - p.stamp.v;
      error = Math.min(error, Math.hypot(du - Math.round(du), dv - Math.round(dv)));
    }
  return error;
}

function centres(patch: PebbleSurface) {
  const result = new Set<string>();
  for (const mesh of patch.root.children as Mesh<InstancedBufferGeometry>[]) {
    const g = mesh.geometry,
      a = g.getAttribute('chipGround');
    for (let i = 0; i < g.instanceCount; i++)
      if (Math.hypot(a.getX(i) - 4, a.getZ(i) + 2) < 1.5)
        result.add(`${a.getX(i)},${a.getY(i)},${a.getZ(i)}`);
  }
  return result;
}

function checkRecentering(
  ground: MoonMaterial,
  patch: PebbleSurface,
  camera: Vector3,
  sample: Mock<PebbleGroundSampler>
) {
  const before = centres(patch),
    samples = sample.mock.calls.length;
  expect(before.size).toBeGreaterThan(10);
  ground.setParam('pebbleHeight', 1.3);
  expect(patch.update(camera, 0)).toBe(true);
  expect(sample).toHaveBeenCalledTimes(samples);
  camera.x = 4.02;
  patch.update(camera, 0);
  expect(centres(patch)).toEqual(before);
}

function checkVisibility(patch: PebbleSurface, camera: Vector3, ground: MoonMaterial) {
  camera.y = 32;
  expect(patch.update(camera, 0)).toBe(true);
  expect(patch.root.visible).toBe(true);
  camera.y = 800;
  patch.update(camera, 0, true, undefined, 720, -6, 6);
  expect(patch.root.visible).toBe(false);
  ground.setParam('pebbleHeight', 0);
  patch.update(camera, 0);
  expect(patch.root.visible).toBe(false);
}

function countTriangles(patch: PebbleSurface, view: PerspectiveCamera, viewportHeight: number) {
  view.updateMatrixWorld();
  patch.update(view.position, 0, true, view, viewportHeight, 0, 0);
  const counts = new Map<string, number>();
  for (const mesh of patch.root.children as Mesh<InstancedBufferGeometry>[]) {
    if (!mesh.layers.isEnabled(0)) continue;
    const geometry = mesh.geometry;
    const at = geometry.getAttribute('chipGround');
    const triangles = (geometry.getIndex()?.count ?? 0) / 3;
    for (let i = 0; i < geometry.instanceCount; i++) {
      counts.set(`${at.getX(i)},${at.getZ(i)}`, triangles);
    }
  }
  return counts;
}

function checkRefinement(
  view: PerspectiveCamera,
  triangleCounts: (height: number) => Map<string, number>
) {
  const small = triangleCounts(240);
  const large = triangleCounts(1600);
  expect(large.size).toBeGreaterThan(small.size);
  expect([...small.keys()].every((key) => large.has(key))).toBe(true);
  expect([...large].some(([key, n]) => n > 1200 && n > (small.get(key) ?? 0))).toBe(true);
  expect(Math.min(...large.values())).toBeLessThan(100);
  view.position.set(0, 45, 0);
  view.lookAt(0, 0, -1);
  const normal = triangleCounts(360);
  view.zoom = 3;
  view.updateProjectionMatrix();
  const zoomed = triangleCounts(360);
  expect(zoomed.size).toBeGreaterThan(0);
  expect([...zoomed.keys()].some((key) => !normal.has(key))).toBe(true);
}

describe('grounded pebble meshes', () => {
  it('uses the same range for horizontal, diagonal and vertical approaches', () => {
    const eye = new PerspectiveCamera(95, 2, 0.01, 1000);
    eye.lookAt(0, 0, -1);
    eye.updateMatrixWorld();
    // This stone reaches the texture handoff at exactly 50 m.
    for (const [height, horizontal] of [
      [0, 50],
      [30, 40],
      [50, 0],
    ]) {
      eye.lookAt(0, -height, -horizontal);
      eye.updateMatrixWorld();
      const footprint = pebbleView(0, 0, 50 * PEBBLE_TEXTURE_PX, eye, -height, -height);
      expect(pebbleInWindow(footprint, 0, -horizontal, 1.01, 0)).toBe(true);
      expect(pebbleInWindow(footprint, 0, -horizontal, 0.99, 0)).toBe(false);
    }
    // Within a wide field of view, turning towards or away from the stone
    // changes its optical depth while the camera-to-stone distance stays fixed.
    eye.lookAt(0, 0, -1);
    eye.updateMatrixWorld();
    const level = pebbleView(0, 0, 50 * PEBBLE_TEXTURE_PX, eye, 0, 0);
    expect(pebbleInWindow(level, 40, -30, 0.99, 0)).toBe(false);
  });

  it('puts each chip on its own atlas mark across negative coordinates and tile edges', () => {
    const atlas = new PebbleAtlas(getSharedPebbleStamps());
    const left = atlas.tile({ x: -1, z: -1, fine: false }),
      right = atlas.tile({ x: 0, z: -1, fine: false });
    expect(left.length).toBeGreaterThan(0);
    expect(right.length).toBeGreaterThan(0);
    for (const stone of [...left, ...right]) expect(atlasError(stone)).toBeLessThan(1e-6);
    expect(left.every((p) => p.x >= -4 && p.x < 0)).toBe(true);
    expect(right.every((p) => p.x >= 0 && p.x < 4)).toBe(true);
  });

  it('retains positions across a recenter and shows the available ground at a streaming boundary', () => {
    const ground = new MoonMaterial();
    const sample = vi.fn<PebbleGroundSampler>((x, z, out, i) => {
      out.set([-0.08, 1, 0.02, 0.08 * x - 0.02 * z], i);
      return x < 9;
    });
    const patch = new PebbleSurface(ground, sample);
    const camera = new Vector3(3.98, 1.7, -2);
    expect(patch.update(camera, 0)).toBe(true);
    expect(patch.root.visible).toBe(true);
    try {
      checkRecentering(ground, patch, camera, sample);
      checkVisibility(patch, camera, ground);
    } finally {
      patch.dispose();
      ground.dispose();
    }
  });

  it('refines the same visible stone when its screen footprint grows', () => {
    const ground = new MoonMaterial();
    const patch = new PebbleSurface(ground, (_x, _z, out) => {
      out.set([0, 1, 0, 0]);
      return true;
    });
    const view = new PerspectiveCamera(65, 1, 0.02, 100);
    view.position.set(0, 1.4, 0);
    view.lookAt(0, 0, -2);
    const triangleCounts = (height: number) => countTriangles(patch, view, height);
    try {
      checkRefinement(view, triangleCounts);
    } finally {
      patch.dispose();
      ground.dispose();
    }
  });
});
