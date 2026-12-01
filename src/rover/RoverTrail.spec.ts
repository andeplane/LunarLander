import { type InstancedMesh, Matrix4, Vector3 } from 'three';
import { afterEach, expect, it, vi } from 'vitest';
import type { RoverBody } from './RoverBody';
import { RoverTrail } from './RoverTrail';

afterEach(() => vi.unstubAllGlobals());

it('removes tracks crossing an excavation while keeping distant tracks and reusing the pool', () => {
  const brush = {
    createLinearGradient: () => ({ addColorStop() {} }),
    fillRect() {},
    beginPath() {},
    moveTo() {},
    lineTo() {},
    stroke() {},
  };
  vi.stubGlobal('document', { createElement: () => ({ getContext: () => brush }) });
  const trail = new RoverTrail((_x, _z, out) => {
    out.set([0, 1, 0, 0]);
    return true;
  });
  const contacts = [new Vector3(0.8, 0, 0), new Vector3(5, 0, 0)];
  const rover = { elapsed: 1, contacts, contacting: [true, true], speed: 0 };
  trail.update(rover as RoverBody);
  for (const p of contacts) p.x += 1;
  rover.elapsed++;
  trail.update(rover as RoverBody);
  const tracks = trail.root.children[0] as InstancedMesh;
  const matrix = new Matrix4();
  tracks.getMatrixAt(1, matrix);
  const distant = matrix.clone();
  expect(tracks.count).toBe(2);
  trail.erase({ x: 0, z: 0 }, 1); // first stamp's centre is outside, but its edge overlaps
  tracks.getMatrixAt(0, matrix);
  expect(matrix.getMaxScaleOnAxis()).toBe(0);
  tracks.getMatrixAt(1, matrix);
  expect(matrix.equals(distant)).toBe(true);
  for (const p of contacts) p.z += 0.3;
  rover.elapsed++;
  trail.update(rover as RoverBody);
  expect(tracks.count).toBe(4);
  trail.dispose();
});
