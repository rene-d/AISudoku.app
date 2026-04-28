#!/usr/bin/env python3
"""
Sudoku scanner debug — Vision + CoreImage + CoreGraphics (macOS natif).
Même pipeline exact que l'app iOS SudokuScanner.

Usage:
    python scan_debug.py [image.png] [options]
    python scan_debug.py grille.png --verbose
    python scan_debug.py grille.png --no-kitty

Sorties :
    debug_output/   — images intermédiaires
    terminal        — grille ASCII colorée + images inline Kitty
"""

import sys
import base64
import argparse
from pathlib import Path
from io import BytesIO

import Foundation
import Quartz
import AppKit
import Vision
from PIL import Image, ImageDraw, ImageFont

RECTIFIED_SIZE = 900
INSET = 0.12
CORNER_SHRINK = 0.035  # tire les 4 coins détectés vers le centre avant rectification
                       # pour exclure la bordure extérieure épaisse de la grille
OUTPUT = Path("debug_output")
EXPORT = False  # activé par --export-png


def _write(cg_or_pil, name: str):
    """Sauvegarde inconditionnelle (images principales pour Kitty)."""
    OUTPUT.mkdir(exist_ok=True)
    if isinstance(cg_or_pil, Image.Image):
        cg_or_pil.save(str(OUTPUT / name))
    else:
        save_cgimage(cg_or_pil, str(OUTPUT / name))


def _save(cg_or_pil, name: str):
    """Sauvegarde uniquement si --export-png (strips, cellules)."""
    if EXPORT:
        _write(cg_or_pil, name)


# ──────────────────────────────────────────────────────────────
# Utilitaires CGImage ↔ PIL
# ──────────────────────────────────────────────────────────────

def load_cgimage(path: str):
    url = Foundation.NSURL.fileURLWithPath_(str(Path(path).resolve()))
    src = Quartz.CGImageSourceCreateWithURL(url, None)
    if src is None:
        raise FileNotFoundError(f"Impossible de lire : {path}")
    return Quartz.CGImageSourceCreateImageAtIndex(src, 0, None)


def cgimage_to_pil(cg) -> Image.Image:
    bitmap = AppKit.NSBitmapImageRep.alloc().initWithCGImage_(cg)
    data = bitmap.representationUsingType_properties_(
        AppKit.NSBitmapImageFileTypePNG, {}
    )
    return Image.open(BytesIO(bytes(data)))


def pil_to_cgimage(pil_img):
    buf = BytesIO()
    pil_img.save(buf, format="PNG")
    raw = buf.getvalue()
    nsdata = Foundation.NSData.dataWithBytes_length_(raw, len(raw))
    bitmap = AppKit.NSBitmapImageRep.imageRepWithData_(nsdata)
    return bitmap.CGImage()


def save_cgimage(cg, path: str):
    url = Foundation.NSURL.fileURLWithPath_(str(Path(path).resolve()))
    dest = Quartz.CGImageDestinationCreateWithURL(url, "public.png", 1, None)
    if dest:
        Quartz.CGImageDestinationAddImage(dest, cg, None)
        Quartz.CGImageDestinationFinalize(dest)


# ──────────────────────────────────────────────────────────────
# 1. Détection — VNDetectRectanglesRequest
#    (identique à detectGrid() Swift)
# ──────────────────────────────────────────────────────────────

def detect_grid(cgimage):
    best = [None]

    def cb(req, err):
        obs = req.results()
        if obs:
            best[0] = max(
                obs,
                key=lambda o: o.boundingBox().size.width * o.boundingBox().size.height,
            )

    req = Vision.VNDetectRectanglesRequest.alloc().initWithCompletionHandler_(cb)
    req.setMinimumAspectRatio_(0.85)
    req.setMaximumAspectRatio_(1.15)
    req.setMinimumSize_(0.25)
    req.setMinimumConfidence_(0.6)
    req.setQuadratureTolerance_(20.0)
    req.setMaximumObservations_(5)

    handler = Vision.VNImageRequestHandler.alloc().initWithCGImage_options_(cgimage, {})
    handler.performRequests_error_([req], None)
    return best[0]


# ──────────────────────────────────────────────────────────────
# 2. Rectification — CIPerspectiveCorrection
#    (identique à rectifyGrid() Swift)
# ──────────────────────────────────────────────────────────────

def rectify_grid(cgimage, obs):
    w = Quartz.CGImageGetWidth(cgimage)
    h = Quartz.CGImageGetHeight(cgimage)

    # Vision détecte le rectangle au niveau *extérieur* de la bordure épaisse de la grille.
    # Si on rectifie tel quel, cette bordure se retrouve à l'intérieur de l'image 900×900 et
    # contamine les cellules de bord (rangées 0/8, colonnes 0/8) — Vision échoue alors à
    # lire les chiffres collés à la barre noire. On tire chaque coin vers le centroïde de
    # CORNER_SHRINK pour ne rectifier que l'intérieur de la grille.
    tl, tr = obs.topLeft(), obs.topRight()
    bl, br = obs.bottomLeft(), obs.bottomRight()
    cx = (tl.x + tr.x + bl.x + br.x) / 4.0
    cy = (tl.y + tr.y + bl.y + br.y) / 4.0
    s  = CORNER_SHRINK

    def v(p):
        # Vision: origin bottom-left [0,1] → CoreImage: origin bottom-left en pixels
        x = (p.x + (cx - p.x) * s) * w
        y = (p.y + (cy - p.y) * s) * h
        return Quartz.CIVector.vectorWithX_Y_(x, y)

    ci = Quartz.CIImage.imageWithCGImage_(cgimage)
    filt = Quartz.CIFilter.filterWithName_("CIPerspectiveCorrection")
    filt.setValue_forKey_(ci, "inputImage")
    filt.setValue_forKey_(v(tl), "inputTopLeft")
    filt.setValue_forKey_(v(tr), "inputTopRight")
    filt.setValue_forKey_(v(bl), "inputBottomLeft")
    filt.setValue_forKey_(v(br), "inputBottomRight")

    corrected = filt.valueForKey_("outputImage")
    if corrected is None:
        return None

    ext = corrected.extent()
    norm = corrected.imageByApplyingTransform_(
        Quartz.CGAffineTransformMakeTranslation(-ext.origin.x, -ext.origin.y)
    )
    ext2 = norm.extent()
    scaled = norm.imageByApplyingTransform_(
        Quartz.CGAffineTransformMakeScale(
            RECTIFIED_SIZE / ext2.size.width,
            RECTIFIED_SIZE / ext2.size.height,
        )
    )
    ctx = Quartz.CIContext.contextWithOptions_(None)
    return ctx.createCGImage_fromRect_(
        scaled, Quartz.CGRectMake(0, 0, RECTIFIED_SIZE, RECTIFIED_SIZE)
    )


# ──────────────────────────────────────────────────────────────
# 3. Binarisation locale — CIColorThresholdOtsu
#    (identique à binarizeLocal() Swift)
# ──────────────────────────────────────────────────────────────

def binarize_local(cgimage):
    ci  = Quartz.CIImage.imageWithCGImage_(cgimage)
    ctx = Quartz.CIContext.contextWithOptions_(None)
    extent = ci.extent()
    w = Quartz.CGImageGetWidth(cgimage)
    h = Quartz.CGImageGetHeight(cgimage)

    # 1. Niveaux de gris
    gf = Quartz.CIFilter.filterWithName_("CIColorControls")
    gf.setValue_forKey_(ci, "inputImage")
    gf.setValue_forKey_(0.0, "inputSaturation")
    gray = gf.valueForKey_("outputImage")
    if gray is None:
        return cgimage

    # 2. Grand blur → estimation du fond local (rayon = ½ petite dim, max 80 px)
    #    clampedToExtent() : étend les pixels de bord au lieu de noir hors-champ.
    #    Sans ça, le blur sur une bande de ~74 px (radius ~37) échantillonne du noir
    #    au-delà des bords → fond estimé trop sombre → gray/bg ≈ 1.0 → chiffres effacés.
    radius = float(min(max(min(w, h) / 2, 15), 80))
    bf = Quartz.CIFilter.filterWithName_("CIGaussianBlur")
    bf.setValue_forKey_(gray.imageByClampingToExtent(), "inputImage")
    bf.setValue_forKey_(radius, "inputRadius")
    bg_raw = bf.valueForKey_("outputImage")
    if bg_raw is None:
        bg_raw = gray
    bg = bg_raw.imageByCroppingToRect_(extent)

    # 3. Normalisation : gray / bg
    #    CIDivideBlendMode = min(inputBackgroundImage / inputImage, 1)
    #    → fond uniforme ≈ 1.0, chiffres ≈ 0.x — indépendant de l'éclairage
    df = Quartz.CIFilter.filterWithName_("CIDivideBlendMode")
    df.setValue_forKey_(bg,   "inputImage")            # diviseur (fond estimé)
    df.setValue_forKey_(gray, "inputBackgroundImage")  # dividende (image grise)
    normalized = df.valueForKey_("outputImage") or gray

    # 4. Otsu sur l'image normalisée (histogramme bimodal ~1.0 / ~0.x)
    #    Fallback : seuil fixe 0.85
    for name, extras in [
        ("CIColorThresholdOtsu", {}),
        ("CIColorThreshold", {"inputThreshold": 0.85}),
    ]:
        f = Quartz.CIFilter.filterWithName_(name)
        if f is None:
            continue
        f.setValue_forKey_(normalized, "inputImage")
        for k, val in extras.items():
            f.setValue_forKey_(val, k)
        out = f.valueForKey_("outputImage")
        if out is not None:
            result = ctx.createCGImage_fromRect_(out, extent)
            if result:
                return result

    return cgimage


# ──────────────────────────────────────────────────────────────
# 3b. Disambiguation 6 / 9
# ──────────────────────────────────────────────────────────────

def _check_6_or_9(pil_img: Image.Image, digit: int, verbose: bool = False,
                  tag: str = "") -> int:
    """
    Départage 6 / 9 par position verticale des pixels d'encre dans la bounding-box
    du chiffre lui-même (pas du crop) : on est insensible au recentrage et aux
    bordures de grille. On ignore en plus les lignes saturées (> 60 % sombres) qui
    sont typiquement des grid lines horizontales.

    6 : boucle en bas  → plus de pixels sombres sous le milieu de la bbox du chiffre.
    9 : boucle en haut → plus de pixels sombres au-dessus.

    Décision toujours prise (on ne fait plus confiance à Vision pour ces deux
    chiffres : il les confond).
    """
    if digit not in (6, 9):
        return digit
    gray = pil_img.convert("L")
    w, h = gray.size
    m = max(2, min(w, h) // 12)
    if w <= 2 * m or h <= 2 * m:
        return digit
    inner = gray.crop((m, m, w - m, h - m))
    iw, ih = inner.size
    pixels = list(inner.get_flattened_data())
    pmin, pmax = min(pixels), max(pixels)
    if pmax - pmin < 40:
        if verbose:
            print(f"       6/9 {tag}: uniform (pmax-pmin={pmax-pmin}), keep {digit}")
        return digit
    thr = (pmin + pmax) / 2

    # 1) y des pixels sombres, en ignorant les rangées quasi pleines (grid lines)
    dark_ys = []
    for y in range(ih):
        row_dark = [x for x in range(iw) if pixels[y * iw + x] < thr]
        if len(row_dark) >= iw * 0.6:    # ligne de grille — on saute
            continue
        dark_ys.extend([y] * len(row_dark))
    if len(dark_ys) < 20:
        if verbose:
            print(f"       6/9 {tag}: too little ink ({len(dark_ys)}), keep {digit}")
        return digit

    # 2) bbox verticale du chiffre
    y_min, y_max = min(dark_ys), max(dark_ys)
    if y_max - y_min < 8:
        if verbose:
            print(f"       6/9 {tag}: bbox too flat, keep {digit}")
        return digit
    mid = (y_min + y_max) / 2

    # 3) décompte haut/bas autour du MILIEU DU CHIFFRE (pas du crop)
    dark_top = sum(1 for y in dark_ys if y < mid)
    dark_bot = len(dark_ys) - dark_top
    decided = 6 if dark_bot > dark_top else 9
    if verbose:
        flag = f"{digit}→{decided}" if decided != digit else f"keep {digit}"
        print(f"       6/9 {tag}: bbox y=[{y_min}..{y_max}] "
              f"top={dark_top} bot={dark_bot} → {flag}")
    return decided


# ──────────────────────────────────────────────────────────────
# 4. OCR — VNRecognizeTextRequest
#    (identique à recognizeWithVision() Swift)
# ──────────────────────────────────────────────────────────────

def _make_request(cb):
    req = Vision.VNRecognizeTextRequest.alloc().initWithCompletionHandler_(cb)
    req.setRecognitionLevel_(Vision.VNRequestTextRecognitionLevelAccurate)
    req.setUsesLanguageCorrection_(False)
    req.setRecognitionLanguages_(["en-US"])
    req.setCustomWords_(["1", "2", "3", "4", "5", "6", "7", "8", "9"])
    return req


def _ci_scale(cgimage, target_h: int):
    """Scale CGImage via CIImage (identique à iOS)."""
    h_src = Quartz.CGImageGetHeight(cgimage)
    w_src = Quartz.CGImageGetWidth(cgimage)
    scale = target_h / h_src
    w2 = int(w_src * scale)
    ci = Quartz.CIImage.imageWithCGImage_(cgimage)
    sc = ci.imageByApplyingTransform_(Quartz.CGAffineTransformMakeScale(scale, scale))
    ctx = Quartz.CIContext.contextWithOptions_(None)
    return ctx.createCGImage_fromRect_(sc, Quartz.CGRectMake(0, 0, w2, target_h))


def ocr_strip(cgimage, verbose: bool = False) -> list[tuple[int, int, float]]:
    """VNRecognizeTextRequest sur bande 200px de haut."""
    strip = _ci_scale(cgimage, 200)
    if strip is None:
        return []
    finds = []

    def cb(req, err):
        for obs in req.results() or []:
            for cand in obs.topCandidates_(3):
                s = "".join(c for c in cand.string() if c.isdigit())
                conf = float(cand.confidence())
                bb = obs.boundingBox()
                if len(s) == 1 and 1 <= int(s) <= 9:
                    cx = bb.origin.x + bb.size.width / 2
                    col = min(8, max(0, int(cx * 9)))
                    if verbose:
                        print(f"       strip col≈{col} → '{s}' conf={conf:.2f}")
                    finds.append((col, int(s), conf))
                    break
                elif len(s) >= 2:
                    # Vision a fusionné plusieurs chiffres adjacents (ex. "82").
                    # On répartit chaque chiffre en divisant la bbox en parts égales.
                    if verbose:
                        print(f"       strip multi '{cand.string()}' conf={conf:.2f} → split {len(s)}")
                    for i, ch in enumerate(s):
                        if not (1 <= int(ch) <= 9):
                            continue
                        frac = (i + 0.5) / len(s)
                        x_frac = bb.origin.x + bb.size.width * frac
                        col = min(8, max(0, int(x_frac * 9)))
                        if verbose:
                            print(f"         → col≈{col} '{ch}' conf={conf:.2f}")
                        finds.append((col, int(ch), conf))
                    break
                elif verbose:
                    print(f"       strip REJECTED '{cand.string()}' s='{s}' conf={conf:.2f}")

    handler = Vision.VNImageRequestHandler.alloc().initWithCGImage_options_(strip, {})
    handler.performRequests_error_([_make_request(cb)], None)
    return finds


def ocr_cell(cgimage, row: int = -1, col: int = -1, verbose: bool = False) -> tuple[int, float] | None:
    """VNRecognizeTextRequest sur cellule 280×280."""
    w = max(Quartz.CGImageGetWidth(cgimage), Quartz.CGImageGetHeight(cgimage))
    scale = 280.0 / w
    ci = Quartz.CIImage.imageWithCGImage_(cgimage)
    sc = ci.imageByApplyingTransform_(Quartz.CGAffineTransformMakeScale(scale, scale))
    ctx = Quartz.CIContext.contextWithOptions_(None)
    up = ctx.createCGImage_fromRect_(sc, Quartz.CGRectMake(0, 0, 280, 280))
    if up is None:
        return None

    best = [None]

    def cb(req, err):
        for obs in req.results() or []:
            for cand in obs.topCandidates_(3):
                raw = cand.string()
                s = "".join(c for c in raw if c.isdigit())
                conf = float(cand.confidence())
                if len(s) == 1 and 1 <= int(s) <= 9:
                    if verbose:
                        print(f"       cell r{row}c{col} → '{s}' conf={conf:.2f}")
                    if best[0] is None or conf > best[0][1]:
                        best[0] = (int(s), conf)
                    break
                elif verbose:
                    print(f"       cell r{row}c{col} REJECTED raw='{raw}' s='{s}' conf={conf:.2f}")

    handler = Vision.VNImageRequestHandler.alloc().initWithCGImage_options_(up, {})
    handler.performRequests_error_([_make_request(cb)], None)
    return best[0]


# ──────────────────────────────────────────────────────────────
# 4b. Crop direct depuis l'image originale
#     Dernier recours quand la rectification tronque le chiffre
#     (ex. coin supérieur droit très proche du bord).
# ──────────────────────────────────────────────────────────────

def crop_cell_original(cgimage_orig, obs, row: int, col: int,
                        img_w: int, img_h: int,
                        inset: float = 0.0,
                        corner_shrink: float = CORNER_SHRINK) -> Image.Image | None:
    """
    Retourne le crop PIL de la cellule (row,col) depuis l'image originale.
    Applique corner_shrink pour exclure le cadre extérieur (cadre bleu magazine,
    bordure épaisse) — identique à rectify_grid — mais sans INSET supplémentaire,
    ce qui préserve les chiffres tronqués par la rectification+INSET.
    """
    tl, tr = obs.topLeft(), obs.topRight()
    bl, br = obs.bottomLeft(), obs.bottomRight()
    cx = (tl.x + tr.x + bl.x + br.x) / 4
    cy = (tl.y + tr.y + bl.y + br.y) / 4

    def adj(p):
        return (p.x + (cx - p.x) * corner_shrink,
                p.y + (cy - p.y) * corner_shrink)

    tl_a, tr_a = adj(tl), adj(tr)
    bl_a, br_a = adj(bl), adj(br)

    cf = 1.0 / 9
    ni = inset * cf
    u0 = col * cf + ni;        u1 = (col + 1) * cf - ni
    v0 = 1.0 - (row+1)*cf + ni; v1 = 1.0 - row*cf - ni

    def interp(u, v):
        nx = (1-u)*(1-v)*bl_a[0] + u*(1-v)*br_a[0] + (1-u)*v*tl_a[0] + u*v*tr_a[0]
        ny = (1-u)*(1-v)*bl_a[1] + u*(1-v)*br_a[1] + (1-u)*v*tl_a[1] + u*v*tr_a[1]
        return (nx * img_w, (1.0 - ny) * img_h)

    pts = [interp(u0, v1), interp(u1, v1), interp(u1, v0), interp(u0, v0)]
    xs = [p[0] for p in pts];  ys = [p[1] for p in pts]
    x0 = max(0, int(min(xs)));  x1 = min(img_w, int(max(xs)) + 1)
    y0 = max(0, int(min(ys)));  y1 = min(img_h, int(max(ys)) + 1)
    if x1 <= x0 or y1 <= y0:
        return None
    return cgimage_to_pil(cgimage_orig).crop((x0, y0, x1, y1))


# ──────────────────────────────────────────────────────────────
# 5. Pipeline complet
# ──────────────────────────────────────────────────────────────

def scan(image_path: str, verbose: bool = False):
    cgimage = load_cgimage(image_path)
    iw = Quartz.CGImageGetWidth(cgimage)
    ih = Quartz.CGImageGetHeight(cgimage)
    print(f"[SCAN] Image : {iw}×{ih}")

    # ── Détection
    obs = detect_grid(cgimage)
    if obs is None:
        print("[SCAN] ✗ Aucune grille détectée")
        return [], [], None

    # Debug : quadrilatère détecté
    pil_orig = cgimage_to_pil(cgimage)
    draw = ImageDraw.Draw(pil_orig)
    def vpt(p):
        return (p.x * iw, (1.0 - p.y) * ih)
    corners = [vpt(obs.topLeft()), vpt(obs.topRight()),
               vpt(obs.bottomRight()), vpt(obs.bottomLeft())]
    draw.polygon(corners, outline=(0, 220, 0), width=5)
    for p in corners:
        draw.ellipse((p[0]-9, p[1]-9, p[0]+9, p[1]+9), fill=(220, 0, 0))
    _write(pil_orig, "1_detection.png")
    print(f"[SCAN] ✓ Grille détectée (conf {obs.confidence():.2f})")

    # ── Rectification perspective
    rect_cg = rectify_grid(cgimage, obs)
    if rect_cg is None:
        print("[SCAN] ✗ Rectification échouée")
        return [], [], None
    print(f"[SCAN] ✓ Rectifié → {RECTIFIED_SIZE}×{RECTIFIED_SIZE}")

    bin_cg = binarize_local(rect_cg)
    _write(rect_cg, "2_rectified.png")
    _write(bin_cg,  "3_binary.png")

    # ── Crops via PIL
    pil_rect = cgimage_to_pil(rect_cg)
    # Binaire déjà normalisé sur toute la grille. On cropera directement ici
    # pour les cellules (au lieu de re-binariser case par case) : sur les
    # cases vides, l'Otsu local remonte le seuil et transforme la texture du
    # papier en speckle → Vision lit « 2 » avec conf 1.00 sur rien.
    pil_bin = cgimage_to_pil(bin_cg).convert("L")

    cell_h = RECTIFIED_SIZE / 9
    cell_w = RECTIFIED_SIZE / 9
    digits = [0]   * 81
    conf   = [0.0] * 81

    # Passe 1 : par ligne
    print("[SCAN] Passe 1 : per-row…")
    for row in range(9):
        iy = cell_h * 0.13
        y  = int(row * cell_h + iy)
        h  = int(cell_h - 2 * iy)
        strip_pil = pil_rect.crop((0, y, RECTIFIED_SIZE, y + h))
        strip_cg  = pil_to_cgimage(strip_pil)
        strip_bin = binarize_local(strip_cg)
        _save(strip_bin, f"strip_r{row}.png")

        if verbose:
            print(f"  row {row}:")
        for col, digit, c in ocr_strip(strip_bin, verbose=verbose):
            if digit in (6, 9):
                cx = int(col * cell_w + cell_w * INSET)
                cy = int(row * cell_h + cell_h * INSET)
                cw2 = int(cell_w * (1 - 2 * INSET))
                ch2 = int(cell_h * (1 - 2 * INSET))
                digit = _check_6_or_9(
                    pil_rect.crop((cx, cy, cx + cw2, cy + ch2)),
                    digit, verbose=verbose, tag=f"r{row}c{col}")
            idx = row * 9 + col
            if c > conf[idx]:
                digits[idx], conf[idx] = digit, c

    n1 = sum(1 for d in digits if d > 0)
    print(f"[SCAN]   → {n1} chiffres")

    # Passe 2 : par cellule (cases encore vides)
    print("[SCAN] Passe 2 : per-cell…")
    for row in range(9):
        for col in range(9):
            idx = row * 9 + col
            if digits[idx] != 0:
                continue
            x  = int(col * cell_w + cell_w * INSET)
            y  = int(row * cell_h + cell_h * INSET)
            cw = int(cell_w * (1 - 2 * INSET))
            ch = int(cell_h * (1 - 2 * INSET))
            cell_pil = pil_rect.crop((x, y, x + cw, y + ch))
            cell_bin_pil = pil_bin.crop((x, y, x + cw, y + ch))
            cell_bin = pil_to_cgimage(cell_bin_pil)
            _save(cell_bin, f"cell_r{row}c{col}.png")

            result = ocr_cell(cell_bin, row=row, col=col, verbose=verbose)
            if result is None:
                # Vision échoue parfois sur le binaire parfait (ex. 8 serrés
                # dans la case) mais lit le grayscale. On retente.
                result = ocr_cell(pil_to_cgimage(cell_pil),
                                  row=row, col=col, verbose=verbose)
            if result is None:
                # Canevas blanc 3× autour du chiffre — Vision possède un seuil
                # interne : un glyphe qui couvre ~50 % de son image d'entrée
                # est rejeté comme « non-texte ». On lui en laisse ~33 % pour
                # qu'il redétecte.
                # On utilise cell_bin_pil directement (pas de round-trip CGImage)
                # et on pré-scale en LANCZOS : l'antialiasing aide Vision à
                # détecter la région texte sur une image purement binaire.
                pad = max(cw, ch)
                padded = Image.new("L", (cw + 2 * pad, ch + 2 * pad), 255)
                padded.paste(cell_bin_pil, (pad, pad))
                padded_scaled = padded.resize((280, 280), Image.LANCZOS)
                result = ocr_cell(pil_to_cgimage(padded_scaled), row=row, col=col, verbose=verbose)
            if result is None:
                # Inset asymétrique : élimine uniquement la bordure de bloc
                # épaisse du côté où elle existe (cols 3/6 à gauche, 2/5 à droite ;
                # idem rows). Ça évite de sur-rogner le chiffre.
                boost = 0.10
                li = INSET + (boost if col in (3, 6) else 0)
                ri = INSET + (boost if col in (2, 5) else 0)
                ti = INSET + (boost if row in (3, 6) else 0)
                bi = INSET + (boost if row in (2, 5) else 0)
                x2 = int(col * cell_w + cell_w * li)
                y2 = int(row * cell_h + cell_h * ti)
                cw2 = int(cell_w * (1 - li - ri))
                ch2 = int(cell_h * (1 - ti - bi))
                cell2 = pil_rect.crop((x2, y2, x2 + cw2, y2 + ch2))
                cell2_bin = pil_to_cgimage(pil_bin.crop((x2, y2, x2 + cw2, y2 + ch2)))
                result = ocr_cell(cell2_bin, row=row, col=col, verbose=verbose)
                if result is None:
                    result = ocr_cell(pil_to_cgimage(cell2),
                                      row=row, col=col, verbose=verbose)
            if result is None:
                # Contexte 3 colonnes en niveaux de gris : pour les chiffres en
                # bord de bloc (ex. col 0 avec bordure inter-bloc en bas), Vision
                # a besoin de contexte adjacent pour localiser la région texte.
                # La bbox Vision est normalisée [0,1] sur le crop — on la reproject
                # en colonne de grille via les coordonnées pixel réelles.
                x_ctx    = max(0, int((col - 1) * cell_w))
                x_ctx2   = min(RECTIFIED_SIZE, int((col + 2) * cell_w))
                ctx_w_px = x_ctx2 - x_ctx
                ctx_gray = pil_rect.crop((x_ctx, y, x_ctx2, y + ch))
                ctx_gw, ctx_gh = ctx_gray.size
                ctx_s = 280 / max(ctx_gw, ctx_gh)
                ctx_scaled = ctx_gray.resize(
                    (int(ctx_gw * ctx_s), int(ctx_gh * ctx_s)), Image.LANCZOS)
                found_ctx = [None]

                def _ctx_cb(req, err):
                    for obs in req.results() or []:
                        for cand in obs.topCandidates_(3):
                            s = "".join(c for c in cand.string() if c.isdigit())
                            conf_c = float(cand.confidence())
                            if len(s) == 1 and 1 <= int(s) <= 9:
                                bb = obs.boundingBox()
                                cx_norm = bb.origin.x + bb.size.width / 2
                                x_in_grid = x_ctx + cx_norm * ctx_w_px
                                real_col  = min(8, max(0, int(x_in_grid / cell_w)))
                                if real_col == col:
                                    found_ctx[0] = (int(s), conf_c)
                                    if verbose:
                                        print(f"       ctx3col r{row}c{col} "
                                              f"→ '{s}' conf={conf_c:.2f}")
                            break

                req_ctx = _make_request(_ctx_cb)
                h_ctx = Vision.VNImageRequestHandler.alloc().initWithCGImage_options_(
                    pil_to_cgimage(ctx_scaled), {})
                h_ctx.performRequests_error_([req_ctx], None)
                result = found_ctx[0]

            if result is None:
                # Fallback image originale : crop direct sans rectification,
                # préserve les chiffres tronqués par CIPerspectiveCorrection.
                orig_cell = crop_cell_original(cgimage, obs, row, col, iw, ih)
                if orig_cell is not None:
                    s = 280 / max(orig_cell.size)
                    orig_scaled = orig_cell.resize(
                        (int(orig_cell.size[0] * s), int(orig_cell.size[1] * s)),
                        Image.LANCZOS)
                    result = ocr_cell(pil_to_cgimage(orig_scaled),
                                      row=row, col=col, verbose=verbose)

            if result:
                d_fixed = _check_6_or_9(cell_pil, result[0],
                                        verbose=verbose, tag=f"r{row}c{col}")
                digits[idx], conf[idx] = d_fixed, result[1]

    n2 = sum(1 for d in digits if d > 0)
    print(f"[SCAN]   → {n2} chiffres")

    # Image annotée finale
    ann = pil_rect.copy()
    draw = ImageDraw.Draw(ann)
    try:
        font = ImageFont.truetype("/System/Library/Fonts/Helvetica.ttc", 64)
    except Exception:
        font = ImageFont.load_default()

    for row in range(9):
        for col in range(9):
            idx = row * 9 + col
            d, c = digits[idx], conf[idx]
            if d == 0:
                continue
            cx = int((col + 0.5) * cell_w)
            cy = int((row + 0.5) * cell_h)
            color = (20, 160, 20) if c > 0.75 else (0, 100, 220) if c > 0.45 else (200, 0, 0)
            bbox = font.getbbox(str(d))
            tw = bbox[2] - bbox[0]
            th = bbox[3] - bbox[1]
            draw.text((cx - tw // 2, cy - th // 2), str(d), fill=color, font=font)
    _write(ann, "4_annotated.png")

    return digits, conf, pil_rect


# ──────────────────────────────────────────────────────────────
# 6. Affichage terminal
# ──────────────────────────────────────────────────────────────

_G = "\033[32m"
_O = "\033[33m"
_R = "\033[31m"
_D = "\033[2m"
_X = "\033[0m"


def print_grid(digits: list[int], confidence: list[float]):
    sep = "─────────"
    print(f"\n┌{sep}┬{sep}┬{sep}┐")
    for row in range(9):
        if row in (3, 6):
            print(f"├{sep}┼{sep}┼{sep}┤")
        line = "│"
        for col in range(9):
            if col in (3, 6):
                line += "│"
            idx = row * 9 + col
            d, c = digits[idx], confidence[idx]
            if d == 0:
                line += f" {_D}·{_X} "
            elif c > 0.75:
                line += f" {_G}{d}{_X} "
            elif c > 0.45:
                line += f" {_O}{d}{_X} "
            else:
                line += f" {_R}{d}{_X} "
        print(line + "│")
    print(f"└{sep}┴{sep}┴{sep}┘")
    print(f"  {_G}■{_X} conf>75%  {_O}■{_X} conf>45%  {_R}■{_X} incertaine\n")


def kitty_show(path: str, label: str = "", max_px: int = 900):
    if not Path(path).exists():
        return
    if label:
        print(f"\n── {label} ──")
    img = Image.open(path).convert("RGBA")
    w, h = img.size
    if w > max_px:
        img = img.resize((max_px, int(h * max_px / w)), Image.LANCZOS)
    w, h = img.size
    raw = base64.standard_b64encode(img.tobytes()).decode()
    chunk = 4096
    parts = [raw[i : i + chunk] for i in range(0, len(raw), chunk)]
    for i, part in enumerate(parts):
        m = 0 if i == len(parts) - 1 else 1
        hdr = (f"\x1b_Ga=T,f=32,s={w},v={h},m={m};" if i == 0
               else f"\x1b_Gm={m};")
        sys.stdout.write(hdr + part + "\x1b\\")
    sys.stdout.flush()
    print()


# ──────────────────────────────────────────────────────────────
# 7. main
# ──────────────────────────────────────────────────────────────

def main():
    global EXPORT
    ap = argparse.ArgumentParser(
        description="Sudoku scanner debug — Vision + CoreImage (macOS natif)"
    )
    ap.add_argument("image", nargs="?", default="grille.png")
    ap.add_argument("--no-kitty",   action="store_true", help="désactiver l'affichage Kitty")
    ap.add_argument("--verbose","-v", action="store_true", help="détail OCR par cellule")
    ap.add_argument("--export-png", action="store_true",
                    help=f"sauvegarder les images intermédiaires dans {OUTPUT}/")
    args = ap.parse_args()

    if not Path(args.image).exists():
        print(f"Erreur : fichier introuvable : {args.image}", file=sys.stderr)
        sys.exit(1)

    EXPORT = args.export_png

    digits, conf, _ = scan(args.image, verbose=args.verbose)

    if not digits:
        print("Échec : grille non détectée.")
        sys.exit(1)

    if not args.no_kitty:
        kitty_show(str(OUTPUT / "1_detection.png"), "1 — Détection (Vision)")
        kitty_show(str(OUTPUT / "2_rectified.png"), "2 — Rectification (CIPerspectiveCorrection)")
        kitty_show(str(OUTPUT / "3_binary.png"),    "3 — Binarisation normalisée")
        kitty_show(str(OUTPUT / "4_annotated.png"), "4 — Résultat OCR")

    print_grid(digits, conf)
    found = sum(1 for d in digits if d > 0)
    print(f"Résultat : {found}/81 chiffres reconnus")
    if args.export_png:
        print(f"Images : {OUTPUT}/  (détection, rectifiée, binaire, strips, cellules)")


if __name__ == "__main__":
    main()
