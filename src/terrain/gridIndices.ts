import type { CardinalDirection } from './LodUtils';

export type StitchSteps = Record<CardinalDirection, number>;

/** A stitched edge owns one cell of the grid, including at a shared corner. */
export function edgeInset(step = 1) {
  return step > 1 ? 1 : 0;
}

/** Write the regular part in row-major order, leaving one cell for each stitched border. */
export function writeGridQuads(indices: Uint32Array, resolution: number, steps?: StitchSteps) {
  const side = resolution + 1;
  const firstRow = edgeInset(steps?.north);
  const firstColumn = edgeInset(steps?.west);
  const endRow = resolution - edgeInset(steps?.south);
  const endColumn = resolution - edgeInset(steps?.east);
  let cursor = 0;
  for (let z = firstRow; z < endRow; z++) {
    const row = z * side;
    for (let x = firstColumn; x < endColumn; x++) {
      const a = row + x;
      const c = a + side;
      indices[cursor++] = a;
      indices[cursor++] = c;
      indices[cursor++] = a + 1;
      indices[cursor++] = a + 1;
      indices[cursor++] = c;
      indices[cursor++] = c + 1;
    }
  }
  return cursor;
}
