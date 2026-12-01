import {
  AdditiveBlending,
  BufferGeometry,
  Float32BufferAttribute,
  MathUtils,
  Mesh,
  ShaderMaterial,
} from 'three';

// Camera-facing sections sample the gas in 3D. Each sample has its own
// depth, allowing an opaque landing strut or terrain to occlude it naturally.
const SLICES = 32;
function volumeSlices() {
  const vertices: number[] = [];
  const indices: number[] = [];
  for (let slice = 0; slice < SLICES; slice++) {
    const depth = (2 * (slice + 0.5)) / SLICES - 1;
    const first = vertices.length / 3;
    vertices.push(-1, -1, depth, 1, -1, depth, 1, 1, depth, -1, 1, depth);
    indices.push(first, first + 1, first + 2, first, first + 2, first + 3);
  }
  const geometry = new BufferGeometry();
  geometry.setAttribute('position', new Float32BufferAttribute(vertices, 3));
  geometry.setIndex(indices);
  return geometry;
}

const vertexShader = /* glsl */ `
  uniform float radius, reach;
  varying vec3 gas;
  varying float stepLength, section;
  void main() {
    // Local directions for the camera's screen and depth axes. The model's
    // uniform scale cancels, so all optical distances remain in nozzle radii.
    vec3 right = normalize(vec3(modelViewMatrix[0].x, modelViewMatrix[1].x, modelViewMatrix[2].x));
    vec3 up = normalize(vec3(modelViewMatrix[0].y, modelViewMatrix[1].y, modelViewMatrix[2].y));
    vec3 eye = normalize(vec3(modelViewMatrix[0].z, modelViewMatrix[1].z, modelViewMatrix[2].z));
    float spread = 1.25 + 0.38 * reach;
    vec3 halfBox = vec3(spread, 0.5 * reach, spread);
    float depth = dot(abs(eye), halfBox);
    gas = vec3(0., -halfBox.y, 0.)
      + right * dot(abs(right), halfBox) * position.x
      + up * dot(abs(up), halfBox) * position.y
      + eye * depth * position.z;
    section = (position.z + 1.) * 0.5 * ${SLICES}.;
    stepLength = 2. * depth / ${SLICES}.;
    gl_Position = projectionMatrix * modelViewMatrix * vec4(gas * radius, 1.);
  }
`;

const fragmentShader = /* glsl */ `
  uniform float reach, power, flow;
  varying vec3 gas;
  varying float stepLength, section;
  void main() {
    float aft = -gas.y;
    if (aft <= 0. || aft >= reach) discard;
    float spread = 1. + aft * 0.68;
    float radiusSquared = dot(gas.xz, gas.xz);
    if (radiusSquared >= spread * spread) discard;
    float progress = aft / reach;
    float width = 0.69 + aft * 0.27;
    // Broadening streamlines carry faint, irregular ribbons away from the bell.
    // The aperture constrains only the launch, leaving no hard outer envelope.
    vec2 drift = vec2(sin(aft * 0.91 - flow), cos(aft * 0.68 - flow * 0.83));
    vec2 radial = (gas.xz - drift * progress * 0.22) / width;
    float r2 = dot(radial, radial);
    float aperture = 1. - smoothstep(0.86, 1., sqrt(radiusSquared) / spread);
    float strand = sin(radial.x * 5. + sin(radial.y * 4. + aft * 0.56 - flow));
    float density = exp(-1.65 * r2) * (0.72 + 0.28 * strand)
      * aperture * exp(-2.3 * progress) * (1. - smoothstep(0.52, 1., progress));
    float opacity = density * stepLength * (0.19 + 0.08 * power) * sqrt(power) / (1. + 0.10 * aft);
    gl_FragColor = vec4(mix(vec3(0.70, 0.47, 0.35), vec3(0.40, 0.40, 0.53),
      smoothstep(0., 0.39, progress)), 1.);
    #include <colorspace_fragment>
    // Keep sub-byte contributions in the diffuse tail when blending into the
    // 8-bit flight canvas. The stratified rounding is stable on a paused frame.
    float noise = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))) + section * 0.618034);
    gl_FragColor.rgb = floor(gl_FragColor.rgb * (255. * opacity) + noise) / 255.;
  }
`;

/** Dilute luminous exhaust from the LM descent bell in vacuum. Local aft is −Y. */
export class DescentPlume {
  readonly mesh: Mesh<BufferGeometry, ShaderMaterial>;
  private lastElapsed = -1;

  constructor(nozzleRadius: number) {
    const material = new ShaderMaterial({
      uniforms: {
        radius: { value: nozzleRadius },
        reach: { value: 0 },
        power: { value: 0 },
        flow: { value: 0 },
      },
      vertexShader,
      fragmentShader,
      transparent: true,
      blending: AdditiveBlending,
      depthWrite: false,
    });
    this.mesh = new Mesh(volumeSlices(), material);
    this.mesh.frustumCulled = false; // The shader expands the unit slices.
    this.mesh.visible = false;
  }

  update(throttle: number, elapsed: number) {
    const u = this.mesh.material.uniforms;
    const dt = this.lastElapsed < 0 ? 1 / 60 : MathUtils.clamp(elapsed - this.lastElapsed, 0, 0.1);
    if (elapsed < this.lastElapsed) u.power.value = 0;
    this.lastElapsed = elapsed;
    this.mesh.visible = throttle > 0;
    if (!this.mesh.visible) {
      u.power.value = 0;
      u.flow.value = 0;
      return;
    }
    u.power.value = MathUtils.damp(u.power.value, MathUtils.clamp(throttle, 0, 1), 16, dt);
    u.reach.value = 13 * Math.sqrt(u.power.value);
    u.flow.value += dt * (6 + u.power.value * 3);
  }

  dispose() {
    this.mesh.geometry.dispose();
    this.mesh.material.dispose();
  }
}
