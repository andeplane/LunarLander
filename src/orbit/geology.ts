import {
  DataTexture,
  DataUtils,
  HalfFloatType,
  LinearFilter,
  LinearMipmapLinearFilter,
  RepeatWrapping,
  RGBAFormat,
} from 'three';
import atlasUrl from './geology-atlas.bin?url&inline';

// Inertial Moon-centred XYZ. Directions must have unit length; elevations are
// radial metres relative to the mean radius. No latitude/longitude singularity.
export const TERRAIN_MIN_HEIGHT = -9000;
export const TERRAIN_MAX_HEIGHT = 6000;
export const TERRAIN_MAX_SLOPE = 3;
const lunarRadius = 1_737_400;
const size = 256;
const mask = size - 1;

// The packed atlas is baked by scripts/bake_orbital_geology.mjs. Inlining makes
// collision available synchronously, including the very first trajectory plot.
const bytes = atob(atlasUrl.slice(atlasUrl.indexOf(',') + 1));
const texels = new Uint16Array(size * size * 4);
const elevations = new Float32Array(size * size);
for (let i = 0; i < texels.length; i++) {
  texels[i] = bytes.charCodeAt(2 * i) | (bytes.charCodeAt(2 * i + 1) << 8);
  if ((i & 3) === 0) elevations[i >> 2] = DataUtils.fromHalfFloat(texels[i]);
}

// Different rotation and registration at each physical scale. This makes
// smaller impacts cross the floors / rims of larger ones at unrelated angles.
// Per-layer gains sum to 2.65. Atlas slope is <= 0.97 and absolute elevation
// <= 0.018 tile widths. The smooth triplanar blend adds <= 24*7500/R in slope.
const layers = [
  { span: 680_000, gain: 0.5, twist: 0.17, u: 0.085, v: 0.5, tint: 0.36 },
  { span: 82_000, gain: 0.88, twist: -0.56, u: 0.249, v: 0.606, tint: 0.36 },
  { span: 4_800, gain: 0.72, twist: 0.82, u: 0.651, v: 0.307, tint: 0.2 },
  { span: 90, gain: 0.55, twist: -1.12, u: 0.776, v: 0.843, tint: 0.08 },
].map((layer) => ({
  ...layer,
  frequency: lunarRadius / layer.span,
  amplitude: layer.span * layer.gain,
  c: Math.cos(layer.twist),
  s: Math.sin(layer.twist),
}));

/** GL_LINEAR with repeat at both texture edges, including the half-texel offset. */
function sample(u: number, v: number) {
  const x = u * size - 0.5,
    y = v * size - 0.5;
  const i = Math.floor(x),
    j = Math.floor(y),
    tx = x - i,
    ty = y - j;
  const left = i & mask,
    right = (i + 1) & mask;
  const top = (j & mask) * size,
    bottom = ((j + 1) & mask) * size;
  const a = elevations[top + left],
    b = elevations[bottom + left];
  const first = a + (elevations[top + right] - a) * tx;
  return first + (b + (elevations[bottom + right] - b) * tx - first) * ty;
}

export function terrainHeight(x: number, y: number, z: number): number {
  const wx = x * x * x * x,
    wy = y * y * y * y,
    wz = z * z * z * z;
  let height = 0;
  for (const { frequency, amplitude, c, s, u, v } of layers) {
    const px = x * frequency,
      py = y * frequency,
      pz = z * frequency;
    // Opposite hemispheres have independent registrations. Their blend weights
    // and first derivatives both vanish before crossing the corresponding axis.
    const hx = wx ? sample(c * pz + s * py + u + (x < 0 ? 0.413 : 0), c * py - s * pz + v) : 0;
    const hy = wy
      ? sample(c * px + s * pz + u + 0.213, c * pz - s * px + v + (y < 0 ? 0.757 : 0.327))
      : 0;
    const hz = wz
      ? sample(c * px + s * py + u + (z < 0 ? 0.192 : 0.609), c * py - s * px + v + 0.194)
      : 0;
    height += amplitude * (wx * hx + wy * hy + wz * hz);
  }
  return Math.min(TERRAIN_MAX_HEIGHT, Math.max(TERRAIN_MIN_HEIGHT, height / (wx + wy + wz)));
}

/** One texture per renderer. Height and mip-filtered geology are stored linearly. */
export function createGeologyTexture(): DataTexture {
  const texture = new DataTexture(texels, size, size, RGBAFormat, HalfFloatType);
  texture.name = 'Lunar bedrock, impact slopes and ejecta albedo';
  texture.wrapS = texture.wrapT = RepeatWrapping;
  texture.magFilter = LinearFilter;
  texture.minFilter = LinearMipmapLinearFilter;
  texture.generateMipmaps = true;
  texture.needsUpdate = true;
  return texture;
}

const glFloat = (value: number) => value.toFixed(12);
function layerCalls(field: boolean) {
  return layers
    .map((layer) => {
      const geometry = `n, w, ${glFloat(layer.frequency)}, vec2(${glFloat(layer.c)},${glFloat(layer.s)}),
      vec2(${glFloat(layer.u)},${glFloat(layer.v)}), ${glFloat(layer.amplitude)}`;
      return field
        ? `geoMaterialLayer(${geometry}, ${glFloat(layer.gain)}, ${glFloat(layer.tint)}, footprint, height, albedo, gradient);`
        : `h += geoHeightLayer(${geometry});`;
    })
    .join('\n');
}

// A single fetch supplies height, tangent-space slopes and lithology. Physical
// displacement always uses mip zero. For shading, terrain finer than the
// pixel footprint is averaged to avoid crawling highlights from subpixel rims.
export const terrainGeologyGLSL = /* glsl */ `
uniform sampler2D geologyAtlas;
struct GeologySurface { float height; float albedo; vec3 normal; };

vec3 geoWeights(vec3 n) {
  vec3 w = n*n; w *= w;
  return w / dot(w, vec3(1.0));
}
vec2 geoUV(vec2 p, vec2 rotation, vec2 offset) {
  return vec2(dot(p, rotation), dot(p, vec2(-rotation.y,rotation.x))) + offset;
}
void geoSamples(vec3 n, float freq, vec2 rotation, vec2 phase, float lod, out vec4 a, out vec4 b, out vec4 c) {
  vec3 p = n * freq;
  a = textureLod(geologyAtlas, geoUV(p.zy,rotation,phase+vec2(n.x<0.?0.413:0.,0.)),lod);
  b = textureLod(geologyAtlas, geoUV(p.xz,rotation,phase+vec2(0.213,n.y<0.?0.757:0.327)),lod);
  c = textureLod(geologyAtlas, geoUV(p.xy,rotation,phase+vec2(n.z<0.?0.192:0.609,0.194)),lod);
}
float geoHeightLayer(vec3 n, vec3 w, float freq, vec2 rotation, vec2 phase, float amplitude) {
  vec4 a,b,c;
  geoSamples(n,freq,rotation,phase,0.,a,b,c);
  return amplitude * dot(w,vec3(a.r,b.r,c.r));
}
float terrainHeight(vec3 n) {
  vec3 w = geoWeights(n);
  float h = 0.;
  ${layerCalls(false)}
  return clamp(h,${glFloat(TERRAIN_MIN_HEIGHT)},${glFloat(TERRAIN_MAX_HEIGHT)});
}
vec2 geoGradient(vec4 atlas, vec2 rotation) {
  return vec2(dot(atlas.gb,vec2(rotation.x,-rotation.y)), dot(atlas.gb,rotation.yx));
}
void geoMaterialLayer(vec3 n,vec3 w,float freq,vec2 rotation,vec2 phase,float amplitude,
    float gain,float tint,float footprint,inout float height,inout float albedo,inout vec3 gradient) {
  float lod = log2(max(1., footprint*freq*${glFloat(size / lunarRadius)}));
  vec4 a,b,c;
  geoSamples(n,freq,rotation,phase,lod,a,b,c);
  vec3 heights = amplitude*vec3(a.r,b.r,c.r);
  float h = dot(w,heights);
  height += h;
  albedo += tint*(dot(w,vec3(a.a,b.a,c.a))-1.);
  vec2 ga = geoGradient(a,rotation), gb = geoGradient(b,rotation), gc = geoGradient(c,rotation);
  gradient += gain*(w.x*vec3(0.,ga.y,ga.x) + w.y*vec3(gb.x,0.,gb.y) + w.z*vec3(gc,0.));
  // Chain rule for normalized fourth-power weights on the unit sphere.
  vec3 n2=n*n;
  gradient += (4./${glFloat(lunarRadius)}) * n*n2 * (heights-h) / dot(n2,n2);
}
GeologySurface sampleTerrainGeology(vec3 n,float footprint) {
  vec3 w=geoWeights(n), gradient=vec3(0.);
  float height=0., albedo=1.;
  ${layerCalls(true)}
  vec3 tangential = gradient - n*dot(n,gradient);
  return GeologySurface(height,albedo,normalize(n-tangential/(1.+height/${glFloat(lunarRadius)})));
}
vec2 terrainSurface(vec3 n,float footprint) {
  GeologySurface s = sampleTerrainGeology(n,footprint);
  return vec2(s.height,s.albedo);
}
float terrainAlbedo(vec3 n) { return sampleTerrainGeology(n,0.).albedo; }
`;
