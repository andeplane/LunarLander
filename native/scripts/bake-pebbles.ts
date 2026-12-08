/**
 * Bakes the raised-pebble data of the web game for the native renderer:
 * the pebble stamps of the regolith detail map (where each stone sits in the
 * texture) and the 32 chip prototype meshes (8 shapes x 4 details).
 *
 * Run from the repository root: npx tsx native/scripts/bake-pebbles.ts
 *
 * Format (little endian): "QMPB" u32 version=1
 *   u32 stampCount, per stamp f64 u, v, radius, height, angle, tone, u32 outlineCount, f64 outline[outlineCount]
 *   u32 prototypeCount, per prototype u32 vertexCount, u32 indexCount, f32 position[3v], f32 normal[3v], u32 index[]
 */
import { writeFileSync } from 'node:fs';
import { generateRegolithDetail } from '../../src/shaders/regolithDetail';
import { PEBBLE_DETAILS, PEBBLE_SHAPES, PebbleField } from '../../src/terrain/pebbleField';
import { pebbleView } from '../../src/terrain/pebbleLod';

// MoonMaterial.ts: DETAIL_MAP_SIZE and DETAIL_MAP_SEED (must match bake-detail.ts)
const { pebbles } = generateRegolithDetail({ size: 1024, seed: 1969 });
const parts: Buffer[] = [];
const u32 = (v: number) => { const b = Buffer.alloc(4); b.writeUInt32LE(v); return b; };
const f64 = (values: number[]) => Buffer.from(new Float64Array(values).buffer);
parts.push(Buffer.from('QMPB', 'ascii'), u32(1), u32(pebbles.length));
for (const s of pebbles) {
  parts.push(f64([s.u, s.v, s.radius, s.height, s.angle, s.tone]), u32(s.outline.length), f64(s.outline));
}
// The prototypes are built by PebbleField.window on its first non-empty reply.
const field = new PebbleField(pebbles);
const shapes = field.window(pebbleView(0, 0, 2000, undefined, -2, 2)).shapes;
if (!shapes || shapes.length !== PEBBLE_SHAPES * PEBBLE_DETAILS.length) throw new Error('no pebble prototypes');
parts.push(u32(shapes.length));
for (const p of shapes) {
  parts.push(u32(p.position.length / 3), u32(p.index.length));
  parts.push(Buffer.from(new Float32Array(p.position).buffer), Buffer.from(new Float32Array(p.normal).buffer));
  parts.push(Buffer.from(new Uint32Array(p.index).buffer));
}
const out = Buffer.concat(parts);
const path = 'native/Sources/QuietMoonAssets/Resources/pebbles.bin';
writeFileSync(path, out);
console.log(`${pebbles.length} stamps, ${shapes.length} prototypes, ${(out.length / 1e6).toFixed(2)} MB -> ${path}`);
