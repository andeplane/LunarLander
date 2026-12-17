import { PerspectiveCamera, Raycaster, Vector3 } from 'three';
import { afterEach, expect, it, vi } from 'vitest';
import type { TerrainHeightSampler } from '../terrain/heightSampler';
import { ShelterModels } from './ShelterModels';

afterEach(() => vi.unstubAllGlobals());

function openShelter() {
  vi.stubGlobal('document', { createElement: () => ({ getContext: () => null }) });
  const hatch = { x: 9, z: 24 },
    destination = { x: 58, z: -51 };
  const height: TerrainHeightSampler['heightAt'] = (x, z) =>
    Math.sin(x / 60) * 1.4 + Math.cos(z / 18) * 0.8;
  const shelter = new ShelterModels({ cable: { x: 4, z: 28 }, hatch, destination }, height);
  shelter.sync({
    cableStrokes: 3,
    hatchStrokes: 3,
    cacheInstalled: true,
    inside: true,
    glassCollected: false,
  });
  return shelter;
}

it('lets the crew see both landmark fins through the actual window on an oblique traverse', ({
  onTestFinished,
}) => {
  const shelter = openShelter();
  onTestFinished(() => shelter.dispose());
  expect(shelter.spires).toHaveLength(2);
  const camera = new PerspectiveCamera(70, 0.65, 0.1, 500);
  shelter.setInteriorCamera(camera);
  camera.updateMatrixWorld(true);
  shelter.root.updateMatrixWorld(true);
  for (const spire of shelter.spires) {
    const crown = new Vector3(spire.x, spire.y + spire.halfHeight * 0.95, spire.z);
    expectClearSightline(camera, shelter, crown);
  }
});

function expectClearSightline(camera: PerspectiveCamera, shelter: ShelterModels, crown: Vector3) {
  const ndc = crown.clone().project(camera);
  expect(Math.abs(ndc.x)).toBeLessThan(0.65);
  expect(Math.abs(ndc.y)).toBeLessThan(0.6);
  const ray = new Raycaster(camera.position, crown.clone().sub(camera.position).normalize());
  const visible = shelter.root.children.filter((child) => child.visible);
  const hits = ray.intersectObjects(visible).filter((hit) => hit.object.visible);
  expect(hits[0]?.distance).toBeGreaterThan(camera.position.distanceTo(crown) - 5);
}
