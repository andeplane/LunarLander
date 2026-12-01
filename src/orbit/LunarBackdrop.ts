// Render the spherical surface analytically: a globe mesh detailed enough for a
// metre-high camera would need millions of triangles. Flight and map share one
// optical model, so the horizon and the physical touchdown radius agree.
import {
  LinearFilter,
  LinearMipmapLinearFilter,
  Matrix3,
  Mesh,
  OrthographicCamera,
  type PerspectiveCamera,
  PlaneGeometry,
  RepeatWrapping,
  Scene,
  ShaderMaterial,
  SRGBColorSpace,
  type Texture,
  TextureLoader,
  Vector2,
  Vector3,
  type WebGLRenderer,
} from 'three';
import { MOON_RADIUS } from './flight';

export const SUN_DIRECTION = new Vector3(0.7, 0.68, -0.52).normalize();

const fragment = /* glsl */ `
  uniform sampler2D albedo, stars, regolith;
  uniform bool hasAlbedo;
  uniform mat3 cameraBasis;
  uniform vec2 lens;
  uniform vec3 cameraNormal, sunDirection, surfacePhase;
  uniform float heightInRadii, radius;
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

  float groundSample(vec3 uvw, vec3 weights) {
    return dot(weights, vec3(texture2D(regolith,uvw.yz).r,
                             texture2D(regolith,uvw.zx).r,
                             texture2D(regolith,uvw.xy).r));
  }

  void main() {
    vec3 ray = normalize(cameraBasis * vec3(screenPosition*lens,-1.0));
    float b = (1.0+heightInRadii)*dot(cameraNormal,ray);
    // |origin|² - 1 factored to preserve the last few metres of altitude.
    float c = heightInRadii * (2.0+heightInRadii);
    float discriminant = b*b-c;
    vec3 color;
    if (b < 0.0 && discriminant >= 0.0) {
      float t = c / (-b+sqrt(discriminant));
      vec3 normal = normalize((1.0+heightInRadii)*cameraNormal+t*ray);
      vec2 uv = lunarUV(normal);
      vec3 rock = hasAlbedo ? globeSample(albedo,uv) : vec3(0.28);
      float range = t*radius;
      if (range < 3600.0) {
        // Blend the three planar projections so regolith keeps its scale at every latitude.
        vec3 metres = surfacePhase + ray*range;
        vec3 weights = normal*normal;
        weights *= weights;
        weights /= weights.x+weights.y+weights.z;
        float coarse = groundSample(metres/64.0,weights);
        float grain = groundSample(metres/4.0,weights);
        float detail = mix(coarse,grain,0.38*(1.0-smoothstep(10.0,130.0,range)));
        rock *= mix(1.0,0.28+1.27*detail,1.0-smoothstep(350.0,3600.0,range));
      }
      float illumination = 0.10+1.25*max(dot(normal,sunDirection),0.0);
      color = rock * illumination;
    } else {
      color = globeSample(stars,lunarUV(ray))*0.28;
    }
    gl_FragColor = vec4(color,1.0);
    #include <colorspace_fragment>
  }
`;

export class LunarBackdrop {
  private readonly scene = new Scene();
  private readonly camera = new OrthographicCamera(-1, 1, 1, -1, 0, 1);
  private readonly geometry = new PlaneGeometry(2, 2);
  private readonly textures: Texture[] = [];
  private readonly material: ShaderMaterial;

  constructor() {
    const loader = new TextureLoader();
    const load = (name: string, color: boolean, ready?: () => void) => {
      const tex = loader.load(`${import.meta.env.BASE_URL}textures/${name}`, ready);
      if (color) tex.colorSpace = SRGBColorSpace;
      tex.wrapS = RepeatWrapping;
      tex.minFilter = LinearMipmapLinearFilter;
      tex.magFilter = LinearFilter;
      this.textures.push(tex);
      return tex;
    };
    const hasAlbedo = { value: false };
    const albedo = load('moon-lroc-2k.jpg', true, () => {
      hasAlbedo.value = true;
    });
    const regolith = load('surface-high-detail.png', false);
    regolith.wrapT = RepeatWrapping;
    this.material = new ShaderMaterial({
      vertexShader: `varying vec2 screenPosition;
        void main() { screenPosition=position.xy; gl_Position=vec4(position.xy,0.0,1.0); }`,
      fragmentShader: fragment,
      depthTest: false,
      depthWrite: false,
      uniforms: {
        albedo: { value: albedo },
        hasAlbedo,
        stars: { value: load('8k_stars_milky_way.jpg', true) },
        regolith: { value: regolith },
        cameraBasis: { value: new Matrix3() },
        lens: { value: new Vector2() },
        cameraNormal: { value: new Vector3() },
        sunDirection: { value: SUN_DIRECTION },
        heightInRadii: { value: 0 },
        surfacePhase: { value: new Vector3() },
        radius: { value: MOON_RADIUS },
      },
    });
    const quad = new Mesh(this.geometry, this.material);
    quad.frustumCulled = false;
    this.scene.add(quad);
  }

  draw(renderer: WebGLRenderer, camera: PerspectiveCamera, centreToEye: Vector3, basis: Matrix3) {
    const u = this.material.uniforms;
    const halfFov = Math.tan((camera.fov * Math.PI) / 360);
    u.lens.value.set(halfFov * camera.aspect, halfFov);
    u.cameraBasis.value.copy(basis);
    u.cameraNormal.value.copy(centreToEye).normalize();
    u.heightInRadii.value = Math.max(0, (centreToEye.length() - MOON_RADIUS) / MOON_RADIUS);
    // Rebase texture coordinates on the CPU for sub-metre surface detail.
    u.surfacePhase.value.set(centreToEye.x % 64, centreToEye.y % 64, centreToEye.z % 64);
    renderer.render(this.scene, this.camera);
  }

  dispose() {
    this.geometry.dispose();
    this.material.dispose();
    for (const tex of this.textures) tex.dispose();
  }
}
