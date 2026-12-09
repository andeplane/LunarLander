import * as THREE from 'three';

/**
 * Stars as sharp points with their true colours.
 *
 * Without air, stars are steady pin-points; only their brightness and a pale
 * tint (blue-white to orange, from the B-V colour index) tell them apart.
 * The data comes from scripts/bake_star_sky.py: the naked-eye catalog (to
 * magnitude 6) plus fainter stars measured from the Milky Way photo, whose
 * stars were removed from the sky texture (milky-way-glow.jpg) so none is
 * drawn twice.
 *
 * Each star is a small Gaussian spot that carries the star's whole flux:
 * faint stars stay sub-pixel sharp, and only bright ones spread a little,
 * as they would in an eye or a lens.
 *
 * Kept in step with native/Sources/QuietMoonRender/StarField.swift.
 */

/** Bytes per star record in star-points.bin (see the bake script). */
const RECORD_BYTES = 16;

/** Flux of a magnitude 0 star, in linear radiance x pixels. */
export const STAR_FLUX_MAG0 = 50;
/** Brightest a star's core may get before it spreads over more pixels. */
export const STAR_MAX_PEAK = 6;

const vertexShader = /* glsl */ `
attribute vec3 starColor;
attribute float magnitude;

uniform float fluxMag0;
uniform float maxPeak;
uniform float pixelRatio;
uniform float visibility;

varying vec3 vColor;
varying float vSigma;
varying float vRadius;

void main() {
  vec4 mvPosition = modelViewMatrix * vec4(position, 1.0);
  gl_Position = projectionMatrix * mvPosition;

  float flux = fluxMag0 * visibility * pow(10.0, -0.4 * magnitude);
  // Gaussian spot: sharp (sigma 0.65 px) until the core reaches maxPeak,
  // then wider so the total flux is kept.
  // (at least 0.6 device px, or a scaled-down render would undersample the spot)
  float sigma = max(max(0.65, sqrt(flux / (6.2831853 * maxPeak))) * pixelRatio, 0.6);
  float peak = flux / (6.2831853 * sigma * sigma) * pixelRatio * pixelRatio;
  vColor = starColor * peak;
  vSigma = sigma;
  vRadius = ceil(3.0 * sigma) + 1.0;
  gl_PointSize = 2.0 * vRadius;
  // Too faint to see: skip the fragments
  if (peak < 0.0008) gl_PointSize = 0.0;
}
`;

const fragmentShader = /* glsl */ `
varying vec3 vColor;
varying float vSigma;
varying float vRadius;

void main() {
  vec2 d = (gl_PointCoord - 0.5) * 2.0 * vRadius;
  float g = exp(-dot(d, d) / (2.0 * vSigma * vSigma));
  gl_FragColor = vec4(vColor * g, 1.0);
}
`;

export class StarFieldMaterial extends THREE.ShaderMaterial {
  constructor() {
    super({
      vertexShader,
      fragmentShader,
      uniforms: {
        fluxMag0: { value: STAR_FLUX_MAG0 },
        maxPeak: { value: STAR_MAX_PEAK },
        pixelRatio: { value: 1 },
        visibility: { value: 1 },
      },
      blending: THREE.AdditiveBlending,
      transparent: true,
      depthWrite: false,
    });
  }
}

/**
 * Parse star-points.bin into a Points object at the given radius. The
 * directions are in the sky sphere's local frame, so add the result as a
 * child of the sky sphere mesh.
 */
export function createStarField(data: ArrayBuffer, radius: number): THREE.Points<THREE.BufferGeometry, StarFieldMaterial> {
  const count = Math.floor(data.byteLength / RECORD_BYTES);
  const view = new DataView(data);
  const positions = new Float32Array(count * 3);
  const colors = new Float32Array(count * 3);
  const magnitudes = new Float32Array(count);
  for (let i = 0; i < count; i++) {
    const o = i * RECORD_BYTES;
    positions[i * 3] = view.getFloat32(o, true) * radius;
    positions[i * 3 + 1] = view.getFloat32(o + 4, true) * radius;
    positions[i * 3 + 2] = view.getFloat32(o + 8, true) * radius;
    // Colours are sRGB in the file; the shader works in linear light
    for (let c = 0; c < 3; c++) {
      const s = view.getUint8(o + 12 + c) / 255;
      colors[i * 3 + c] = s <= 0.04045 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4;
    }
    magnitudes[i] = view.getUint8(o + 15) / 20 - 2;
  }
  const geometry = new THREE.BufferGeometry();
  geometry.setAttribute('position', new THREE.BufferAttribute(positions, 3));
  geometry.setAttribute('starColor', new THREE.BufferAttribute(colors, 3));
  geometry.setAttribute('magnitude', new THREE.BufferAttribute(magnitudes, 1));
  const points = new THREE.Points(geometry, new StarFieldMaterial());
  points.name = 'StarField';
  points.frustumCulled = false;
  return points;
}
