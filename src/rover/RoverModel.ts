import {
  type BufferGeometry,
  CylinderGeometry,
  Group,
  type Material,
  Mesh,
  TorusGeometry,
  Vector3,
} from 'three';
import { SUN_SHADOW_FRAGMENT_PARS, type SunShadows } from '../rendering/SunShadows';
import { REST_LENGTH, type RoverBody, WHEELS } from './RoverBody';
import { RoverPanel } from './RoverPanel';
import { antenna, astronaut, chassis, wheelParts } from './roverAssemblies';
import { finishes } from './roverFinishes';
import { Parts } from './roverParts';

const up = new Vector3(0, 1, 0);

export class RoverModel {
  readonly root = new Group();
  readonly panel = new RoverPanel();
  private readonly crew: Group;
  setOccupied(occupied: boolean) {
    this.crew.visible = occupied;
  }
  setDriverView(cab: boolean) {
    this.crew.traverse((o) => {
      if (o instanceof Mesh) {
        if (cab) o.layers.disable(0);
        else o.layers.enable(0);
      }
    });
  }
  private wheels: { pivot: Group; spin: Group; arms: Mesh[] }[] = [];
  private readonly materials = finishes();

  constructor(shadows: SunShadows) {
    const receivers = [...Object.values(this.materials), this.panel.mesh.material];
    for (const material of receivers) {
      material.defines = { ...material.defines, SUN_SHADOW_MAP_SIZE: shadows.options.mapSize };
      material.onBeforeCompile = (shader) => {
        Object.assign(shader.uniforms, shadows.uniforms);
        shader.vertexShader = shader.vertexShader
          .replace('#include <common>', '#include <common>\nvarying vec3 vRoverWorld;')
          .replace(
            '#include <project_vertex>',
            `#include <project_vertex>
            vRoverWorld = (modelMatrix * vec4(transformed, 1.0)).xyz;`
          );
        shader.fragmentShader = shader.fragmentShader
          .replace(
            '#include <common>',
            `#include <common>
            varying vec3 vRoverWorld;
            ${SUN_SHADOW_FRAGMENT_PARS}`
          )
          .replace(
            '#include <lights_fragment_end>',
            `#include <lights_fragment_end>
            float roverSun = sunShadowVisibility(vRoverWorld, inverseTransformDirection(normal, viewMatrix));
            reflectedLight.directDiffuse *= roverSun;
            reflectedLight.directSpecular *= roverSun;`
          );
      };
    }
    const m = this.materials,
      p = new Parts();
    chassis(p, m);
    const suit = new Parts();
    astronaut(suit, m);
    this.crew = suit.finish();
    this.root.add(this.panel.mesh, this.crew);
    p.tube(m.alloy, [-0.49, 0.2, -1.2], [-0.48, 1.66, -1.18], 0.024, 0.017, 12);
    p.tube(m.charcoal, [-0.49, 0.72, -1.2], [-0.49, 0.92, -1.2], 0.034);
    p.tube(m.alloy, [-0.53, 0.03, -0.88], [-0.49, 0.88, -1.19], 0.014);
    this.root.add(p.finish(), antenna(m));
    const rim = wheelParts(m);
    const armGeometry = new CylinderGeometry(0.018, 0.018, 1, 8);
    for (const wheel of WHEELS) {
      const spin = rim.clone(),
        pivot = new Group(),
        f = new Parts();
      const shell = (
        radius: number,
        width: number,
        start: number,
        length: number,
        material: Material
      ) => {
        // Cylinder runs along X. Angle zero points up and the arc spans the wheel crown.
        const geo = new CylinderGeometry(radius, radius, width, 36, 1, true, start, length);
        geo.rotateZ(Math.PI / 2).rotateX(-Math.PI / 2);
        f.add(geo, material, [0, 0, 0]);
      };
      shell(0.456, 0.285, -1.12, 2.58, m.fender);
      for (const x of [-0.14, 0.14]) {
        const geo = new TorusGeometry(0.456, 0.007, 6, 36, 2.58);
        geo
          .rotateZ(-1.46)
          .rotateY(Math.PI / 2)
          .rotateX(Math.PI / 2);
        f.add(geo, m.gold, [x, 0, 0]);
      }
      for (const side of [-1, 1]) {
        f.tube(m.alloy, [side * 0.12, 0, 0], [side * 0.125, 0.39, 0.21], 0.011);
      }
      pivot.add(spin, f.finish());
      pivot.position.set(wheel.x, -REST_LENGTH, wheel.z);
      this.root.add(pivot);
      const arms = Array.from({ length: 4 }, () => {
        const arm = new Mesh(armGeometry, m.alloy);
        this.root.add(arm);
        return arm;
      });
      this.wheels.push({ pivot, spin, arms });
    }
  }

  private readonly start = new Vector3();
  private readonly direction = new Vector3();

  sync(body: RoverBody) {
    this.root.position.copy(body.position);
    this.root.quaternion.copy(body.rotation);
    for (const [i, { pivot, spin, arms }] of this.wheels.entries()) {
      const { x, z } = WHEELS[i];
      pivot.position.y = -body.lengths[i];
      pivot.rotation.y = body.angles[i];
      spin.rotation.x = body.spins[i];
      for (const [j, arm] of arms.entries()) {
        const h = j < 2 ? -0.075 : 0.055;
        this.start.set(Math.sign(x) * 0.49, h, z + (j % 2 === 0 ? -0.23 : 0.23));
        this.direction.set(x * 0.91, pivot.position.y + h, z).sub(this.start);
        arm.position.copy(this.start).addScaledVector(this.direction, 0.5);
        arm.scale.y = this.direction.length();
        arm.quaternion.setFromUnitVectors(up, this.direction.normalize());
      }
    }
  }

  dispose() {
    const geometries = new Set<BufferGeometry>();
    this.root.traverse((o) => {
      if (o instanceof Mesh) geometries.add(o.geometry);
    });
    for (const g of geometries) g.dispose();
    this.panel.dispose();
    this.materials.wire.alphaMap?.dispose();
    this.materials.net.alphaMap?.dispose();
    this.materials.visor.envMap?.dispose();
    for (const mat of Object.values(this.materials)) {
      mat.map?.dispose();
      mat.dispose();
    }
    this.root.removeFromParent();
  }
}
