import * as THREE from 'three';

/**
 * The Sun seen without air: a small, hard-edged white disc.
 *
 * With no atmosphere there is no sky glow, no corona to the eye and no
 * colour shift, so the disc is plain white with the photosphere's limb
 * darkening (the edge is ~45% as bright as the centre in visible light).
 * A short glare, like the glow in the eye or a lens, comes from
 * SunGlareMaterial and the bloom pass.
 */

const sunVertexShader = /* glsl */ `
varying vec3 vNormal;
varying vec3 vViewPosition;

void main() {
  vNormal = normalize(normalMatrix * normal);
  vec4 mvPosition = modelViewMatrix * vec4(position, 1.0);
  vViewPosition = -mvPosition.xyz;
  gl_Position = projectionMatrix * mvPosition;
}
`;

const sunFragmentShader = /* glsl */ `
uniform vec3 sunColor;
uniform float intensity;

varying vec3 vNormal;
varying vec3 vViewPosition;

void main() {
  float mu = max(dot(normalize(vNormal), normalize(vViewPosition)), 0.0);
  // Linear limb-darkening law, u = 0.55 (visible light)
  float limbDarkening = 1.0 - 0.55 * (1.0 - mu);
  gl_FragColor = vec4(sunColor * intensity * limbDarkening, 1.0);
}
`;

const glareVertexShader = /* glsl */ `
uniform float glareRadius;
varying vec2 vOffset;

void main() {
  // Camera-facing quad centred on the sun
  vOffset = position.xy;
  vec4 mvPosition = modelViewMatrix * vec4(0.0, 0.0, 0.0, 1.0);
  mvPosition.xy += position.xy * glareRadius;
  gl_Position = projectionMatrix * mvPosition;
}
`;

const glareFragmentShader = /* glsl */ `
uniform vec3 sunColor;
uniform float intensity;
uniform float discFraction;  // sun radius / glare radius
varying vec2 vOffset;

void main() {
  // Distance from the sun's centre in sun radii
  float r = length(vOffset) / discFraction;
  if (r > 1.0 / discFraction) discard;
  // Tight core glow plus a faint wide skirt, faded to zero at the quad edge
  float glare = 0.35 * exp(-(r - 1.0) * 2.5) + 0.03 * exp(-(r - 1.0) * 0.5);
  glare *= 1.0 - smoothstep(0.6, 1.0, r * discFraction);
  // Inside the disc the disc itself is far brighter; keep the glare smooth
  glare = r < 1.0 ? 0.38 : glare;
  gl_FragColor = vec4(sunColor * intensity * glare, 1.0);
}
`;

/** Glare quad half-size, in sun radii. */
const GLARE_RADII = 14;

/**
 * Short glare around the sun disc, drawn on a camera-facing quad.
 * Additive, so it only brightens what is behind it.
 */
export class SunGlareMaterial extends THREE.ShaderMaterial {
  constructor(sunRadius: number, color: THREE.Color | number = 0xfffaf0, intensity = 1.0) {
    super({
      vertexShader: glareVertexShader,
      fragmentShader: glareFragmentShader,
      uniforms: {
        sunColor: { value: new THREE.Color(color) },
        intensity: { value: intensity },
        glareRadius: { value: sunRadius * GLARE_RADII },
        discFraction: { value: 1 / GLARE_RADII },
      },
      blending: THREE.AdditiveBlending,
      transparent: true,
      depthWrite: false,
    });
  }
}

export interface SunMaterialOptions {
  color?: THREE.Color | number;
  intensity?: number;
}

export class SunMaterial extends THREE.ShaderMaterial {
  constructor(options: SunMaterialOptions = {}) {
    const color = options.color instanceof THREE.Color 
      ? options.color 
      : new THREE.Color(options.color ?? 0xfffaf0);
    
    const intensity = options.intensity ?? 6.0;
    
    super({
      vertexShader: sunVertexShader,
      fragmentShader: sunFragmentShader,
      uniforms: {
        sunColor: { value: color },
        intensity: { value: intensity },
      },
      // Disable depth write so sun doesn't occlude stars
      depthWrite: false,
      // Render after skybox but before terrain
      transparent: false,
    });
  }
  
  /**
   * Set the sun color
   */
  setColor(color: THREE.Color | number): void {
    if (color instanceof THREE.Color) {
      this.uniforms.sunColor.value.copy(color);
    } else {
      this.uniforms.sunColor.value.set(color);
    }
  }
  
  /**
   * Set the intensity (affects bloom strength)
   */
  setIntensity(intensity: number): void {
    this.uniforms.intensity.value = intensity;
  }
}
