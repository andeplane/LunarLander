#!/usr/bin/env python3
"""
Split the Milky Way photo into a starless glow texture plus a list of sharp
point stars, so the sky can draw stars as crisp points with true colours.

Inputs
  - public/textures/8k_stars_milky_way.jpg: equirectangular sky photo in
    galactic coordinates (the game's original sky).
  - stars.6.json from d3-celestial (https://github.com/ofrohn/d3-celestial,
    data/stars.6.json): the naked-eye stars to magnitude 6 with B-V colour
    index, derived from the HYG database (CC BY-SA, David Nash).

Outputs
  - public/textures/milky-way-glow.jpg: 4096x2048, point sources removed.
  - public/textures/star-points.bin: little-endian records of 16 bytes
      float32 x, y, z  direction in the sky sphere's local frame (three.js
                       SphereGeometry: x = -cos(phi) sin(theta), y = cos(theta),
                       z = sin(phi) sin(theta), phi = 2 pi u, theta = pi v,
                       v measured from the top row of the texture)
      uint8 r, g, b    colour (sRGB, brightest channel 255)
      uint8 mag        visual magnitude, (mag + 2) * 20, so -2 .. 10.75
    sorted brightest first. Catalog stars (mag <= 6) come first; fainter stars
    are measured from the photo where no catalog star is near.

Usage
  python3 scripts/bake_star_sky.py stars.6.json
  (then copy both outputs to native/Sources/QuietMoonAssets/GameData/)
"""

import argparse
import json
import struct
from pathlib import Path

import numpy as np
from PIL import Image
from scipy import ndimage

Image.MAX_IMAGE_PIXELS = None

ROOT = Path(__file__).resolve().parent.parent
TEXTURES = ROOT / "public" / "textures"

# Galactic (l, b) -> texture (u, v): the photo is the galactic sky turned
# 180 degrees about the axis towards the galactic centre (found by matching
# its brightest stars against the catalog).
GAL_FROM_EQ = np.array([
    [-0.0548755604, -0.8734370902, -0.4838350155],
    [0.4941094279, -0.4448296300, 0.7469822445],
    [-0.8676661490, -0.1980763734, 0.4559837762],
])


def radec_to_uv(ra_deg, dec_deg, lon_offset):
    ra, dec = np.radians(ra_deg), np.radians(dec_deg)
    eq = np.stack([np.cos(dec) * np.cos(ra), np.cos(dec) * np.sin(ra), np.sin(dec)], -1)
    gal = eq @ GAL_FROM_EQ.T
    l = np.degrees(np.arctan2(gal[:, 1], gal[:, 0]))
    b = np.degrees(np.arcsin(np.clip(gal[:, 2], -1, 1)))
    u = ((lon_offset - l) % 360.0) / 360.0
    v = (90.0 + b) / 180.0
    return u, v


def uv_to_dir(u, v):
    phi = u * 2.0 * np.pi
    theta = v * np.pi
    return np.stack([-np.cos(phi) * np.sin(theta), np.cos(theta), np.sin(phi) * np.sin(theta)], -1)


def bv_to_rgb(bv):
    """B-V colour index -> sRGB-ish colour of a blackbody, brightest channel 1.

    Temperature from Ballesteros (2012); blackbody colour from a fit to the
    CIE colour of Planck spectra (Tanner Helland). Desaturated a little: the
    eye sees star colours as pale tints.
    """
    bv = np.clip(bv, -0.4, 2.0)
    t = 4600.0 * (1.0 / (0.92 * bv + 1.7) + 1.0 / (0.92 * bv + 0.62)) / 100.0
    r = np.where(t <= 66, 255.0, 329.698727446 * np.power(np.maximum(t - 60, 1e-3), -0.1332047592))
    g = np.where(t <= 66, 99.4708025861 * np.log(t) - 161.1195681661,
                 288.1221695283 * np.power(np.maximum(t - 60, 1e-3), -0.0755148492))
    b = np.where(t >= 66, 255.0, np.where(t <= 19, 0.0, 138.5177312231 * np.log(np.maximum(t - 10, 1e-3)) - 305.0447927307))
    rgb = np.clip(np.stack([r, g, b], -1), 0, 255) / 255.0
    rgb = rgb / rgb.max(-1, keepdims=True)
    return 0.35 + 0.65 * rgb


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("catalog", help="d3-celestial stars.6.json")
    ap.add_argument("--sky", default=str(TEXTURES / "8k_stars_milky_way.jpg"))
    ap.add_argument("--lon-offset", type=float, default=180.0)
    ap.add_argument("--max-faint", type=int, default=24000)
    args = ap.parse_args()

    img = np.asarray(Image.open(args.sky).convert("RGB")).astype(np.float32)
    H, W, _ = img.shape
    lum = img.mean(-1)

    # Starless glow: a grey opening (disc footprint) removes features smaller
    # than the disc, i.e. stars; a light blur smooths what is left.
    yy, xx = np.mgrid[-5:6, -5:6]
    disc = xx * xx + yy * yy <= 25
    smooth = np.empty_like(img)
    for c in range(3):
        opened = ndimage.grey_opening(img[..., c], footprint=disc, mode="wrap")
        smooth[..., c] = ndimage.gaussian_filter(opened, 1.5, mode="wrap")
    smooth = np.minimum(smooth, img)

    # Point sources in the photo: local maxima of the residual
    resid = np.maximum(img - smooth, 0)
    rl = resid.mean(-1)
    # A star stands clear of the grain around it: in the bright Milky Way the
    # residual is full of small bumps (unresolved stars, JPEG noise) that would
    # otherwise come out as an even lattice of fake stars.
    mean = ndimage.uniform_filter(rl, size=31, mode="wrap")
    noise = np.sqrt(np.maximum(ndimage.uniform_filter(rl * rl, size=31, mode="wrap") - mean * mean, 0))
    peaks = (rl == ndimage.maximum_filter(rl, size=7, mode="wrap")) & (rl > np.maximum(8.0, mean + 3.0 * noise))
    ys, xs = np.nonzero(peaks)
    box = ndimage.uniform_filter(resid, size=(7, 7, 1), mode="wrap") * 49
    flux = box[ys, xs].mean(-1)
    color = box[ys, xs] / np.maximum(box[ys, xs].max(-1, keepdims=True), 1e-3)
    pu, pv = (xs + 0.5) / W, (ys + 0.5) / H
    pdir = uv_to_dir(pu, pv)

    # Replace only the detected stars by the smooth glow, with a soft edge, so
    # the grain of unresolved faint stars in the Milky Way stays.
    mask = ndimage.gaussian_filter(ndimage.maximum_filter(peaks.astype(np.float32), size=9, mode="wrap"), 1.0)
    mask = np.clip(mask * 2.0, 0, 1)[..., None]
    glow = img * (1 - mask) + smooth * mask
    Image.fromarray(np.clip(glow + 0.5, 0, 255).astype(np.uint8)).resize((W // 2, H // 2), Image.LANCZOS).save(
        TEXTURES / "milky-way-glow.jpg", quality=92)

    # Catalog
    feats = json.load(open(args.catalog))["features"]
    ra = np.array([f["geometry"]["coordinates"][0] for f in feats]) % 360.0
    dec = np.array([f["geometry"]["coordinates"][1] for f in feats])
    mag = np.array([f["properties"]["mag"] for f in feats], dtype=np.float64)
    def color_index(props):
        value = props.get("bv")
        return 0.6 if value is None or value == "" else float(value)

    bv = np.array([color_index(f["properties"]) for f in feats])
    cu, cv = radec_to_uv(ra, dec, args.lon_offset)
    cdir = uv_to_dir(cu, cv)
    crgb = bv_to_rgb(bv)

    # Match photo peaks to catalog stars (within 0.4 degrees)
    cos_tol = np.cos(np.radians(0.4))
    near_catalog = np.zeros(len(pdir), dtype=bool)
    matched_flux, matched_mag = [], []
    order = np.argsort(mag)
    for chunk in np.array_split(np.arange(len(pdir)), max(1, len(pdir) // 4000)):
        dots = pdir[chunk] @ cdir.T
        best = dots.argmax(1)
        hit = dots[np.arange(len(chunk)), best] > cos_tol
        near_catalog[chunk] = hit
        for i, j in zip(chunk[hit], best[hit]):
            matched_flux.append(flux[i])
            matched_mag.append(mag[j])
    matched_flux, matched_mag = np.array(matched_flux), np.array(matched_mag)
    print(f"photo peaks {len(pdir)}, matched to catalog {near_catalog.sum()}")

    # Photo flux -> magnitude, fitted on matched stars fainter than 3.5 (the
    # brightest are clipped in the photo)
    sel = matched_mag > 3.5
    zero = np.median(matched_mag[sel] + 2.5 * np.log10(np.maximum(matched_flux[sel], 1e-3)))
    print(f"zero point {zero:.2f} from {sel.sum()} stars")

    faint = ~near_catalog
    fmag = zero - 2.5 * np.log10(np.maximum(flux[faint], 1e-3))
    # Unmatched photo stars brighter than the catalog limit are star clusters
    # (h and chi Persei, ...) whose members are fainter than 6 one by one;
    # keep them, but no brighter than 5.
    fdir, fmag, fcol = pdir[faint], np.maximum(fmag, 5.0), color[faint]
    o = np.argsort(fmag)[: args.max_faint]
    fdir, fmag, fcol = fdir[o], fmag[o], 0.55 + 0.45 * fcol[o]
    print(f"faint photo stars {len(fmag)}, mag {fmag.min():.2f}..{fmag.max():.2f}")

    dirs = np.concatenate([cdir[order], fdir])
    mags = np.concatenate([mag[order], fmag])
    cols = np.concatenate([crgb[order], fcol])
    cols = cols / cols.max(-1, keepdims=True)

    out = bytearray()
    for d, m, c in zip(dirs, mags, cols):
        r, g, b = (np.clip(c * 255 + 0.5, 0, 255)).astype(np.uint8)
        q = int(np.clip(round((m + 2.0) * 20.0), 0, 255))
        out += struct.pack("<3f4B", float(d[0]), float(d[1]), float(d[2]), int(r), int(g), int(b), q)
    (TEXTURES / "star-points.bin").write_bytes(out)
    print(f"wrote {len(mags)} stars, {len(out)} bytes")


if __name__ == "__main__":
    main()
