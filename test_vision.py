#!/usr/bin/env python3
"""
Test du pipeline Vision text recognition sur une image de sudoku.

Reproduit le pipeline Swift :
  1. Détection grille (VNDetectRectanglesRequest)
  2. Rectification perspective → 900x900 grayscale
  3. [Optionnel] Binarisation Otsu
  4. Passe 1 : Vision per-row  (bandes horizontales)
  5. Passe 2 : Vision per-cell (cellules encore vides)

Usage:
    python test_ml.py grille.jpg               # binarisé (défaut)
    python test_ml.py grille.jpg --no-binary   # grayscale pur
    python test_ml.py grille.jpg --compare     # compare les deux
    python test_ml.py grille.jpg --cell COL ROW
"""

import sys, os, argparse, warnings
warnings.filterwarnings("ignore")

from PIL import Image, ImageOps, ImageDraw
import numpy as np
import Vision, Foundation, Quartz

S = 900
INSET = 0.12
INSET_ROW = 0.13

# ── CGImage depuis PIL ────────────────────────────────────────────────────────

def pil_to_cg(pi: Image.Image):
    rgba = pi.convert("RGBA"); raw = rgba.tobytes()
    ns = Foundation.NSData.dataWithBytes_length_(raw, len(raw))
    prov = Quartz.CGDataProviderCreateWithCFData(ns)
    w, h = pi.size
    return Quartz.CGImageCreate(w, h, 8, 32, w*4,
        Quartz.CGColorSpaceCreateDeviceRGB(),
        Quartz.kCGImageAlphaPremultipliedLast,
        prov, None, False, Quartz.kCGRenderingIntentDefault)

# ── Détection grille ──────────────────────────────────────────────────────────

def detect_grid(pil_img: Image.Image):
    cg = pil_to_cg(pil_img)
    handler = Vision.VNImageRequestHandler.alloc().initWithCGImage_options_(cg, {})
    best = [None]
    def cb(req, err):
        results = req.results()
        if results:
            best[0] = max(results, key=lambda o: o.boundingBox().size.width * o.boundingBox().size.height)
    req = Vision.VNDetectRectanglesRequest.alloc().initWithCompletionHandler_(cb)
    req.setMinimumAspectRatio_(0.85); req.setMaximumAspectRatio_(1.15)
    req.setMinimumSize_(0.25);        req.setMinimumConfidence_(0.6)
    req.setQuadratureTolerance_(20.0); req.setMaximumObservations_(5)
    handler.performRequests_error_([req], None)
    if not best[0]: return None
    obs = best[0]; w, h = pil_img.size
    return (
        (obs.topLeft().x * w,     (1 - obs.topLeft().y) * h),
        (obs.topRight().x * w,    (1 - obs.topRight().y) * h),
        (obs.bottomLeft().x * w,  (1 - obs.bottomLeft().y) * h),
        (obs.bottomRight().x * w, (1 - obs.bottomRight().y) * h),
    )

# ── Rectification ─────────────────────────────────────────────────────────────

def rectify(pil_img: Image.Image, corners) -> Image.Image:
    tl, tr, bl, br = corners
    def find_coeffs(pa, pb):
        matrix = []
        for p1, p2 in zip(pa, pb):
            matrix.append([p1[0], p1[1], 1, 0, 0, 0, -p2[0]*p1[0], -p2[0]*p1[1]])
            matrix.append([0, 0, 0, p1[0], p1[1], 1, -p2[1]*p1[0], -p2[1]*p1[1]])
        A = np.matrix(matrix, dtype=float)
        B = np.array([p[i] for p in pb for i in range(2)], dtype=float)
        return np.array(np.linalg.lstsq(A, B, rcond=None)[0]).flatten()
    coeffs = find_coeffs([(0,0),(S,0),(S,S),(0,S)], [tl, tr, br, bl])
    return pil_img.transform((S, S), Image.PERSPECTIVE, coeffs, Image.BICUBIC)

# ── Binarisation Otsu ─────────────────────────────────────────────────────────

def binarize_otsu(gray: Image.Image) -> Image.Image:
    arr = np.array(gray)
    hist, _ = np.histogram(arr.flatten(), 256, [0, 256])
    total = arr.size; s = np.dot(np.arange(256), hist)
    w0, s0, best, thresh = 0, 0, 0, 128
    for i in range(256):
        w0 += hist[i]
        if not w0: continue
        w1 = total - w0
        if not w1: break
        s0 += i * hist[i]; m0, m1 = s0/w0, (s-s0)/w1
        b = w0 * w1 * (m0 - m1)**2
        if b > best: best, thresh = b, i
    print(f"  Otsu seuil: {thresh}")
    return Image.fromarray(np.where(arr <= thresh, 0, 255).astype(np.uint8))

# ── Cellule vide ──────────────────────────────────────────────────────────────

def dark_pct(cell: Image.Image) -> float:
    arr = np.array(cell.convert("L"))
    return (arr < 128).sum() / arr.size * 100

def is_empty(cell: Image.Image, thr: float) -> bool:
    return dark_pct(cell) < thr

def extract_cell(grid: Image.Image, col: int, row: int) -> Image.Image:
    cw, ch = S / 9, S / 9
    x = col * cw + cw * INSET; y = row * ch + ch * INSET
    return grid.crop((x, y, x + cw*(1-2*INSET), y + ch*(1-2*INSET)))

# ── Vision OCR ────────────────────────────────────────────────────────────────

def _text_req(cb):
    r = Vision.VNRecognizeTextRequest.alloc().initWithCompletionHandler_(cb)
    r.setRecognitionLevel_(1); r.setUsesLanguageCorrection_(False)
    r.setRecognitionLanguages_(["en-US"])
    r.setCustomWords_(["1","2","3","4","5","6","7","8","9"])
    return r

def vision_row(strip: Image.Image) -> dict:
    w, h = strip.size
    up = strip.resize((int(w * 200 / h), 200), Image.LANCZOS)
    handler = Vision.VNImageRequestHandler.alloc().initWithCGImage_options_(pil_to_cg(up), {})
    finds = {}
    def cb(req, err):
        if not req.results(): return
        for o in req.results():
            for c in o.topCandidates_(3):
                s = ''.join(x for x in str(c.string()) if x.isdigit())
                if len(s) == 1 and 1 <= int(s) <= 9:
                    bb = o.boundingBox()
                    mid_x = bb.origin.x + bb.size.width / 2
                    col = min(8, max(0, int(mid_x * 9)))
                    if col not in finds or float(c.confidence()) > finds[col][1]:
                        finds[col] = (int(s), float(c.confidence()))
                    break
    handler.performRequests_error_([_text_req(cb)], None)
    return finds

def vision_cell(cell: Image.Image):
    up = cell.resize((280, 280), Image.LANCZOS)
    handler = Vision.VNImageRequestHandler.alloc().initWithCGImage_options_(pil_to_cg(up), {})
    result = [None]
    def cb(req, err):
        if not req.results(): return
        for o in req.results():
            for c in o.topCandidates_(3):
                s = ''.join(x for x in str(c.string()) if x.isdigit())
                if len(s) == 1 and 1 <= int(s) <= 9:
                    result[0] = (int(s), float(c.confidence())); return
    handler.performRequests_error_([_text_req(cb)], None)
    return result[0]

def ocr_grid(grid: Image.Image, thr: float):
    cw, ch = S / 9, S / 9
    digits = [0]*81; confs = [0.0]*81

    for row in range(9):
        iy = row * ch + ch * INSET_ROW
        strip = grid.crop((0, iy, S, iy + ch*(1-2*INSET_ROW)))
        for col, (d, c) in vision_row(strip).items():
            idx = row*9+col
            if c > confs[idx]: digits[idx]=d; confs[idx]=c
    found1 = sum(1 for d in digits if d)

    for row in range(9):
        for col in range(9):
            idx = row*9+col
            if digits[idx]: continue
            cell = extract_cell(grid, col, row)
            if is_empty(cell, thr): continue
            r = vision_cell(cell)
            if r: digits[idx]=r[0]; confs[idx]=r[1]
    found2 = sum(1 for d in digits if d)

    return digits, confs, found1, found2

# ── Visualisation ─────────────────────────────────────────────────────────────

def save_result(digits, confs, path):
    V = 56
    out = Image.new("RGB", (9*V, 9*V), (200,200,200))
    draw = ImageDraw.Draw(out)
    for idx in range(81):
        col, row = idx%9, idx//9
        x, y = col*V, row*V
        d, c = digits[idx], confs[idx]
        bg = (240,240,240) if d==0 else (180,255,180) if c>0.75 else (255,220,150) if c>0.45 else (255,160,160)
        out.paste(Image.new("RGB",(V-2,V-2),bg),(x+1,y+1))
        draw.text((x+V//3, y+V//6), str(d) if d else "·", fill=(0,0,0))
        if d: draw.text((x+2, y+V-12), f"{c*100:.0f}%", fill=(60,60,60))
        draw.rectangle([x,y,x+V-1,y+V-1], outline=(80,80,80))
    out.save(path)

# ── Main ──────────────────────────────────────────────────────────────────────

def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("image")
    parser.add_argument("--cell", nargs=2, type=int, metavar=("COL","ROW"))
    parser.add_argument("--no-binary", action="store_true")
    parser.add_argument("--compare", action="store_true", help="Test binarisé ET grayscale")
    parser.add_argument("--empty-threshold", type=float, default=3.0,
                        help="%% pixels sombres max = case vide (défaut 3.0)")
    args = parser.parse_args()

    print("=== Rectification ===")
    orig = ImageOps.exif_transpose(Image.open(args.image))
    print(f"Source: {args.image}  {orig.size}")
    corners = detect_grid(orig)
    if not corners: print("ERREUR: grille non détectée"); sys.exit(1)
    tl, tr, bl, br = corners
    print(f"Coins: TL=({tl[0]:.0f},{tl[1]:.0f}) TR=({tr[0]:.0f},{tr[1]:.0f}) "
          f"BL=({bl[0]:.0f},{bl[1]:.0f}) BR=({br[0]:.0f},{br[1]:.0f})")
    rect = rectify(orig.convert("L"), corners)
    rect.save("rectified.png")
    print("Binarisation Otsu...", end=" ")
    binary = binarize_otsu(rect)
    binary.convert("RGB").save("binarized.png")
    print("Sauvé: rectified.png  binarized.png\n")

    thr = args.empty_threshold

    if args.cell:
        col, row = args.cell
        for label, grid in [("Grayscale", rect), ("Binarisé", binary)]:
            cell = extract_cell(grid, col, row)
            pct = dark_pct(cell)
            vide = is_empty(cell, thr)
            cell.save(f"cell_{col}_{row}_{label[:4].lower()}.png")
            if vide:
                print(f"[{label}] ({col},{row}) pixels sombres={pct:.1f}% → VIDE")
            else:
                r = vision_cell(cell)
                print(f"[{label}] ({col},{row}) pixels sombres={pct:.1f}% → "
                      + (f"prédit={r[0]} conf={r[1]*100:.1f}%" if r else "Vision: rien"))
        return

    configs = []
    if args.compare:
        configs = [("Grayscale", rect, "gray"), ("Binarisé Otsu", binary, "bin")]
    elif args.no_binary:
        configs = [("Grayscale", rect, "gray")]
    else:
        configs = [("Binarisé Otsu", binary, "bin")]

    for label, grid, tag in configs:
        print(f"{'='*50}")
        print(f"=== {label} ===")

        pcts = [dark_pct(extract_cell(grid, col, row)) for row in range(9) for col in range(9)]
        ps = sorted(pcts)
        n_vide = sum(1 for p in pcts if p < thr)
        print(f"Pixels sombres — Min:{ps[0]:.1f}%  Méd:{ps[40]:.1f}%  Max:{ps[-1]:.1f}%")
        print(f"Cases vides (< {thr}%): {n_vide}/81\n")

        digits, confs, found1, found2 = ocr_grid(grid, thr)

        for row in range(9):
            line = " ".join(str(digits[row*9+col]) if digits[row*9+col] else "·" for col in range(9))
            print(line)
        print(f"\nPasse-row: {found1}/81   Passe-cell: {found2}/81")
        save_result(digits, confs, f"result_{tag}.png")
        print(f"Sauvé: result_{tag}.png\n")

if __name__ == "__main__":
    main()
