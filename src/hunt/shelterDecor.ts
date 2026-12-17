import {
  AdditiveBlending,
  CanvasTexture,
  DataTexture,
  LinearFilter,
  Sprite,
  SpriteMaterial,
  SRGBColorSpace,
} from 'three';

export const beaconLightY = 2.73;

// A small lens flare keeps the porch light legible when the lens itself
// projects to less than a pixel. Terrain still occludes it around ridges.

export function beaconHalo() {
  const size = 32,
    centre = (size - 1) / 2;
  const glow = new Uint8Array(size * size * 4);
  for (let i = 0; i < size * size; i++) {
    const radius = Math.hypot((i % size) - centre, Math.floor(i / size) - centre) / centre;
    glow.set([174, 255, 218, Math.round(170 * Math.max(0, 1 - radius) ** 3)], i * 4);
  }
  const haloMap = new DataTexture(glow, size, size);
  haloMap.magFilter = haloMap.minFilter = LinearFilter;
  haloMap.needsUpdate = true;
  const haloMaterial = new SpriteMaterial({
    map: haloMap,
    blending: AdditiveBlending,
    depthWrite: false,
  });
  const halo = new Sprite(haloMaterial);
  halo.position.set(0, beaconLightY, 0);
  halo.scale.setScalar(2.8);

  return { halo, haloMap, haloMaterial };
}
export function shelterSketch() {
  const canvas = document.createElement('canvas');
  canvas.width = 768;
  canvas.height = 190;
  const g = canvas.getContext('2d');
  if (!g) return;
  // Cloth-backed print mounts beside a pencil skyline sketch.
  g.fillStyle = '#35413c';
  g.fillRect(0, 0, canvas.width, canvas.height);
  g.fillStyle = '#cabda2';
  g.fillRect(10, 8, 228, 174);
  g.fillStyle = '#443e35';
  g.fillRect(18, 16, 212, 135);
  g.fillStyle = '#373d38';
  g.font = '13px monospace';
  g.fillText('SURVEY CREW   /   03', 23, 171);
  g.fillStyle = '#ded2b5';
  g.fillRect(252, 9, 505, 173);
  g.strokeStyle = '#584c3e';
  g.lineWidth = 3;
  g.beginPath();
  g.moveTo(271, 111);
  g.lineTo(333, 106);
  g.lineTo(374, 96);
  g.lineTo(392, 66);
  g.lineTo(402, 63);
  g.lineTo(418, 99);
  g.lineTo(483, 112);
  g.lineTo(546, 103);
  g.lineTo(568, 43);
  g.lineTo(587, 40);
  g.lineTo(608, 99);
  g.lineTo(663, 114);
  g.lineTo(737, 105);
  g.stroke();
  g.fillStyle = '#a64e32';
  g.beginPath();
  g.ellipse(488, 114, 13, 4, -0.15, 0, Math.PI * 2);
  g.fill();
  g.fillStyle = '#574b3e';
  g.font = '17px monospace';
  g.fillText('ORANGE SEAM  /  BETWEEN THE FINS', 271, 157);
  const texture = new CanvasTexture(canvas);
  texture.colorSpace = SRGBColorSpace;
  return texture;
}
