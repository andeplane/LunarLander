// Runs in a browser page (see bake-rover.cjs): builds the web game's RoverModel
// and serialises its meshes, materials and textures for the native renderer.
import {
  type BufferGeometry,
  Matrix4,
  Mesh,
  type MeshStandardMaterial,
  type Object3D,
  type Texture,
} from 'three';
import { RoverModel } from '../../../src/rover/RoverModel';

const shadows = { options: { mapSize: 2048 }, uniforms: {} } as never;
const model = new RoverModel(shadows);
model.panel.update?.(0, 0, 0);

function b64(array: ArrayBufferView) {
  const bytes = new Uint8Array(array.buffer, array.byteOffset, array.byteLength);
  let s = '';
  for (let i = 0; i < bytes.length; i += 0x8000)
    s += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(s);
}

const textures: { data: string; mime: string; repeat: [number, number] }[] = [];
const textureIndex = new Map<Texture, number>();
async function texture(t: Texture | null | undefined): Promise<number> {
  if (!t) return -1;
  if (textureIndex.has(t)) return textureIndex.get(t)!;
  // TextureLoader fills in .image asynchronously.
  for (let i = 0; i < 600 && !t.image; i++) await new Promise((r) => setTimeout(r, 50));
  const image = t.image as HTMLImageElement | HTMLCanvasElement;
  let data: string, mime: string;
  if (image instanceof HTMLCanvasElement) {
    data = image.toDataURL('image/png').split(',')[1];
    mime = 'image/png';
  } else {
    const response = await fetch((image as HTMLImageElement).src);
    data = b64(new Uint8Array(await response.arrayBuffer()));
    mime = 'image/webp';
  }
  textures.push({ data, mime, repeat: [t.repeat.x, t.repeat.y] });
  textureIndex.set(t, textures.length - 1);
  return textures.length - 1;
}

const materials: object[] = [];
const materialIndex = new Map<MeshStandardMaterial, number>();
async function material(m: MeshStandardMaterial): Promise<number> {
  if (materialIndex.has(m)) return materialIndex.get(m)!;
  const entry = {
    color: m.color.toArray(),
    metalness: m.metalness,
    roughness: m.roughness,
    map: await texture(m.map),
    alphaMap: await texture(m.alphaMap),
    alphaTest: m.alphaTest,
    bumpScale: m.bumpMap ? m.bumpScale : 0,
  };
  materials.push(entry);
  materialIndex.set(m, materials.length - 1);
  return materials.length - 1;
}

async function meshes(
  root: Object3D,
  relativeTo: Object3D,
  skip: (o: Object3D) => boolean = () => false
) {
  relativeTo.updateMatrixWorld(true);
  const inverse = new Matrix4().copy(relativeTo.matrixWorld).invert();
  const out: object[] = [];
  const list: Mesh[] = [];
  root.traverse((o) => {
    if (o instanceof Mesh && !skip(o)) list.push(o);
  });
  for (const o of list) {
    if (skip(o)) continue;
    const g = o.geometry as BufferGeometry;
    const geometry = g;
    const matrix = new Matrix4().multiplyMatrices(inverse, o.matrixWorld);
    const index = geometry.index
      ? Uint32Array.from(geometry.index.array as ArrayLike<number>)
      : Uint32Array.from({ length: geometry.getAttribute('position').count }, (_, i) => i);
    const uv = geometry.getAttribute('uv');
    out.push({
      material: await material(o.material as MeshStandardMaterial),
      matrix: matrix.toArray(),
      positions: b64(
        Float32Array.from(geometry.getAttribute('position').array as ArrayLike<number>)
      ),
      normals: b64(Float32Array.from(geometry.getAttribute('normal').array as ArrayLike<number>)),
      uvs: uv ? b64(Float32Array.from(uv.array as ArrayLike<number>)) : '',
      indices: b64(index),
    });
  }
  return out;
}

const root = model.root;
const wheels = (model as unknown as { wheels: { pivot: Object3D; spin: Object3D; arms: Mesh[] }[] })
  .wheels;
const wheelObjects = new Set<Object3D>();
for (const w of wheels) {
  w.pivot.traverse((o) => wheelObjects.add(o));
  for (const a of w.arms) wheelObjects.add(a);
}
const crew = (model as unknown as { crew: Object3D }).crew;
const crewObjects = new Set<Object3D>();
crew.traverse((o) => crewObjects.add(o));

const first = wheels[0];
const fender = first.pivot.children.find((c) => c !== first.spin)!;
const result = {
  body: await meshes(root, root, (o) => wheelObjects.has(o) || crewObjects.has(o)),
  crew: await meshes(crew, root),
  spin: await meshes(first.spin, first.spin),
  fender: await meshes(fender, first.pivot),
  arm: await meshes(first.arms[0], first.arms[0]),
  materials,
  textures,
};
(window as unknown as { rover: unknown }).rover = result;
