/**
 * Bakes the procedural rock prototype library of the web game into a binary
 * resource for the native renderer, so both draw the very same rocks.
 *
 * Run from the repository root: npx tsx native/scripts/bake-rocks.ts
 *
 * Format (little endian):
 *   "QMRK" u32 version=1 u32 entryCount
 *   per entry: u32 detail, u32 shape, u32 vertexCount, u32 indexCount,
 *              f32 position[3*v], f32 normal[3*v], u32 index[indexCount]
 */
import { writeFileSync } from 'node:fs';
import { RockBuilder } from '../../src/environment/RockBuilder';
import { ROCK_TIERS } from '../../src/environment/rockPrototypes';

const LIBRARY_SIZE = 30;
const chunks: Buffer[] = [];
let entries = 0;
let triangles = 0;
for (const tier of ROCK_TIERS) {
  for (let shape = 0; shape < LIBRARY_SIZE; shape++) {
    const geometry = RockBuilder.generate(shape, { detail: tier.detail });
    const position = geometry.getAttribute('position').array as Float32Array;
    const normal = geometry.getAttribute('normal').array as Float32Array;
    const index = geometry.getIndex()!.array;
    const header = Buffer.alloc(16);
    header.writeUInt32LE(tier.detail, 0);
    header.writeUInt32LE(shape, 4);
    header.writeUInt32LE(position.length / 3, 8);
    header.writeUInt32LE(index.length, 12);
    chunks.push(header);
    chunks.push(Buffer.from(new Float32Array(position).buffer));
    chunks.push(Buffer.from(new Float32Array(normal).buffer));
    chunks.push(Buffer.from(new Uint32Array(index).buffer));
    entries++;
    triangles += index.length / 3;
  }
}
const head = Buffer.alloc(12);
head.write('QMRK', 0, 'ascii');
head.writeUInt32LE(1, 4);
head.writeUInt32LE(entries, 8);
const out = Buffer.concat([head, ...chunks]);
const path = 'native/Sources/QuietMoonAssets/Resources/rocks.bin';
writeFileSync(path, out);
console.log(`${entries} prototypes, ${triangles} triangles, ${(out.length / 1e6).toFixed(2)} MB -> ${path}`);
