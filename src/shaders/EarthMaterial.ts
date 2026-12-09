import * as THREE from 'three';

/**
 * Earth as seen from the Moon.
 *
 * Shading model (kept in step with native/Sources/QuietMoonRender/Shaders.swift):
 * - Day side: Lambert-lit surface and clouds. Sunlight reaching the ground
 *   crosses more air near the terminator, so it is dimmed and reddened there:
 *   a thin warm fringe on the day side of a fairly sharp day-night edge.
 * - Air: blue in-scattered light over the lit hemisphere, stronger towards the
 *   limb where the line of sight crosses more air. EarthAtmosphereMaterial
 *   draws the thin halo just outside the disc.
 * - Sun glint on open water.
 * - Night side: close to black (only moonlight), with faint city lights.
 *
 * IMPORTANT: Uses world-space normals for lighting calculations.
 * The sunDirection uniform must be in world space (from CelestialSystem).
 */

/**
 * Radiance of a white surface under the full Sun, in the renderer's linear
 * units. Earth's clouds (albedo ~0.8) then sit near 2: a bit brighter than
 * the sunlit lunar ground, as Earth (albedo ~0.3) is brighter than the Moon
 * (~0.12).
 */
export const EARTH_SUN_RADIANCE = 3.2;

/** Shared GLSL: sunlight transmittance and air colour. */
const earthCommonGlsl = /* glsl */ `
// Optical depth of the air per unit air mass, by RGB: blue is scattered out
// of the beam most, so light that grazes the atmosphere turns orange-red.
const vec3 AIR_EXTINCTION = vec3(0.022, 0.05, 0.13);
// Colour of sunlight scattered by the air (Rayleigh, ~1/lambda^4).
const vec3 AIR_COLOR = vec3(0.26, 0.5, 1.0);

vec3 sunTransmittance(float mu0) {
  float airMass = 1.0 / (max(mu0, 0.0) + 0.05);
  return exp(-AIR_EXTINCTION * airMass);
}
`;

const earthVertexShader = /* glsl */ `
varying vec2 vUv;
varying vec3 vNormal;
varying vec3 vPosition;

void main() {
  vUv = uv;
  // Transform normal to WORLD SPACE (not view space)
  // This is critical: sunDirection from CelestialSystem is in world space,
  // so normals must also be in world space for correct lighting
  vNormal = normalize(mat3(modelMatrix) * normal);
  vPosition = (modelMatrix * vec4(position, 1.0)).xyz;

  gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
}
`;

const earthFragmentShader = /* glsl */ `
uniform sampler2D dayMap;
uniform sampler2D nightMap;
uniform sampler2D cloudsMap;
uniform sampler2D specularMap;
uniform vec3 sunDirection;
uniform float sunRadiance;

varying vec2 vUv;
varying vec3 vNormal;
varying vec3 vPosition;

${earthCommonGlsl}

void main() {
  vec3 n = normalize(vNormal);
  vec3 v = normalize(cameraPosition - vPosition);
  vec3 l = sunDirection;
  float mu0 = dot(n, l);           // cosine of the sun's zenith angle on the ground
  float mu = max(dot(n, v), 0.0);  // cosine of the view angle (0 at the limb)

  vec3 day = texture2D(dayMap, vUv).rgb;
  vec3 cityLights = texture2D(nightMap, vUv).rgb;
  float cloud = texture2D(cloudsMap, vUv).r;
  float water = texture2D(specularMap, vUv).r;

  // Clouds are bright and nearly white; the oceans and land below are dark.
  vec3 albedo = mix(day, vec3(0.82), cloud);

  // Direct sunlight, dimmed and reddened by the long air path near the terminator
  vec3 sunlight = sunTransmittance(mu0) * sunRadiance;
  // Mostly Lambert, part Lommel-Seeliger (clouds and haze scatter in depth):
  // the day side stays bright closer to the terminator, which reads sharper.
  float lit = max(mu0, 0.0);
  float diffuse = 0.65 * lit + 0.7 * lit / (lit + max(mu, 0.3));
  vec3 color = albedo * diffuse * sunlight;

  // Glint of the Sun on open water
  vec3 h = normalize(l + v);
  float glint = pow(max(dot(n, h), 0.0), 220.0) * 0.8 + pow(max(dot(n, h), 0.0), 30.0) * 0.03;
  color += sunlight * glint * water * (1.0 - cloud) * smoothstep(0.0, 0.1, mu0);

  // Blue air over the lit side: thicker towards the limb. The air stays lit a
  // little past the terminator (twilight), which softens the day-night edge.
  float airDepth = 1.0 - exp(-0.09 / max(mu, 0.035));
  float airLit = smoothstep(-0.1, 0.2, mu0);
  color = color * (1.0 - 0.45 * airDepth)
        + AIR_COLOR * sunTransmittance(mu0 + 0.08) * airDepth * airLit * sunRadiance * 0.16;

  // Night side: faint city lights under the clouds; the ground itself is lit
  // only by moonlight, which is far too faint to show here.
  float night = 1.0 - smoothstep(-0.1, 0.03, mu0);
  color += cityLights * (1.0 - 0.8 * cloud) * night * 0.12;

  gl_FragColor = vec4(color, 1.0);
}
`;

const atmosphereVertexShader = /* glsl */ `
varying vec3 vPosition;

void main() {
  vPosition = (modelMatrix * vec4(position, 1.0)).xyz;
  gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
}
`;

/**
 * Thin halo of lit air just outside Earth's disc. Drawn on a slightly larger
 * sphere; each pixel finds where its line of sight passes closest to Earth's
 * centre and fades out with that height above the surface.
 */
const atmosphereFragmentShader = /* glsl */ `
uniform vec3 sunDirection;
uniform vec3 earthCenter;
uniform float earthRadius;
uniform float sunRadiance;

varying vec3 vPosition;

${earthCommonGlsl}

void main() {
  vec3 ray = normalize(vPosition - cameraPosition);
  vec3 toCenter = earthCenter - cameraPosition;
  vec3 closest = cameraPosition + ray * dot(toCenter, ray) - earthCenter;
  // Over the disc the Earth shader draws the air itself. (The depth buffer
  // can't separate the two spheres 40 km out, so this test decides.)
  float height = length(closest) / earthRadius - 1.0;
  if (height <= 0.0) discard;
  vec3 up = normalize(closest);
  float mu0 = dot(up, sunDirection);
  // A grazing line of sight crosses ~sqrt(2 R / H) times more air than a
  // vertical one, so even a thin shell glows; it falls off with the density.
  float density = exp(-height / 0.006);
  float lit = smoothstep(-0.18, 0.15, mu0);
  vec3 color = AIR_COLOR * sunTransmittance(mu0 + 0.1) * lit * density * sunRadiance * 0.4;
  gl_FragColor = vec4(color, 1.0);
}
`;

/** Height of the halo sphere above Earth's surface, as a fraction of its radius. */
export const EARTH_ATMOSPHERE_SCALE = 1.035;

export class EarthAtmosphereMaterial extends THREE.ShaderMaterial {
  constructor(earthRadius: number) {
    super({
      vertexShader: atmosphereVertexShader,
      fragmentShader: atmosphereFragmentShader,
      uniforms: {
        sunDirection: { value: new THREE.Vector3(1, 0, 0) },
        earthCenter: { value: new THREE.Vector3() },
        earthRadius: { value: earthRadius },
        sunRadiance: { value: EARTH_SUN_RADIANCE },
      },
      blending: THREE.AdditiveBlending,
      transparent: true,
      depthWrite: false,
    });
  }

  /** Sun direction (world space) and Earth's world-space centre. */
  update(sunDirection: THREE.Vector3, earthCenter: THREE.Vector3): void {
    this.uniforms.sunDirection.value.copy(sunDirection);
    this.uniforms.earthCenter.value.copy(earthCenter);
  }
}

export interface EarthMaterialOptions {
  dayMapPath: string;
  nightMapPath: string;
  cloudsMapPath: string;
  specularMapPath: string;
  onTextureLoad?: () => void; // Optional callback for each texture load
  onTextureError?: (path: string) => void; // Optional callback for each texture load failure
}

export class EarthMaterial extends THREE.ShaderMaterial {
  private sunDirectionUniform: THREE.Uniform<THREE.Vector3>;
  
  constructor(options: EarthMaterialOptions) {
    const textureLoader = new THREE.TextureLoader();
    
    // Load textures with proper settings and callbacks
    const loadTexture = (path: string): THREE.Texture =>
      textureLoader.load(
        path,
        () => {
          if (options.onTextureLoad) options.onTextureLoad();
        },
        undefined,
        () => {
          if (options.onTextureError) options.onTextureError(path);
        }
      );

    const dayMap = loadTexture(options.dayMapPath);
    dayMap.colorSpace = THREE.SRGBColorSpace;
    dayMap.anisotropy = 8;

    const nightMap = loadTexture(options.nightMapPath);
    nightMap.colorSpace = THREE.SRGBColorSpace;
    nightMap.anisotropy = 8;

    const cloudsMap = loadTexture(options.cloudsMapPath);
    cloudsMap.anisotropy = 8;

    const specularMap = loadTexture(options.specularMapPath);
    specularMap.anisotropy = 8;
    
    const sunDirectionUniform = new THREE.Uniform(new THREE.Vector3(1, 0, 0));
    
    super({
      vertexShader: earthVertexShader,
      fragmentShader: earthFragmentShader,
      uniforms: {
        dayMap: { value: dayMap },
        nightMap: { value: nightMap },
        cloudsMap: { value: cloudsMap },
        specularMap: { value: specularMap },
        sunDirection: sunDirectionUniform,
        sunRadiance: { value: EARTH_SUN_RADIANCE },
      },
    });
    
    this.sunDirectionUniform = sunDirectionUniform;
  }
  
  /**
   * Update the sun direction for the shader
   * @param direction Normalized direction vector pointing toward the sun (in world space)
   */
  setSunDirection(direction: THREE.Vector3): void {
    this.sunDirectionUniform.value.copy(direction);
  }
  
  /**
   * Dispose of material and textures
   */
  dispose(): void {
    const uniforms = this.uniforms;
    (uniforms.dayMap.value as THREE.Texture)?.dispose();
    (uniforms.nightMap.value as THREE.Texture)?.dispose();
    (uniforms.cloudsMap.value as THREE.Texture)?.dispose();
    (uniforms.specularMap.value as THREE.Texture)?.dispose();
    super.dispose();
  }
}
