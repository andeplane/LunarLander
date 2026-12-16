/**
 * Bakes the procedural rock prototype library of the web game into a binary
 * resource for the native renderer, so both draw the very same rocks.
 *
 * Every detail of ROCK_DETAIL_LADDER is baked: the chunk mesh tiers plus the
 * finer near-camera ("hero") meshes the web builds on demand. The finest web
 * step (47) is left out to keep the file small; 31 already gives 20 480
 * triangles per rock.
 *
 * Run from the repository root: npx tsx native/scripts/bake-rocks.ts
 *
 * Format (little endian):
 *   "QMRK" u32 version=2 u32 entryCount, then raw DEFLATE of:
 *   per entry: u32 detail, u32 shape, u32 vertexCount, u32 indexCount,
 *              f16 position[3*v], i8 normal[3*v] (snorm), u16 index[indexCount],
 *              padded to 4 bytes
 */
import { writeFileSync } from 'node:fs';
import { deflateRawSync } from 'node:zlib';
import { RockBuilder } from '../../src/environment/RockBuilder';
import { ROCK_DETAIL_LADDER } from '../../src/environment/rockPrototypes';

const LIBRARY_SIZE = 30;
const MAX_DETAIL = 31;

function toHalf(value: number): number {
  const f32 = new Float32Array([value]);
  const bits = new Uint32Array(f32.buffer)[0];
  const sign = (bits >>> 16) & 0x8000;
  let exponent = ((bits >>> 23) & 0xff) - 127 + 15;
  let mantissa = bits & 0x7fffff;
  if (exponent <= 0) {
    if (exponent < -10) return sign;
    mantissa = (mantissa | 0x800000) >> (1 - exponent);
    return sign | ((mantissa + 0x1000) >> 13);
  }
  if (exponent >= 31) return sign | 0x7c00;
  // Round to nearest
  mantissa += 0x1000;
  if (mantissa & 0x800000) {
    mantissa = 0;
    exponent += 1;
    if (exponent >= 31) return sign | 0x7c00;
  }
  return sign | (exponent << 10) | (mantissa >> 13);
}

function bakePrototype(detail: number, shape: number) {
  const geometry = RockBuilder.generate(shape, { detail });
  const position = geometry.getAttribute('position').array as Float32Array;
  const normal = geometry.getAttribute('normal').array as Float32Array;
  const attribute = geometry.getIndex();
  if (!attribute) throw new Error('Rock prototype requires indexed geometry');
  const index = attribute.array;
  const vertexCount = position.length / 3;
  if (vertexCount > 65535)
    throw new Error(`detail ${detail} shape ${shape}: ${vertexCount} vertices`);
  const header = Buffer.alloc(16);
  header.writeUInt32LE(detail, 0);
  header.writeUInt32LE(shape, 4);
  header.writeUInt32LE(vertexCount, 8);
  header.writeUInt32LE(index.length, 12);
  const half = new Uint16Array(position.length);
  for (let i = 0; i < position.length; i++) half[i] = toHalf(position[i]);
  const snorm = new Int8Array(normal.length);
  for (let i = 0; i < normal.length; i++)
    snorm[i] = Math.round(Math.max(-1, Math.min(1, normal[i])) * 127);
  const indices = new Uint16Array(index);
  const body = Buffer.concat([
    header,
    Buffer.from(half.buffer),
    Buffer.from(snorm.buffer),
    Buffer.from(indices.buffer),
  ]);
  const pad = (4 - (body.length % 4)) % 4;

  return { body, padding: Buffer.alloc(pad), triangles: index.length / 3 };
}

const chunks: Buffer[] = [];
let entries = 0;
let triangles = 0;
for (const detail of ROCK_DETAIL_LADDER) {
  if (detail > MAX_DETAIL) continue;
  for (let shape = 0; shape < LIBRARY_SIZE; shape++) {
    const prototype = bakePrototype(detail, shape);
    chunks.push(prototype.body, prototype.padding);
    entries++;
    triangles += prototype.triangles;
  }
}
const head = Buffer.alloc(12);
head.write('QMRK', 0, 'ascii');
head.writeUInt32LE(2, 4);
head.writeUInt32LE(entries, 8);
const out = Buffer.concat([head, deflateRawSync(Buffer.concat(chunks), { level: 9 })]);
const path = 'native/Sources/QuietMoonAssets/GameData/rocks.bin';
writeFileSync(path, out);
console.log(
  `${entries} prototypes, ${triangles} triangles, ${(out.length / 1e6).toFixed(2)} MB -> ${path}`
);
