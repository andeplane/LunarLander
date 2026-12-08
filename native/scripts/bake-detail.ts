/**
 * Bakes the web game's procedural detail maps (regolith and stone) into
 * resources for the native renderer, so both shade the very same surface.
 *
 * Run from the repository root: npx tsx native/scripts/bake-detail.ts
 *
 * Format: "QMDT" u32 version=1 u32 size, then the RGBA8 texels (size² · 4
 * bytes) compressed with raw deflate.
 */
import { writeFileSync } from 'node:fs';
import { deflateRawSync } from 'node:zlib';
import { generateRegolithDetail, generateStoneDetail } from '../../src/shaders/regolithDetail';

// MoonMaterial.ts: DETAIL_MAP_SIZE and DETAIL_MAP_SEED
const maps = {
  'regolith-detail.bin': generateRegolithDetail({ size: 1024, seed: 1969 }),
  'stone-detail.bin': generateStoneDetail(),
};
for (const [name, map] of Object.entries(maps)) {
  const head = Buffer.alloc(12);
  head.write('QMDT', 0, 'ascii');
  head.writeUInt32LE(1, 4);
  head.writeUInt32LE(map.size, 8);
  const body = deflateRawSync(Buffer.from(map.data.buffer, map.data.byteOffset, map.data.byteLength), { level: 9 });
  const path = `native/Sources/QuietMoonAssets/Resources/${name}`;
  writeFileSync(path, Buffer.concat([head, body]));
  console.log(`${name}: ${map.size}² -> ${(body.length / 1e6).toFixed(2)} MB`);
}
