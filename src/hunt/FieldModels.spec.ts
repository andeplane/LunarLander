import { Group, Mesh } from 'three';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
import { afterEach, expect, it, vi } from 'vitest';
import { type Deposit, Expedition } from './Expedition';
import { FieldModels } from './FieldModels';

afterEach(() => vi.restoreAllMocks());

function unearthSample() {
  // Skip the external Apollo model fetch while keeping the real field scene.
  vi.spyOn(GLTFLoader.prototype, 'load').mockImplementation(() => {});
  const home = { x: 1, z: 2 };
  const site: Deposit = { x: 8, z: 4, location: 'ground', strokes: 1, mineral: 'gold' };
  const mission = new Expedition(home, [site]);
  const rover = new Group();
  const field = new FieldModels(home.x, home.z, () => 0);
  field.setSites(mission, () => 1);
  field.syncSamples(mission, rover);
  const sample = field.root.children.find((part) => part instanceof Mesh);
  if (!sample) throw new Error('No specimen on the ground');
  return { field, mission, site, sample, rover };
}

it('moves the same specimen from the ground into the hand and then beside the oxygen bottle', ({
  onTestFinished,
}) => {
  const { field, mission, site, sample, rover } = unearthSample();
  onTestFinished(() => field.dispose());
  expect(sample.position.toArray()).toEqual([site.x, 1 - 0.73, site.z]);
  site.location = 'hand';
  field.syncSamples(mission, rover);
  expect(field.boots.getObjectById(sample.id)).toBe(sample);
  expect(sample.position.toArray()).toEqual([0, 0, 0]);
  mission.bottlePacked = true;
  site.location = 'cargo';
  field.syncSamples(mission, rover);
  expect(sample.parent).toBe(rover);
  expect(sample.position.toArray()).toEqual([0, 0.76, 0.94]);
});

it('reuses the display geometry and releases it once even while a specimen is on the rover', () => {
  const { field, mission, site, sample, rover } = unearthSample();
  const dispose = vi.spyOn(sample.geometry, 'dispose');
  const display: Mesh[] = [];
  field.habitat.traverse((part) => {
    if (part instanceof Mesh && part.geometry === sample.geometry) display.push(part);
  });
  site.location = 'cargo';
  field.syncSamples(mission, rover);
  field.dispose();
  expect(display).toHaveLength(1);
  expect(dispose).toHaveBeenCalledOnce();
  expect(rover.children).toHaveLength(0);
});
