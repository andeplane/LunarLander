import {
  BufferAttribute,
  BufferGeometry,
  Matrix3,
  Mesh,
  PerspectiveCamera,
  Quaternion,
  RepeatWrapping,
  Scene,
  ShaderMaterial,
  SRGBColorSpace,
  TextureLoader,
  Vector2,
  Vector3,
  type WebGLRenderer,
} from 'three';
import { MOON_RADIUS } from './flight';
import {
  createGeologyTexture,
  TERRAIN_MAX_HEIGHT,
  TERRAIN_MIN_HEIGHT,
  terrainGeologyGLSL,
  terrainHeight,
} from './geology';
import { SUN_DIRECTION } from './LunarBackdrop';

// Each vertex stores its compass direction and its [0,1] radial ring. Expanding
// the single continuous mesh avoids edges between near and far terrain tiles.
const INNER_RADIUS = MOON_RADIUS + TERRAIN_MIN_HEIGHT;
const MOUNTAIN_HORIZON = Math.acos(INNER_RADIUS / (MOON_RADIUS + TERRAIN_MAX_HEIGHT));
const SECTORS = 160;
const RINGS = 128;
const SECTOR_ANGLE = (2 * Math.PI) / SECTORS;
const INDICES_PER_SECTOR = 3 + 6 * (RINGS - 1);

function createGrid() {
  const sectors = SECTORS;
  const rings = RINGS;
  const vertices = new Float32Array((1 + rings * sectors) * 3);
  const indices: number[] = [];
  for (let ring = 1; ring <= rings; ring++) {
    const first = 1 + (ring - 1) * sectors;
    for (let i = 0; i < sectors; i++) {
      const angle = (i * 2 * Math.PI) / sectors;
      const index = first + i;
      vertices.set([Math.cos(angle), ring / rings, Math.sin(angle)], index * 3);
    }
  }
  // An entire azimuth wedge is a contiguous draw range. On a horizontal
  // approach most wedges are behind the camera; their displacement needn't run.
  for (let i = 0; i < sectors; i++) {
    for (let ring = 1; ring <= rings; ring++) {
      const first = 1 + (ring - 1) * sectors,
        index = first + i,
        next = first + ((i + 1) % sectors);
      if (ring === 1) indices.push(0, next, index);
      else indices.push(index - sectors, next, index, index - sectors, next - sectors, next);
    }
  }
  const geometry = new BufferGeometry();
  geometry.setAttribute('position', new BufferAttribute(vertices, 3));
  geometry.setIndex(indices);
  return geometry;
}

const vertex = /* glsl */ `
  uniform mat3 patchToWorld, patchToView;
  uniform vec2 firstSector;
  uniform float moonRadius, eyeAltitude, gridScale, gridExponent;
  varying vec3 patchDatum, patchRadial;
  varying float vertexHeight;

  ${terrainGeologyGLSL}

  void main() {
    float arc = gridScale*(exp(position.y*gridExponent)-1.0) / moonRadius;
    float sinHalf = sin(0.5*arc);
    vec2 heading = mat2(firstSector.x,firstSector.y,-firstSector.y,firstSector.x)*position.xz;
    patchRadial = vec3(heading.x*sin(arc),cos(arc),heading.y*sin(arc));
    // cos(arc)-1 loses all precision at metre scale on a lunar-sized sphere.
    patchDatum = vec3(moonRadius*patchRadial.x,-eyeAltitude-2.0*moonRadius*sinHalf*sinHalf,
                      moonRadius*patchRadial.z);
    vertexHeight = terrainHeight(patchToWorld*patchRadial);
    vec3 viewPosition = patchToView*(patchDatum + patchRadial*vertexHeight);
    gl_Position = projectionMatrix*vec4(viewPosition,1.0);
  }
`;

const fragment = /* glsl */ `
  uniform sampler2D albedo, regolith;
  uniform bool hasAlbedo;
  uniform mat3 patchToWorld;
  uniform vec3 phase, sun, craftInPatch;
  varying vec3 patchDatum, patchRadial;
  varying float vertexHeight;

  ${terrainGeologyGLSL}

  vec3 surfaceAlbedo(vec3 n) {
    const float PI = 3.14159265;
    vec2 uv = vec2(0.5+atan(-n.z,n.x)/(2.0*PI),0.5+asin(clamp(n.y,-1.0,1.0))/PI);
    vec2 dx=dFdx(uv), dy=dFdy(uv);
    dx.x-=floor(dx.x+0.5);
    dy.x-=floor(dy.x+0.5);
    return hasAlbedo ? textureGrad(albedo,uv,dx,dy).rgb : vec3(0.31);
  }

  float regolithGrain(vec3 coords, vec3 weights) {
    return dot(weights,vec3(texture2D(regolith,coords.yz).r,texture2D(regolith,coords.zx).r,
                            texture2D(regolith,coords.xy).r));
  }

  void main() {
    vec3 n = normalize(patchRadial);
    vec3 worldNormal = patchToWorld*n;
    vec3 surface = patchDatum + n*vertexHeight;
    float distanceToEye = length(surface);
    float footprint = max(length(dFdx(surface)),length(dFdy(surface)));
    GeologySurface geology = sampleTerrainGeology(worldNormal,footprint);
    vec3 rock = surfaceAlbedo(worldNormal)*geology.albedo;
    vec3 normal = transpose(patchToWorld)*geology.normal;
    if (distanceToEye < 4500.0) {
      vec3 coords = phase + patchToWorld*surface;
      vec3 weights = worldNormal*worldNormal;
      weights*=weights;
      weights/=dot(weights,vec3(1.0));
      float coarse = regolithGrain(coords/64.0,weights);
      float fine = regolithGrain(coords/4.0,weights);
      float fineAmount = 1.0-smoothstep(0.08,1.5,footprint);
      float detail = (coarse-0.5)*0.75 + (fine-0.5)*fineAmount*0.28;
      float strength = 1.0-smoothstep(1700.0,4500.0,distanceToEye);
      rock *= 1.0+detail*strength;
      float grainHeight = strength*((coarse-0.5)*0.115 + (fine-0.5)*fineAmount*0.007);
      vec3 dx = dFdx(surface), dy = dFdy(surface);
      vec3 perturbation = dFdx(grainHeight)*cross(dy,normal) + dFdy(grainHeight)*cross(normal,dx);
      float determinant = dot(dx,cross(dy,normal));
      normal = normalize(abs(determinant)*normal - sign(determinant)*perturbation);
    }
    float light = 0.045 + 1.82*max(0.0,dot(normal,sun));
    // Project the vehicle's contact shadow along sunlight onto the actual relief.
    vec3 toCraft = craftInPatch - surface;
    float alongSun = dot(toCraft,sun);
    if (alongSun>0.0 && alongSun<70.0) {
      float separation = length(toCraft-sun*alongSun);
      float shadow = (1.0-smoothstep(1.6,2.5+alongSun*0.018,separation))*
                     (1.0-smoothstep(28.0,70.0,alongSun));
      light *= 1.0-0.64*shadow;
    }
    gl_FragColor = vec4(rock*light,1.0);
    #include <colorspace_fragment>
  }
`;

/** A curved elevation mesh centred beneath the actual observer in either camera. */
export class FlightTerrain {
  readonly craftPosition = new Vector3();
  private readonly eyeToCraft = new Vector3();
  private readonly sightline = new Vector3();
  private readonly scene = new Scene();
  private readonly camera = new PerspectiveCamera();
  private readonly geometry = createGrid();
  private readonly geology = createGeologyTexture();
  private readonly material: ShaderMaterial;
  private readonly up = new Vector3();
  private readonly right = new Vector3();
  private readonly forward = new Vector3(0, 0, 1);
  private readonly lastUp = new Vector3(1, 0, 0);
  private readonly transport = new Quaternion();
  private closeToGround = false;
  private readonly patchAxes = new Matrix3();
  private readonly viewAxes = new Matrix3();

  private readonly albedo = new TextureLoader().load(
    `${import.meta.env.BASE_URL}textures/moon-lroc-2k.jpg`
  );
  private readonly regolith = new TextureLoader().load(
    `${import.meta.env.BASE_URL}textures/surface-high-detail.png`
  );

  constructor() {
    this.albedo.colorSpace = SRGBColorSpace;
    this.albedo.wrapS = RepeatWrapping;
    this.regolith.wrapS = this.regolith.wrapT = RepeatWrapping;
    this.material = new ShaderMaterial({
      vertexShader: vertex,
      fragmentShader: fragment,
      uniforms: {
        moonRadius: { value: MOON_RADIUS },
        eyeAltitude: { value: 0 },
        gridScale: { value: 0 },
        firstSector: { value: new Vector2(1, 0) },
        gridExponent: { value: 0 },
        patchToWorld: { value: this.patchAxes },
        patchToView: { value: new Matrix3() },
        sun: { value: new Vector3() },
        phase: { value: new Vector3() },
        craftInPatch: { value: new Vector3() },
        geologyAtlas: { value: this.geology },
        albedo: { value: this.albedo },
        hasAlbedo: { value: false },
        regolith: { value: this.regolith },
      },
    });
    const mesh = new Mesh(this.geometry, this.material);
    mesh.frustumCulled = false;
    this.scene.add(mesh);
  }

  draw(
    renderer: WebGLRenderer,
    camera: PerspectiveCamera,
    centreToEye: Vector3,
    cameraToWorld: Matrix3
  ) {
    const u = this.material.uniforms;
    const eyeRadius = centreToEye.length();
    const eyeAltitude = eyeRadius - MOON_RADIUS;
    this.up.copy(centreToEye).divideScalar(eyeRadius);
    // Transport the rings smoothly through poles as well as the date line.
    this.transport.setFromUnitVectors(this.lastUp, this.up);
    this.forward.applyQuaternion(this.transport);
    this.right.crossVectors(this.up, this.forward).normalize();
    this.forward.crossVectors(this.right, this.up).normalize();
    this.lastUp.copy(this.up);
    // Bound the horizontal bearings of all screen rays by the view's diagonal
    // cone. When it contains the nadir every sector can contribute a pixel.
    this.sightline.setFromMatrix3Column(cameraToWorld, 2).negate();
    const dx = this.sightline.dot(this.right),
      dz = this.sightline.dot(this.forward);
    const horizontal = Math.hypot(dx, dz);
    const halfDiagonal = Math.atan(
      Math.tan((camera.fov * Math.PI) / 360) * Math.hypot(1, camera.aspect)
    );
    const sinHalf = Math.sin(halfDiagonal);
    let first = 0,
      count = SECTORS;
    if (horizontal > sinHalf) {
      const width = Math.asin(sinHalf / horizontal);
      first = Math.floor((Math.atan2(dz, dx) - width) / SECTOR_ANGLE) * SECTOR_ANGLE;
      count = Math.min(SECTORS, Math.ceil((2 * width) / SECTOR_ANGLE) + 2);
    }
    u.firstSector.value.set(Math.cos(first), Math.sin(first));
    this.geometry.setDrawRange(0, count * INDICES_PER_SECTOR);
    this.patchAxes.set(
      this.right.x,
      this.up.x,
      this.forward.x,
      this.right.y,
      this.up.y,
      this.forward.y,
      this.right.z,
      this.up.z,
      this.forward.z
    );
    this.viewAxes.copy(cameraToWorld).transpose();
    u.patchToView.value.multiplyMatrices(this.viewAxes, this.patchAxes);
    u.sun.value.set(
      SUN_DIRECTION.dot(this.right),
      SUN_DIRECTION.dot(this.up),
      SUN_DIRECTION.dot(this.forward)
    );
    u.phase.value.set(centreToEye.x % 64, centreToEye.y % 64, centreToEye.z % 64);
    this.eyeToCraft.copy(this.craftPosition).sub(centreToEye);
    u.craftInPatch.value.set(
      this.eyeToCraft.dot(this.right),
      this.eyeToCraft.dot(this.up) + 1.8,
      this.eyeToCraft.dot(this.forward)
    );
    const elevation = terrainHeight(this.up.x, this.up.y, this.up.z);
    const clearance = Math.max(0, eyeAltitude - elevation);
    this.closeToGround = clearance < 100;
    // Include mountains rising past the datum horizon even when the eye is down
    // in a valley. The patch follows the observer up to distant orbital views.
    const horizon = Math.acos(Math.min(1, INNER_RADIUS / eyeRadius));
    const outer = MOON_RADIUS * Math.min(Math.PI, horizon + MOUNTAIN_HORIZON + 0.005);
    const scale = Math.max(4, clearance * 0.28);
    u.gridScale.value = scale;
    u.gridExponent.value = Math.log1p(outer / scale);
    u.eyeAltitude.value = eyeAltitude;
    u.hasAlbedo.value = Boolean(u.albedo.value.image);
    this.camera.copy(camera, false);
    this.camera.near = Math.max(0.08, clearance * 0.002);
    this.camera.far = eyeRadius + 1.2 * MOON_RADIUS;
    this.camera.updateProjectionMatrix();
    renderer.render(this.scene, this.camera);
  }

  /** Chart positions are in lunar radii; preserve the terrain projection and depth. */
  matchChartDepth(camera: PerspectiveCamera) {
    camera.near = this.camera.near / MOON_RADIUS;
    camera.far = this.camera.far / MOON_RADIUS;
    camera.updateProjectionMatrix();
  }

  /** Close to the ground the metre-scale LM pass can share terrain depth accurately.
   * At orbital height the terrain near plane is beyond the vehicle. */
  matchNearDepth(camera: PerspectiveCamera) {
    if (!this.closeToGround) return false;
    camera.near = this.camera.near;
    camera.far = this.camera.far;
    camera.updateProjectionMatrix();
    return true;
  }

  dispose() {
    this.geometry.dispose();
    this.material.dispose();
    this.geology.dispose();
    this.albedo.dispose();
    this.regolith.dispose();
  }
}
