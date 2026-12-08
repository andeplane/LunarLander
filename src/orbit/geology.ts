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
// Contrast-preserving stochastic seams could in principle double one layer's
// slope where four steep rims align; sampled over the sphere the steepest
// half-metre step stays below 1.0, well inside TERRAIN_MAX_SLOPE.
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

// Stochastic tiling. Every tile-sized cell of a layer shows the atlas under its
// own hashed rotation and registration, so no crater recurs on a lattice. Cells
// cross-fade over BLEND tile widths either side of a seam; anomalies about the
// atlas mean are divided by the weights' L2 norm so seams keep full contrast.
const BLEND = 0.2;
let heightSum = 0,
  tintSum = 0;
for (let i = 0; i < elevations.length; i++) {
  heightSum += elevations[i];
  tintSum += DataUtils.fromHalfFloat(texels[4 * i + 3]);
}
const meanHeight = heightSum / elevations.length;
const meanTint = tintSum / elevations.length;

/** Identical to geoHash in GLSL: 32-bit integer avalanche of a cell and seed. */
function cellHash(cx: number, cy: number, seed: number) {
  let h =
    Math.imul(seed, 0x9e3779b9) ^
    Math.imul((cx + 65536) >>> 0, 0x85ebca6b) ^
    Math.imul((cy + 65536) >>> 0, 0xc2b2ae35);
  h ^= h >>> 16;
  h = Math.imul(h, 0x7feb352d);
  h ^= h >>> 15;
  h = Math.imul(h, 0x846ca68b);
  h ^= h >>> 16;
  return h >>> 0;
}
const twistOf = (h: number) => (Math.imul(h, 0x2c1b3c6d) >>> 8) * ((2 * Math.PI) / 16777216);

function blend(f: number) {
  const t = Math.min(1, Math.max(0, (f - 0.5 + BLEND) / (2 * BLEND)));
  const s = t * t * (3 - 2 * t);
  const norm = Math.hypot(1 - s, s);
  return [(1 - s) / norm, s / norm];
}

function stochastic(qx: number, qy: number, seed: number) {
  const gx = qx - 0.5,
    gy = qy - 0.5;
  const cx = Math.floor(gx),
    cy = Math.floor(gy),
    fx = gx - cx,
    fy = gy - cy;
  const wx = blend(fx),
    wy = blend(fy);
  let anomaly = 0;
  for (let dy = 0; dy < 2; dy++)
    for (let dx = 0; dx < 2; dx++) {
      const weight = wx[dx] * wy[dy];
      if (weight === 0) continue;
      const h = cellHash(cx + dx, cy + dy, seed);
      const angle = twistOf(h);
      const c = Math.cos(angle),
        s = Math.sin(angle);
      const lx = fx - dx,
        ly = fy - dy;
      const u = c * lx + s * ly + (h & 0xffff) / 65536,
        v = c * ly - s * lx + (h >>> 16) / 65536;
      anomaly += weight * (sample(u, v) - meanHeight);
    }
  return meanHeight + anomaly;
}

export function terrainHeight(x: number, y: number, z: number): number {
  const wx = x * x * x * x,
    wy = y * y * y * y,
    wz = z * z * z * z;
  let height = 0;
  for (const [index, { frequency, amplitude, c, s, u, v }] of layers.entries()) {
    const seed = 3 * index;
    const px = x * frequency,
      py = y * frequency,
      pz = z * frequency;
    // Opposite hemispheres have independent registrations. Their blend weights
    // and first derivatives both vanish before crossing the corresponding axis.
    const hx = wx
      ? stochastic(c * pz + s * py + u + (x < 0 ? 0.413 : 0), c * py - s * pz + v, seed)
      : 0;
    const hy = wy
      ? stochastic(
          c * px + s * pz + u + 0.213,
          c * pz - s * px + v + (y < 0 ? 0.757 : 0.327),
          seed + 1
        )
      : 0;
    const hz = wz
      ? stochastic(
          c * px + s * py + u + (z < 0 ? 0.192 : 0.609),
          c * py - s * px + v + 0.194,
          seed + 2
        )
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
    .map((layer, index) => {
      const geometry = `n, w, ${glFloat(layer.frequency)}, vec2(${glFloat(layer.c)},${glFloat(layer.s)}),
      vec2(${glFloat(layer.u)},${glFloat(layer.v)}), ${3 * index}u, ${glFloat(layer.amplitude)}`;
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
uint geoHash(ivec2 cell, uint seed) {
  uvec2 c = uvec2(cell + 65536);
  uint h = (seed*0x9E3779B9u) ^ (c.x*0x85EBCA6Bu) ^ (c.y*0xC2B2AE35u);
  h ^= h >> 16u; h *= 0x7FEB352Du;
  h ^= h >> 15u; h *= 0x846CA68Bu;
  h ^= h >> 16u;
  return h;
}
vec2 geoGradient(vec4 atlas, vec2 rotation) {
  return vec2(dot(atlas.gb,vec2(rotation.x,-rotation.y)), dot(atlas.gb,rotation.yx));
}
// Normalized seam weights and their derivatives along one axis: (w0, w1, dw0, dw1).
vec4 geoBlend(float f) {
  const float B = ${glFloat(BLEND)};
  float t = clamp((f-0.5+B)/(2.*B),0.,1.);
  float s = t*t*(3.-2.*t), ds = 3.*t*(1.-t)/B;
  float norm = length(vec2(1.-s,s)), cube = norm*norm*norm;
  return vec4((1.-s)/norm, s/norm, -s*ds/cube, (1.-s)*ds/cube);
}
// Height, slope (d/dq) and albedo of a layer whose tile-sized cells each show
// the atlas under a hashed rotation and offset. See stochastic() in TypeScript.
const vec4 GEO_MEAN = vec4(${glFloat(meanHeight)},0.,0.,${glFloat(meanTint)});
vec4 geoStochastic(vec2 q, uint seed, float lod) {
  // The last mip level is the atlas mean: a layer this far below a pixel is flat.
  if (lod >= ${glFloat(Math.log2(size))}) return GEO_MEAN;
  vec2 g = q-0.5, cell = floor(g), f = g-cell;
  vec4 bx = geoBlend(f.x), by = geoBlend(f.y);
  vec4 sum = vec4(0.);
  for (int k = 0; k < 4; k++) {
    ivec2 d = ivec2(k&1, k>>1);
    float wx = d.x==0 ? bx.x : bx.y, dwx = d.x==0 ? bx.z : bx.w;
    float wy = d.y==0 ? by.x : by.y, dwy = d.y==0 ? by.z : by.w;
    float weight = wx*wy;
    if (weight <= 0.) continue;
    uint h = geoHash(ivec2(cell)+d, seed);
    uint spin = h*0x2C1B3C6Du;
    float angle = float(spin >> 8u)/16777216.*${glFloat(2 * Math.PI)};
    vec2 rotation = vec2(cos(angle), sin(angle));
    vec2 offset = vec2(float(h & 0xFFFFu), float(h >> 16u))/65536.;
    vec4 t = textureLod(geologyAtlas, geoUV(f-vec2(d),rotation,offset), lod);
    float anomaly = t.r-(${glFloat(meanHeight)});
    sum += vec4(weight*anomaly,
                weight*geoGradient(t,rotation) + anomaly*vec2(dwx*wy,wx*dwy),
                weight*(t.a-${glFloat(meanTint)}));
  }
  return sum + GEO_MEAN;
}
void geoSamples(vec3 n, vec3 w, float freq, vec2 rotation, vec2 phase, uint seed, float lod, float cutoff, out vec4 a, out vec4 b, out vec4 c) {
  vec3 p = n * freq;
  // Shading may skip projections whose blend weight is negligible; geometry never does.
  a = w.x > cutoff ? geoStochastic(geoUV(p.zy,rotation,phase+vec2(n.x<0.?0.413:0.,0.)),seed,lod) : GEO_MEAN;
  b = w.y > cutoff ? geoStochastic(geoUV(p.xz,rotation,phase+vec2(0.213,n.y<0.?0.757:0.327)),seed+1u,lod) : GEO_MEAN;
  c = w.z > cutoff ? geoStochastic(geoUV(p.xy,rotation,phase+vec2(n.z<0.?0.192:0.609,0.194)),seed+2u,lod) : GEO_MEAN;
}
float geoHeightLayer(vec3 n, vec3 w, float freq, vec2 rotation, vec2 phase, uint seed, float amplitude) {
  vec4 a,b,c;
  geoSamples(n,w,freq,rotation,phase,seed,0.,-1.,a,b,c);
  return amplitude * dot(w,vec3(a.r,b.r,c.r));
}
float terrainHeight(vec3 n) {
  vec3 w = geoWeights(n);
  float h = 0.;
  ${layerCalls(false)}
  return clamp(h,${glFloat(TERRAIN_MIN_HEIGHT)},${glFloat(TERRAIN_MAX_HEIGHT)});
}
void geoMaterialLayer(vec3 n,vec3 w,float freq,vec2 rotation,vec2 phase,uint seed,float amplitude,
    float gain,float tint,float footprint,inout float height,inout float albedo,inout vec3 gradient) {
  float lod = log2(max(1., footprint*freq*${glFloat(size / lunarRadius)}));
  vec4 a,b,c;
  geoSamples(n,w,freq,rotation,phase,seed,lod,0.002,a,b,c);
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
