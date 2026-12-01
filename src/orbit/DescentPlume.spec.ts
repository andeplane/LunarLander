import { expect, it } from 'vitest';
import { DescentPlume } from './DescentPlume';

it('ignites progressively, freezes when paused and cuts off on the same frame', () => {
  const plume = new DescentPlume(0.454);
  const uniforms = plume.mesh.material.uniforms;
  plume.update(0, 4);
  plume.update(1, 4 + 1 / 60);
  const ignition = uniforms.reach.value;
  expect(ignition).toBeGreaterThan(0);
  plume.update(1, 4 + 2 / 60);
  const next = uniforms.reach.value;
  expect(next).toBeGreaterThan(ignition);
  const phase = uniforms.flow.value;
  plume.update(1, 4 + 2 / 60);
  expect(uniforms.flow.value).toBe(phase);
  expect(uniforms.reach.value).toBe(next);
  plume.update(0, 4 + 2 / 60);
  expect(plume.mesh.visible).toBe(false);
  plume.update(0.15, 4 + 3 / 60);
  expect(plume.mesh.visible).toBe(true);
  expect(uniforms.reach.value).toBeLessThan(ignition);
  plume.dispose();
});
