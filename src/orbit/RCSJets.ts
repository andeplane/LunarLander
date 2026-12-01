import { AdditiveBlending, CylinderGeometry, Group, Mesh, ShaderMaterial, Vector3 } from 'three';
import type { FlightState } from './flight';
import { RCS_NOZZLES } from './RCS';

// The sixteen mouths of group13 on apollo-lm.glb, measured after LanderVisuals'
// exterior transform. Order within a quad is up, down, outward X, outward Z.
const MOUTHS = [
  [-1.037, 0.226, -0.995],
  [-1.037, -0.13, -0.995],
  [-1.195, 0.043, -1.007],
  [-1.053, 0.047, -1.16],
  [-0.966, 0.285, 1.095],
  [-0.966, -0.262, 1.095],
  [-1.115, 0.019, 1.089],
  [-0.871, 0.017, 1.211],
  [0.999, 0.226, -0.985],
  [0.999, -0.13, -0.985],
  [1.15, 0.053, -1.026],
  [0.983, 0.049, -1.15],
  [0.944, 0.285, 1.095],
  [0.944, -0.262, 1.095],
  [1.093, 0.003, 1.089],
  [0.849, 0.006, 1.211],
];

const up = new Vector3(0, 1, 0);
export class RCSJets {
  readonly group = new Group();
  private readonly plume = new CylinderGeometry(0.2, 0.038, 1.15, 16, 1, true).translate(
    0,
    0.575,
    0
  );
  private readonly glow = new ShaderMaterial({
    transparent: true,
    depthWrite: false,
    blending: AdditiveBlending,
    uniforms: { time: { value: 0 } },
    vertexShader: `
      varying float distanceAlong;
      varying vec3 surfaceNormal;
      varying vec3 toEye;
      void main() {
        distanceAlong = uv.y;
        surfaceNormal = normalMatrix * normal;
        vec4 eye = modelViewMatrix * vec4(position, 1.);
        toEye = -eye.xyz;
        gl_Position = projectionMatrix * eye;
      }`,
    fragmentShader: `
      uniform float time;
      varying float distanceAlong;
      varying vec3 surfaceNormal;
      varying vec3 toEye;
      void main() {
        float t = distanceAlong;
        float limb = abs(dot(normalize(surfaceNormal), normalize(toEye)));
        float density = pow(1. - t, 1.8) * smoothstep(0., .87, limb);
        float shimmer = .94 + .06 * sin(t * 25. - time * 43.);
        vec3 tint = mix(vec3(1., .92, .78), vec3(.49, .69, .95), smoothstep(.02, .60, t));
        gl_FragColor = vec4(tint, .73 * density * shimmer);
        #include <colorspace_fragment>
      }`,
  });
  private readonly nozzles = RCS_NOZZLES.map((direction, i) => {
    const jet = new Mesh(this.plume, this.glow);
    jet.position.fromArray(MOUTHS[i]);
    jet.quaternion.setFromUnitVectors(up, direction);
    jet.visible = false;
    this.group.add(jet);
    return jet;
  });

  update(state: FlightState) {
    this.glow.uniforms.time.value = state.elapsed % 1000;
    for (let i = 0; i < this.nozzles.length; i++) {
      const mesh = this.nozzles[i];
      const duty = state.rcsFiring[i];
      const phase = (state.elapsed * 12 + i * 0.37) % 1;
      // Small correction impulses pulse the valves; a full command burns steadily.
      mesh.visible = state.status === 'flying' && duty > 0 && phase <= Math.min(1, 4 * duty);
      if (mesh.visible) {
        const strength = Math.sqrt(duty);
        const width = 0.65 + 0.35 * strength;
        mesh.scale.set(width, 0.35 + 0.65 * strength, width);
      }
    }
  }

  dispose() {
    this.plume.dispose();
    this.glow.dispose();
    this.group.removeFromParent();
  }
}
