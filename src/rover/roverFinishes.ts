import {
  CanvasTexture,
  DataTexture,
  DoubleSide,
  EquirectangularReflectionMapping,
  MeshStandardMaterial,
  RepeatWrapping,
  RGBAFormat,
  SRGBColorSpace,
  TextureLoader,
} from 'three';

// Fine diamond wire cloth on the wheels and antenna, with actual openings.
function weave() {
  const canvas = document.createElement('canvas');
  canvas.width = canvas.height = 64;
  const ctx = canvas.getContext('2d');
  if (!ctx) throw new Error('Wheel weave needs a 2D canvas');
  ctx.fillStyle = '#000';
  ctx.fillRect(0, 0, 64, 64);
  ctx.strokeStyle = '#fff';
  ctx.lineWidth = 11;
  ctx.beginPath();
  for (let x = -64; x <= 64; x += 64) {
    ctx.moveTo(x, 0);
    ctx.lineTo(x + 64, 64);
    ctx.moveTo(x, 64);
    ctx.lineTo(x + 64, 0);
  }
  ctx.stroke();
  const texture = new CanvasTexture(canvas);
  texture.wrapS = texture.wrapT = RepeatWrapping;
  return texture;
}

// A tiny lunar sky/ground reflection probe brings out the visor and bare
// alloy. The actual scene sun supplies the moving directional highlights.
function reflectionProbe() {
  const width = 128,
    height = 64,
    data = new Uint8Array(width * height * 4);
  for (let y = 0; y < height; y++)
    for (let x = 0; x < width; x++) {
      const az = (2 * Math.PI * x) / width;
      const ridge = 32 + 1.6 * Math.sin(az * 5) + Math.sin(az * 11);
      const grain = Math.sin(x * 48.7 + y * 91.3) * 7;
      const v = y < ridge ? 98 + 42 * Math.cos(az - 1) + grain : 6;
      data.set([v, v, v, 255], 4 * (y * width + x));
    }
  const tex = new DataTexture(data, width, height, RGBAFormat);
  tex.mapping = EquirectangularReflectionMapping;
  tex.needsUpdate = true;
  return tex;
}

// A small equipment placard printed on the communications unit's outer face.
function equipmentPlate() {
  const c = document.createElement('canvas');
  c.width = 512;
  c.height = 192;
  const g = c.getContext('2d');
  if (!g) throw new Error('Rover markings need a 2D canvas');
  g.fillStyle = '#d0c9b4';
  g.fillRect(0, 0, 512, 192);
  for (let i = 0; i < 13; i++) {
    g.fillStyle = i % 2 === 0 ? '#954739' : '#d2cbb7';
    g.fillRect(16, 17 + i * 6, 137, 6);
  }
  g.fillStyle = '#333f53';
  g.fillRect(16, 17, 58, 42);
  g.fillStyle = '#cfcbb7';
  for (let j = 0; j < 9; j++)
    for (let i = 0; i < (j % 2 === 0 ? 6 : 5); i++)
      g.fillRect(19 + 9 * i + 4 * (j % 2), 19 + j * 4.5, 2.8, 2.8);
  g.fillStyle = '#252620';
  g.font = 'bold 33px sans-serif';
  g.fillText('UNITED STATES', 166, 65);
  g.fillRect(17, 109, 478, 3);
  g.font = 'bold 22px monospace';
  g.fillText('LUNAR COMMUNICATIONS', 18, 144);
  g.font = '17px monospace';
  g.fillText('RELAY UNIT    /    LCRU', 18, 172);
  const map = new CanvasTexture(c);
  map.colorSpace = SRGBColorSpace;
  return new MeshStandardMaterial({ map, roughness: 0.79 });
}

export function finishes() {
  const envMap = reflectionProbe();
  const metal = (color: number, metalness: number, roughness: number) =>
    new MeshStandardMaterial({ color, metalness, roughness, envMap, side: DoubleSide });
  const wire = metal(0xb2a69a, 0.65, 0.64),
    meshMap = weave();
  meshMap.repeat.set(70, 12);
  wire.alphaMap = meshMap;
  wire.alphaTest = 0.29;
  const net = metal(0xa38a59, 0.52, 0.59);
  net.alphaMap = meshMap.clone();
  net.alphaMap.repeat.set(70, 18);
  net.alphaTest = 0.38;
  const loader = new TextureLoader();
  function finish(url: string, metallic: number, roughness: number, relief: number) {
    const tex = loader.load(url);
    tex.colorSpace = SRGBColorSpace;
    tex.anisotropy = 4;
    const mat = metal(0xffffff, metallic, roughness);
    mat.map = tex;
    mat.bumpMap = tex;
    mat.bumpScale = relief;
    return mat;
  }
  return {
    alloy: finish(new URL('./textures/alloy.webp', import.meta.url).href, 0.58, 0.52, 0.0003),
    charcoal: metal(0x3b3935, 0.38, 0.62),
    ivory: finish(new URL('./textures/beta-cloth.webp', import.meta.url).href, 0.035, 0.83, 0.0013),
    seam: metal(0xaba598, 0.12, 0.82),
    fender: finish(new URL('./textures/fender.webp', import.meta.url).href, 0.12, 0.7, 0.0007),
    plate: equipmentPlate(),
    foil: finish(new URL('./textures/thermal-foil.webp', import.meta.url).href, 0.63, 0.34, 0.002),
    gold: metal(0xbb9558, 0.68, 0.41),
    visor: metal(0xffbc57, 0.93, 0.095),
    red: metal(0x993e31, 0.08, 0.68),
    wire,
    net,
  };
}
export type Finishes = ReturnType<typeof finishes>;
