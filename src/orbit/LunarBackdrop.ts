import {
  Matrix3,
  Mesh,
  OrthographicCamera,
  type PerspectiveCamera,
  PlaneGeometry,
  RepeatWrapping,
  Scene,
  ShaderMaterial,
  SRGBColorSpace,
  TextureLoader,
  Vector2,
  Vector3,
  type WebGLRenderer,
} from 'three';

export const SUN_DIRECTION = new Vector3(0.4, 0.68, -0.62).normalize();

const fragment = /* glsl */ `
  uniform sampler2D stars;
  uniform mat3 cameraBasis;
  uniform vec2 lens;
  varying vec2 screenPosition;
  const float PI = 3.14159265359;

  vec2 lunarUV(vec3 n) {
    return vec2(atan(-n.z,n.x) / (2.0*PI)+0.5, asin(clamp(n.y,-1.0,1.0))/PI+0.5);
  }

  vec3 globeSample(sampler2D image, vec2 uv) {
    vec2 dx = dFdx(uv), dy = dFdy(uv);
    // Longitude wraps at the antimeridian. Avoid selecting the coarsest mip
    // along that seam when adjacent pixels use opposite ends of the map.
    dx.x -= floor(dx.x+0.5);
    dy.x -= floor(dy.x+0.5);
    return textureGrad(image,uv,dx,dy).rgb;
  }

  void main() {
    vec3 ray = normalize(cameraBasis * vec3(screenPosition*lens,-1.0));
    vec3 color = globeSample(stars,lunarUV(ray))*0.28;
    gl_FragColor = vec4(color,1.0);
    #include <colorspace_fragment>
  }
`;

export class LunarBackdrop {
  private readonly scene = new Scene();
  private readonly camera = new OrthographicCamera(-1, 1, 1, -1, 0, 1);
  private readonly geometry = new PlaneGeometry(2, 2);
  private readonly stars = new TextureLoader().load(
    `${import.meta.env.BASE_URL}textures/8k_stars_milky_way.jpg`
  );
  private readonly material: ShaderMaterial;

  constructor() {
    this.stars.colorSpace = SRGBColorSpace;
    this.stars.wrapS = RepeatWrapping;
    this.material = new ShaderMaterial({
      vertexShader: `varying vec2 screenPosition;
        void main() { screenPosition=position.xy; gl_Position=vec4(position.xy,0.0,1.0); }`,
      fragmentShader: fragment,
      depthTest: false,
      depthWrite: false,
      uniforms: {
        stars: { value: this.stars },
        cameraBasis: { value: new Matrix3() },
        lens: { value: new Vector2() },
      },
    });
    const quad = new Mesh(this.geometry, this.material);
    quad.frustumCulled = false;
    this.scene.add(quad);
  }

  draw(renderer: WebGLRenderer, camera: PerspectiveCamera, basis: Matrix3) {
    const u = this.material.uniforms;
    const halfFov = Math.tan((camera.fov * Math.PI) / 360);
    u.lens.value.set(halfFov * camera.aspect, halfFov);
    u.cameraBasis.value.copy(basis);
    renderer.render(this.scene, this.camera);
  }

  dispose() {
    this.geometry.dispose();
    this.material.dispose();
    this.stars.dispose();
  }
}
