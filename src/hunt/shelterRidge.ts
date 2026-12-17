import { BufferAttribute, BufferGeometry, Vector3 } from 'three';
import type { DigSite } from '../terrain/Excavations';
import type { TerrainHeightSampler } from '../terrain/heightSampler';

// Construct a sloping, jointed basalt fin with a broken crown. Duplicate triangle
// vertices so each exposed face has a sharp edge under the low lunar sunlight.
export function rockFin({
  radius,
  height,
  lean,
}: {
  radius: number;
  height: number;
  lean: number;
}) {
  const vertices: number[] = [];
  const sides = 7;
  const rings = [0, 0.18, 0.59, 0.84, 1].map((t, row) => {
    const taper = [1, 0.94, 0.77, 0.57, 0.32][row];
    return Array.from({ length: sides }, (_, i) => {
      const a = (i * Math.PI * 2) / sides + 0.14;
      const irregular = 0.86 + 0.16 * Math.sin(i * 4.8 + row * 0.48);
      return new Vector3(
        Math.cos(a) * radius * taper * irregular + lean * t * t,
        height * (t + (row ? 0.03 * Math.sin(i * 2.5) : 0)),
        Math.sin(a) * radius * taper * 0.78 * irregular
      );
    });
  });
  const triangle = (a: Vector3, b: Vector3, c: Vector3) =>
    vertices.push(a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z);
  const crown = rings[rings.length - 1];
  const tip = new Vector3(lean, height * 1.025, 0);
  for (let i = 0; i < sides; i++) {
    const j = (i + 1) % sides;
    for (let k = 0; k < rings.length - 1; k++) {
      triangle(rings[k][i], rings[k + 1][i], rings[k][j]);
      triangle(rings[k + 1][i], rings[k + 1][j], rings[k][j]);
    }
    triangle(crown[j], crown[i], tip);
  }
  return facetedGeometry(vertices);
}

function facetedGeometry(vertices: number[]) {
  const geometry = new BufferGeometry();
  geometry.setAttribute('position', new BufferAttribute(new Float32Array(vertices), 3));
  geometry.computeVertexNormals();
  return geometry;
}

// Orange volcanic beads lie in a broken seam between the two outcrops.
export function glassSeam(
  destination: DigSite,
  yaw: number,
  height: TerrainHeightSampler['heightAt']
) {
  const centre = 9;
  const vertices: number[] = [];
  for (let i = 0; i <= 2 * centre; i++) {
    const along = (i - centre) * 0.19,
      // Leave the centre free for the scoop; these grains sit on the undug lip.
      offset = 2.16 + Math.sin(i * 0.72) * 0.05;
    const x = destination.x + along * Math.cos(yaw) + offset * Math.sin(yaw),
      z = destination.z - along * Math.sin(yaw) + offset * Math.cos(yaw);
    const width = 0.08 + 0.065 * (1 + Math.sin(i * 2.3));
    for (const [dx, dz] of [
      [-0.14, -width],
      [0.16, -0.015],
      [-0.06, width],
    ]) {
      const px = x + dx * Math.cos(yaw) + dz * Math.sin(yaw),
        pz = z - dx * Math.sin(yaw) + dz * Math.cos(yaw);
      vertices.push(px, height(px, pz) + 0.038, pz);
    }
  }
  return facetedGeometry(vertices);
}
