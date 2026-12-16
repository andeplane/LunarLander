import {
  BufferAttribute,
  DynamicDrawUsage,
  InstancedBufferGeometry,
  InstancedInterleavedBuffer,
  InterleavedBufferAttribute,
  Mesh,
  type MeshStandardMaterial,
  type Scene,
  type ShaderMaterial,
} from 'three';
import { NEAR_SHADOW_CASTER_LAYER } from '../core/layers';
import { type ChipPrototype, FIELD, INSTANCE_STRIDE } from './pebbleField';

function stoneGeometry(source: ChipPrototype) {
  const geometry = new InstancedBufferGeometry();
  geometry.setAttribute('position', new BufferAttribute(source.position, 3));
  geometry.setAttribute('normal', new BufferAttribute(source.normal, 3));
  geometry.setIndex(new BufferAttribute(source.index, 1));
  geometry.instanceCount = 0;
  return geometry;
}

export function instanceBuffer(geometry: InstancedBufferGeometry, count: number) {
  const capacity = 2 ** Math.ceil(Math.log2(Math.max(1, count)));
  const buffer = new InstancedInterleavedBuffer(
    new Float32Array(capacity * INSTANCE_STRIDE),
    INSTANCE_STRIDE
  );
  buffer.setUsage(DynamicDrawUsage);
  geometry.setAttribute('chipGround', new InterleavedBufferAttribute(buffer, 4, FIELD.x));
  geometry.setAttribute('chipForm', new InterleavedBufferAttribute(buffer, 4, FIELD.height));
  geometry.setAttribute('chipBed', new InterleavedBufferAttribute(buffer, 4, FIELD.slopeX));
  geometry.setAttribute('chipProfile', new InterleavedBufferAttribute(buffer, 3, FIELD.widthX));
  return buffer;
}

export interface StoneBatch {
  geometry: InstancedBufferGeometry;
  buffer: InstancedInterleavedBuffer;
  surface: Mesh;
  shadow: Mesh;
}

interface BatchOptions {
  source: ChipPrototype;
  count: number;
  material: MeshStandardMaterial;
  caster: ShaderMaterial;
}

/** The surface and shadow caster share geometry and instance data. */
export function makeStoneBatch({ source, count, material, caster }: BatchOptions): StoneBatch {
  const geometry = stoneGeometry(source);
  const buffer = instanceBuffer(geometry, count);
  const surface = new Mesh(geometry, material);
  surface.frustumCulled = false;
  const shadow = new Mesh(geometry, caster);
  shadow.frustumCulled = false;
  shadow.layers.set(NEAR_SHADOW_CASTER_LAYER);
  shadow.onBeforeRender = (_renderer, scene: Scene) => {
    const override = scene.overrideMaterial as ShaderMaterial | null;
    if (override?.uniforms?.uWarp) caster.uniforms.uWarp.value.copy(override.uniforms.uWarp.value);
  };
  return { geometry, buffer, surface, shadow };
}
