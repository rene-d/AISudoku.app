// scan_debug.swift — Sudoku scanner debug (macOS natif)
// Même pipeline exact que l'app iOS SudokuScanner + variantes Python.
//
// Compilation :
//   swiftc -O scan_debug.swift -o scan_debug_bin
// Ou directement :
//   swift scan_debug.swift grille.png --verbose
//
// Options :
//   image           chemin vers l'image (défaut : grille.png)
//   --no-kitty      désactive l'affichage Kitty inline
//   --verbose, -v   détail OCR par cellule/bande
//   --export-png    sauvegarde les images intermédiaires dans debug_output/

import Foundation
import AppKit
import Vision
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics

// ──────────────────────────────────────────────────────────────
// Constantes globales
// ──────────────────────────────────────────────────────────────

let RECTIFIED_SIZE: CGFloat = 900
let INSET: CGFloat          = 0.12
let CORNER_SHRINK: CGFloat  = 0.035   // tire les coins vers le centroïde avant rectification
let OUTPUT_DIR              = "debug_output"
var EXPORT                  = false   // activé par --export-png

// ──────────────────────────────────────────────────────────────
// I/O images
// ──────────────────────────────────────────────────────────────

func loadCGImage(from path: String) -> CGImage? {
    let url = URL(fileURLWithPath: path) as CFURL
    guard let src = CGImageSourceCreateWithURL(url, nil) else {
        fputs("Erreur : impossible de lire \(path)\n", stderr); return nil
    }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}

func saveCGImage(_ cgImage: CGImage, to path: String) {
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath) as CFURL
    guard let dest = CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(dest, cgImage, nil)
    CGImageDestinationFinalize(dest)
}

func savePNG(_ nsImage: NSImage, to path: String) {
    guard let tiff = nsImage.tiffRepresentation,
          let rep  = NSBitmapImageRep(data: tiff),
          let data = rep.representation(using: .png, properties: [:]) else { return }
    try? data.write(to: URL(fileURLWithPath: path))
}

/// Sauvegarde inconditionnelle (images principales pour Kitty).
func write(_ cgImage: CGImage, name: String) {
    try? FileManager.default.createDirectory(atPath: OUTPUT_DIR,
                                             withIntermediateDirectories: true)
    saveCGImage(cgImage, to: "\(OUTPUT_DIR)/\(name)")
}

/// Sauvegarde uniquement si --export-png (strips, cellules intermédiaires).
func save(_ cgImage: CGImage, name: String) {
    if EXPORT { write(cgImage, name: name) }
}

// ──────────────────────────────────────────────────────────────
// Helpers pixel
// ──────────────────────────────────────────────────────────────

/// Renvoie les pixels en niveaux de gris (UInt8), width, height.
func grayPixels(of cgImage: CGImage) -> ([UInt8], Int, Int)? {
    let w = cgImage.width, h = cgImage.height
    var data = [UInt8](repeating: 0, count: w * h)
    guard let ctx = CGContext(
        data: &data, width: w, height: h,
        bitsPerComponent: 8, bytesPerRow: w,
        space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: CGImageAlphaInfo.none.rawValue)
    else { return nil }
    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
    return (data, w, h)
}

/// Données RGBA brutes pour Kitty (4 octets/pixel).
func rgbaData(of cgImage: CGImage) -> Data? {
    let w = cgImage.width, h = cgImage.height
    guard let ctx = CGContext(
        data: nil, width: w, height: h,
        bitsPerComponent: 8, bytesPerRow: w * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
    guard let ptr = ctx.data else { return nil }
    return Data(bytes: ptr, count: w * h * 4)
}

// ──────────────────────────────────────────────────────────────
// 1. Détection — VNDetectRectanglesRequest
// ──────────────────────────────────────────────────────────────

func detectGrid(in cgImage: CGImage) -> VNRectangleObservation? {
    var best: VNRectangleObservation?
    let req = VNDetectRectanglesRequest { req, _ in
        guard let obs = req.results as? [VNRectangleObservation] else { return }
        best = obs.max { $0.boundingBox.width * $0.boundingBox.height
                       < $1.boundingBox.width * $1.boundingBox.height }
    }
    req.minimumAspectRatio  = 0.85
    req.maximumAspectRatio  = 1.15
    req.minimumSize         = 0.25
    req.minimumConfidence   = 0.6
    req.quadratureTolerance = 20
    req.maximumObservations = 5
    try? VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([req])
    return best
}

// ──────────────────────────────────────────────────────────────
// 2. Rectification — CIPerspectiveCorrection + CORNER_SHRINK
// ──────────────────────────────────────────────────────────────

func rectifyGrid(_ cgImage: CGImage, obs: VNRectangleObservation) -> CGImage? {
    let w = CGFloat(cgImage.width)
    let h = CGFloat(cgImage.height)

    // Tire chaque coin vers le centroïde de CORNER_SHRINK
    // pour exclure la bordure épaisse de la grille (qui pollue les cellules de bord).
    let tl = obs.topLeft, tr = obs.topRight, bl = obs.bottomLeft, br = obs.bottomRight
    let cx = (tl.x + tr.x + bl.x + br.x) / 4
    let cy = (tl.y + tr.y + bl.y + br.y) / 4
    let s  = CORNER_SHRINK

    func adjust(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x + (cx - p.x) * s) * w,
                y: (p.y + (cy - p.y) * s) * h)
    }

    let ci = CIImage(cgImage: cgImage)
    let filter = CIFilter.perspectiveCorrection()
    filter.inputImage  = ci
    filter.topLeft     = adjust(tl)
    filter.topRight    = adjust(tr)
    filter.bottomLeft  = adjust(bl)
    filter.bottomRight = adjust(br)
    guard let corrected = filter.outputImage else { return nil }

    let normalized = corrected.transformed(
        by: CGAffineTransform(translationX: -corrected.extent.minX,
                              y: -corrected.extent.minY))
    let ext = normalized.extent
    guard ext.width > 0, ext.height > 0 else { return nil }
    let scaled = normalized.transformed(
        by: CGAffineTransform(scaleX: RECTIFIED_SIZE / ext.width,
                              y: RECTIFIED_SIZE / ext.height))
    let ctx = CIContext(options: [.useSoftwareRenderer: false])
    return ctx.createCGImage(scaled,
                             from: CGRect(x: 0, y: 0,
                                          width: RECTIFIED_SIZE, height: RECTIFIED_SIZE))
}

// ──────────────────────────────────────────────────────────────
// 3. Binarisation locale — Otsu normalisé par le fond
// ──────────────────────────────────────────────────────────────

func binarizeLocal(_ cgImage: CGImage) -> CGImage {
    let ci      = CIImage(cgImage: cgImage)
    let ctx     = CIContext(options: [.useSoftwareRenderer: false])
    let extent  = ci.extent

    // 1. Niveaux de gris
    let grayF = CIFilter.colorControls()
    grayF.inputImage  = ci
    grayF.saturation  = 0.0
    guard let gray = grayF.outputImage else { return cgImage }

    // 2. Grand blur → fond local. clampedToExtent() évite le noir hors-champ.
    let radius = CGFloat(min(max(min(extent.width, extent.height) / 2, 15), 80))
    guard let blurF = CIFilter(name: "CIGaussianBlur") else { return cgImage }
    blurF.setValue(gray.clampedToExtent(), forKey: kCIInputImageKey)
    blurF.setValue(radius,                 forKey: kCIInputRadiusKey)
    guard let bgRaw = blurF.outputImage else { return cgImage }
    let bg = bgRaw.cropped(to: extent)

    // 3. gray / bg → fond ≈ 1.0, chiffres ≈ 0.x
    guard let divF = CIFilter(name: "CIDivideBlendMode") else { return cgImage }
    divF.setValue(bg,   forKey: kCIInputImageKey)
    divF.setValue(gray, forKey: "inputBackgroundImage")
    guard let normalized = divF.outputImage else { return cgImage }

    // 4. Otsu, fallback seuil fixe 0.85
    for (name, extras): (String, [(String, Any)]) in [
        ("CIColorThresholdOtsu", []),
        ("CIColorThreshold",     [("inputThreshold", Float(0.85))])
    ] {
        guard let f = CIFilter(name: name) else { continue }
        f.setValue(normalized, forKey: kCIInputImageKey)
        for (k, v) in extras { f.setValue(v, forKey: k) }
        if let out = f.outputImage,
           let result = ctx.createCGImage(out, from: extent) { return result }
    }
    return cgImage
}

// ──────────────────────────────────────────────────────────────
// 3b. Disambiguation 6 / 9
// ──────────────────────────────────────────────────────────────

/// Départage 6/9 par position verticale des pixels d'encre dans la bbox du chiffre.
/// 6 : boucle en bas → plus de pixels sous le milieu.
/// 9 : boucle en haut → plus de pixels au-dessus.
func check6or9(_ cgImage: CGImage, digit: Int,
               verbose: Bool = false, tag: String = "") -> Int {
    guard digit == 6 || digit == 9 else { return digit }
    guard let (allPixels, w, h) = grayPixels(of: cgImage) else { return digit }

    let m = max(2, min(w, h) / 12)
    guard w > 2 * m, h > 2 * m else { return digit }

    // Crop intérieur (retire les marges)
    let iw = w - 2 * m, ih = h - 2 * m
    var pixels = [UInt8]()
    pixels.reserveCapacity(iw * ih)
    for y in m..<(h - m) {
        for x in m..<(w - m) {
            pixels.append(allPixels[y * w + x])
        }
    }

    let pmin = Int(pixels.min()!), pmax = Int(pixels.max()!)
    guard pmax - pmin >= 40 else {
        if verbose { print("       6/9 \(tag): uniform (pmax-pmin=\(pmax-pmin)), keep \(digit)") }
        return digit
    }
    let thr = Double(pmin + pmax) / 2.0

    // Collecte les y des pixels sombres, en ignorant les rangées quasi-pleines (grid lines)
    var darkYs = [Int]()
    for y in 0..<ih {
        let rowDark = (0..<iw).filter { x in Double(pixels[y * iw + x]) < thr }
        if Double(rowDark.count) >= Double(iw) * 0.6 { continue }
        darkYs.append(contentsOf: [Int](repeating: y, count: rowDark.count))
    }
    guard darkYs.count >= 20 else {
        if verbose { print("       6/9 \(tag): too little ink (\(darkYs.count)), keep \(digit)") }
        return digit
    }

    let yMin = darkYs.min()!, yMax = darkYs.max()!
    guard yMax - yMin >= 8 else {
        if verbose { print("       6/9 \(tag): bbox too flat, keep \(digit)") }
        return digit
    }
    let mid = Double(yMin + yMax) / 2.0
    let darkTop = darkYs.filter { Double($0) < mid }.count
    let darkBot = darkYs.count - darkTop
    let decided = darkBot > darkTop ? 6 : 9

    if verbose {
        let flag = decided != digit ? "\(digit)→\(decided)" : "keep \(digit)"
        print("       6/9 \(tag): bbox y=[\(yMin)..\(yMax)] top=\(darkTop) bot=\(darkBot) → \(flag)")
    }
    return decided
}

// ──────────────────────────────────────────────────────────────
// 4. Helpers OCR — VNRecognizeTextRequest
// ──────────────────────────────────────────────────────────────

func makeTextRequest(_ handler: @escaping (VNRequest, Error?) -> Void) -> VNRecognizeTextRequest {
    let req = VNRecognizeTextRequest(completionHandler: handler)
    req.recognitionLevel    = .accurate
    req.usesLanguageCorrection = false
    req.recognitionLanguages = ["en-US"]
    req.customWords         = ["1","2","3","4","5","6","7","8","9"]
    return req
}

func ciScale(_ cgImage: CGImage, targetH: Int) -> CGImage? {
    let hSrc = CGFloat(cgImage.height)
    let wSrc = CGFloat(cgImage.width)
    let scale = CGFloat(targetH) / hSrc
    let w2    = Int(wSrc * scale)
    let ci    = CIImage(cgImage: cgImage)
        .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    let ctx   = CIContext(options: [.useSoftwareRenderer: false])
    return ctx.createCGImage(ci, from: CGRect(x: 0, y: 0, width: w2, height: targetH))
}

// ──────────────────────────────────────────────────────────────
// 4a. OCR bande (per-row)
// ──────────────────────────────────────────────────────────────

func ocrStrip(_ cgImage: CGImage,
              verbose: Bool = false) -> [(col: Int, digit: Int, conf: Float)] {
    guard let strip = ciScale(cgImage, targetH: 200) else { return [] }
    var finds = [(col: Int, digit: Int, conf: Float)]()

    let req = makeTextRequest { req, _ in
        guard let obs = req.results as? [VNRecognizedTextObservation] else { return }
        for observation in obs {
            for cand in observation.topCandidates(3) {
                let s    = String(cand.string.filter { $0.isNumber })
                let conf = cand.confidence
                let bb   = observation.boundingBox
                if s.count == 1, let n = Int(s), n >= 1, n <= 9 {
                    let cx  = bb.origin.x + bb.size.width / 2
                    let col = min(8, max(0, Int(cx * 9)))
                    if verbose { print("       strip col≈\(col) → '\(s)' conf=\(String(format:"%.2f",conf))") }
                    finds.append((col, n, conf))
                    break
                } else if s.count >= 2 {
                    // Vision a fusionné plusieurs chiffres adjacents : on répartit
                    if verbose { print("       strip multi '\(cand.string)' conf=\(String(format:"%.2f",conf)) → split \(s.count)") }
                    for (i, ch) in s.enumerated() {
                        guard let n = Int(String(ch)), n >= 1, n <= 9 else { continue }
                        let frac  = (Double(i) + 0.5) / Double(s.count)
                        let xFrac = bb.origin.x + bb.size.width * CGFloat(frac)
                        let col   = min(8, max(0, Int(xFrac * 9)))
                        if verbose { print("         → col≈\(col) '\(ch)' conf=\(String(format:"%.2f",conf))") }
                        finds.append((col, n, conf))
                    }
                    break
                } else if verbose {
                    print("       strip REJECTED '\(cand.string)' s='\(s)' conf=\(String(format:"%.2f",conf))")
                }
            }
        }
    }
    try? VNImageRequestHandler(cgImage: strip, options: [:]).perform([req])
    return finds
}

// ──────────────────────────────────────────────────────────────
// 4b. OCR cellule (per-cell)
// ──────────────────────────────────────────────────────────────

func ocrCell(_ cgImage: CGImage,
             row: Int = -1, col: Int = -1,
             verbose: Bool = false) -> (digit: Int, conf: Float)? {
    let maxDim = max(cgImage.width, cgImage.height)
    let scale  = 280.0 / CGFloat(maxDim)
    let ci     = CIImage(cgImage: cgImage)
        .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    let ctx    = CIContext(options: [.useSoftwareRenderer: false])
    guard let up = ctx.createCGImage(ci, from: CGRect(x: 0, y: 0, width: 280, height: 280))
    else { return nil }

    var best: (Int, Float)?
    let req = makeTextRequest { req, _ in
        guard let obs = req.results as? [VNRecognizedTextObservation] else { return }
        for observation in obs {
            for cand in observation.topCandidates(3) {
                let raw  = cand.string
                let s    = String(raw.filter { $0.isNumber })
                let conf = cand.confidence
                if s.count == 1, let n = Int(s), n >= 1, n <= 9 {
                    if verbose { print("       cell r\(row)c\(col) → '\(s)' conf=\(String(format:"%.2f",conf))") }
                    if best == nil || conf > best!.1 { best = (n, conf) }
                    break
                } else if verbose {
                    print("       cell r\(row)c\(col) REJECTED raw='\(raw)' s='\(s)' conf=\(String(format:"%.2f",conf))")
                }
            }
        }
    }
    try? VNImageRequestHandler(cgImage: up, options: [:]).perform([req])
    return best
}

// ──────────────────────────────────────────────────────────────
// 4c. Crop direct depuis l'image originale (fallback rectification)
// ──────────────────────────────────────────────────────────────

/// Retourne le crop CGImage de la cellule (row,col) depuis l'image originale non-rectifiée.
/// Utile quand CIPerspectiveCorrection tronque les chiffres proches du bord.
func cropCellOriginal(_ cgImage: CGImage,
                      obs: VNRectangleObservation,
                      row: Int, col: Int,
                      cornerShrink: CGFloat = CORNER_SHRINK,
                      inset: CGFloat = 0.0) -> CGImage? {
    let imgW = CGFloat(cgImage.width)
    let imgH = CGFloat(cgImage.height)

    let tl = obs.topLeft, tr = obs.topRight
    let bl = obs.bottomLeft, br = obs.bottomRight
    let cx = (tl.x + tr.x + bl.x + br.x) / 4
    let cy = (tl.y + tr.y + bl.y + br.y) / 4

    func adj(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x + (cx - p.x) * cornerShrink,
                y: p.y + (cy - p.y) * cornerShrink)
    }
    let tla = adj(tl), tra = adj(tr), bla = adj(bl), bra = adj(br)

    let cf  = 1.0 / 9.0 as CGFloat
    let ni  = inset * cf
    let u0  = CGFloat(col) * cf + ni
    let u1  = CGFloat(col + 1) * cf - ni
    let v0  = 1.0 - CGFloat(row + 1) * cf + ni
    let v1  = 1.0 - CGFloat(row) * cf - ni

    func interp(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
        let nx = (1-u)*(1-v)*bla.x + u*(1-v)*bra.x + (1-u)*v*tla.x + u*v*tra.x
        let ny = (1-u)*(1-v)*bla.y + u*(1-v)*bra.y + (1-u)*v*tla.y + u*v*tra.y
        return CGPoint(x: nx * imgW, y: (1.0 - ny) * imgH)
    }

    let pts  = [interp(u0, v1), interp(u1, v1), interp(u1, v0), interp(u0, v0)]
    let xs   = pts.map { $0.x }, ys = pts.map { $0.y }
    let x0   = max(0, Int(xs.min()!))
    let x1   = min(Int(imgW), Int(xs.max()!) + 1)
    let y0   = max(0, Int(ys.min()!))
    let y1   = min(Int(imgH), Int(ys.max()!) + 1)
    guard x1 > x0, y1 > y0 else { return nil }
    return cgImage.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
}

// ──────────────────────────────────────────────────────────────
// Padding blanc autour d'un CGImage (pour aider Vision)
// ──────────────────────────────────────────────────────────────

func paddedImage(_ cgImage: CGImage, pad: Int) -> CGImage? {
    let w  = cgImage.width, h = cgImage.height
    let pw = w + 2 * pad, ph = h + 2 * pad
    guard let ctx = CGContext(
        data: nil, width: pw, height: ph,
        bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: CGImageAlphaInfo.none.rawValue)
    else { return nil }
    ctx.setFillColor(gray: 1.0, alpha: 1.0)
    ctx.fill(CGRect(x: 0, y: 0, width: pw, height: ph))
    ctx.draw(cgImage, in: CGRect(x: pad, y: pad, width: w, height: h))
    return ctx.makeImage()
}

func scaledCGImage(_ cgImage: CGImage, targetSize: Int) -> CGImage? {
    let mx    = max(cgImage.width, cgImage.height)
    let scale = CGFloat(targetSize) / CGFloat(mx)
    let ci    = CIImage(cgImage: cgImage)
        .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    let ctx   = CIContext(options: [.useSoftwareRenderer: false])
    return ctx.createCGImage(ci, from: CGRect(x: 0, y: 0,
                                              width: targetSize, height: targetSize))
}

// ──────────────────────────────────────────────────────────────
// 5. Pipeline complet
// ──────────────────────────────────────────────────────────────

@discardableResult
func scan(imagePath: String, verbose: Bool) -> ([Int], [Float])? {
    guard let cgImage = loadCGImage(from: imagePath) else { return nil }
    let iw = CGFloat(cgImage.width), ih = CGFloat(cgImage.height)
    print("[SCAN] Image : \(Int(iw))×\(Int(ih))")

    // ── Détection
    guard let obs = detectGrid(in: cgImage) else {
        print("[SCAN] ✗ Aucune grille détectée"); return nil
    }

    // Debug : quadrilatère détecté dessiné en Core Graphics (origin bottom-left → flip Y)
    try? FileManager.default.createDirectory(atPath: OUTPUT_DIR, withIntermediateDirectories: true)
    if let ctx = CGContext(
        data: nil,
        width: Int(iw), height: Int(ih),
        bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) {
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: iw, height: ih))
        // Vision : origin bottom-left → CGContext aussi (on ne flip pas)
        let corners: [CGPoint] = [
            CGPoint(x: obs.topLeft.x * iw,     y: obs.topLeft.y * ih),
            CGPoint(x: obs.topRight.x * iw,    y: obs.topRight.y * ih),
            CGPoint(x: obs.bottomRight.x * iw, y: obs.bottomRight.y * ih),
            CGPoint(x: obs.bottomLeft.x * iw,  y: obs.bottomLeft.y * ih),
        ]
        ctx.setStrokeColor(CGColor(red: 0, green: 0.86, blue: 0, alpha: 0.9))
        ctx.setLineWidth(5)
        ctx.addLines(between: corners + [corners[0]])
        ctx.strokePath()
        ctx.setFillColor(CGColor(red: 0.86, green: 0, blue: 0, alpha: 1))
        for p in corners {
            ctx.fillEllipse(in: CGRect(x: p.x - 9, y: p.y - 9, width: 18, height: 18))
        }
        if let annotated = ctx.makeImage() {
            saveCGImage(annotated, to: "\(OUTPUT_DIR)/1_detection.png")
        }
    } else {
        saveCGImage(cgImage, to: "\(OUTPUT_DIR)/1_detection.png")
    }
    print(String(format: "[SCAN] ✓ Grille détectée (conf %.2f)", obs.confidence))

    // ── Rectification
    guard let rectCG = rectifyGrid(cgImage, obs: obs) else {
        print("[SCAN] ✗ Rectification échouée"); return nil
    }
    print("[SCAN] ✓ Rectifié → \(rectCG.width)×\(rectCG.height)")

    let binCG = binarizeLocal(rectCG)
    write(rectCG, name: "2_rectified.png")
    write(binCG,  name: "3_binary.png")

    // ── Crops PIL-équivalent via CGImage
    let cellH = RECTIFIED_SIZE / 9
    let cellW = RECTIFIED_SIZE / 9
    var digits = [Int](repeating: 0, count: 81)
    var conf   = [Float](repeating: 0, count: 81)

    // Passe 1 : par ligne
    print("[SCAN] Passe 1 : per-row…")
    for row in 0..<9 {
        let iy      = cellH * 0.13
        let y       = CGFloat(row) * cellH + iy
        let h       = cellH - 2 * iy
        guard let stripCG = rectCG.cropping(to: CGRect(x: 0, y: y,
                                                        width: RECTIFIED_SIZE, height: h))
        else { continue }

        let stripBin = binarizeLocal(stripCG)
        save(stripBin, name: "strip_r\(row).png")

        if verbose { print("  row \(row):") }
        for f in ocrStrip(stripBin, verbose: verbose) {
            var digit = f.digit
            if digit == 6 || digit == 9 {
                let cx2  = Int(CGFloat(f.col) * cellW + cellW * INSET)
                let cy2  = Int(CGFloat(row)   * cellH + cellH * INSET)
                let cw2  = Int(cellW * (1 - 2 * INSET))
                let ch2  = Int(cellH * (1 - 2 * INSET))
                if let crop = rectCG.cropping(to: CGRect(x: cx2, y: cy2, width: cw2, height: ch2)) {
                    digit = check6or9(crop, digit: digit, verbose: verbose, tag: "r\(row)c\(f.col)")
                }
            }
            let idx = row * 9 + f.col
            if f.conf > conf[idx] { digits[idx] = digit; conf[idx] = f.conf }
        }
    }
    print("[SCAN]   → \(digits.filter { $0 > 0 }.count) chiffres")

    // Passe 2 : par cellule (cases encore vides)
    print("[SCAN] Passe 2 : per-cell…")
    for row in 0..<9 {
        for col in 0..<9 {
            let idx = row * 9 + col
            guard digits[idx] == 0 else { continue }

            let x    = CGFloat(col) * cellW + cellW * INSET
            let y    = CGFloat(row) * cellH + cellH * INSET
            let cw   = cellW * (1 - 2 * INSET)
            let ch   = cellH * (1 - 2 * INSET)
            guard let cellCG = rectCG.cropping(to: CGRect(x: x, y: y, width: cw, height: ch)),
                  let cellBin = binCG.cropping(to: CGRect(x: x, y: y, width: cw, height: ch))
            else { continue }
            save(cellBin, name: "cell_r\(row)c\(col).png")

            // Tentative 1 : binaire
            var result = ocrCell(cellBin, row: row, col: col, verbose: verbose)

            // Tentative 2 : grayscale (Vision lit parfois mieux le niveaux de gris)
            if result == nil {
                result = ocrCell(cellCG, row: row, col: col, verbose: verbose)
            }

            // Tentative 3 : canevas blanc 3× pour éviter le rejet "glyphe trop grand"
            if result == nil {
                let pad = max(Int(cw), Int(ch))
                if let padded    = paddedImage(cellBin, pad: pad),
                   let padScaled = scaledCGImage(padded, targetSize: 280) {
                    result = ocrCell(padScaled, row: row, col: col, verbose: verbose)
                }
            }

            // Tentative 4 : inset asymétrique (évite les bordures de blocs épaisses)
            if result == nil {
                let boost = 0.10 as CGFloat
                let li = INSET + (col == 3 || col == 6 ? boost : 0)
                let ri = INSET + (col == 2 || col == 5 ? boost : 0)
                let ti = INSET + (row == 3 || row == 6 ? boost : 0)
                let bi = INSET + (row == 2 || row == 5 ? boost : 0)
                let x2  = CGFloat(col) * cellW + cellW * li
                let y2  = CGFloat(row) * cellH + cellH * ti
                let cw2 = cellW * (1 - li - ri)
                let ch2 = cellH * (1 - ti - bi)
                if let c2bin = binCG.cropping(to: CGRect(x: x2, y: y2, width: cw2, height: ch2)) {
                    result = ocrCell(c2bin, row: row, col: col, verbose: verbose)
                }
                if result == nil,
                   let c2gray = rectCG.cropping(to: CGRect(x: x2, y: y2, width: cw2, height: ch2)) {
                    result = ocrCell(c2gray, row: row, col: col, verbose: verbose)
                }
            }

            // Tentative 5 : contexte 3 colonnes (aide Vision à localiser la région texte)
            if result == nil {
                let xCtx   = max(0, CGFloat(col - 1) * cellW)
                let xCtx2  = min(RECTIFIED_SIZE, CGFloat(col + 2) * cellW)
                let ctxWpx = xCtx2 - xCtx
                if let ctxGray = rectCG.cropping(to: CGRect(x: xCtx, y: y, width: ctxWpx, height: ch)) {
                    let ctxS = 280.0 / CGFloat(max(ctxGray.width, ctxGray.height))
                    let ctxCI = CIImage(cgImage: ctxGray)
                        .transformed(by: CGAffineTransform(scaleX: ctxS, y: ctxS))
                    let ctxCtx = CIContext(options: [.useSoftwareRenderer: false])
                    let ctxW2 = Int(CGFloat(ctxGray.width) * ctxS)
                    let ctxH2 = Int(CGFloat(ctxGray.height) * ctxS)
                    if let ctxScaled = ctxCtx.createCGImage(ctxCI,
                                                             from: CGRect(x: 0, y: 0,
                                                                          width: ctxW2, height: ctxH2)) {
                        var found: (Int, Float)?
                        let req = makeTextRequest { req, _ in
                            guard let obs2 = req.results as? [VNRecognizedTextObservation] else { return }
                            for observation in obs2 {
                                for cand in observation.topCandidates(3) {
                                    let s2 = String(cand.string.filter { $0.isNumber })
                                    guard s2.count == 1, let n = Int(s2), n >= 1, n <= 9 else { continue }
                                    let bb       = observation.boundingBox
                                    let cxNorm   = bb.origin.x + bb.size.width / 2
                                    let xInGrid  = xCtx + cxNorm * ctxWpx
                                    let realCol  = min(8, max(0, Int(xInGrid / cellW)))
                                    if realCol == col {
                                        found = (n, cand.confidence)
                                        if verbose {
                                            print("       ctx3col r\(row)c\(col) → '\(s2)' conf=\(String(format:"%.2f",cand.confidence))")
                                        }
                                    }
                                    break
                                }
                            }
                        }
                        try? VNImageRequestHandler(cgImage: ctxScaled, options: [:]).perform([req])
                        result = found
                    }
                }
            }

            // Tentative 6 : crop direct sur l'image originale (sans rectification)
            if result == nil {
                if let origCell = cropCellOriginal(cgImage, obs: obs, row: row, col: col),
                   let origScaled = scaledCGImage(origCell, targetSize: 280) {
                    result = ocrCell(origScaled, row: row, col: col, verbose: verbose)
                }
            }

            if let (d, c) = result {
                let dFixed = check6or9(cellCG, digit: d, verbose: verbose, tag: "r\(row)c\(col)")
                digits[idx] = dFixed
                conf[idx]   = c
            }
        }
    }
    print("[SCAN]   → \(digits.filter { $0 > 0 }.count) chiffres")

    // ── Image annotée finale
    let size   = NSSize(width: RECTIFIED_SIZE, height: RECTIFIED_SIZE)
    let annImg = NSImage(size: size)
    annImg.lockFocus()
    NSImage(cgImage: rectCG, size: size).draw(in: NSRect(origin: .zero, size: size))

    let fontSize   = CGFloat(64)
    let fontAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont(name: "Helvetica", size: fontSize) ?? NSFont.systemFont(ofSize: fontSize)
    ]
    for row in 0..<9 {
        for col in 0..<9 {
            let idx  = row * 9 + col
            let d    = digits[idx], c = conf[idx]
            guard d > 0 else { continue }
            let cx   = (CGFloat(col) + 0.5) * cellW
            let cy   = RECTIFIED_SIZE - (CGFloat(row) + 0.5) * cellH  // flip Y pour NSImage
            let color: NSColor = c > 0.75 ? NSColor(red: 0.08, green: 0.63, blue: 0.08, alpha: 1)
                               : c > 0.45 ? NSColor(red: 0, green: 0.39, blue: 0.86, alpha: 1)
                               :             NSColor(red: 0.78, green: 0, blue: 0, alpha: 1)
            var attrs = fontAttrs
            attrs[.foregroundColor] = color
            let str  = NSAttributedString(string: "\(d)", attributes: attrs)
            let sz   = str.size()
            str.draw(at: NSPoint(x: cx - sz.width / 2, y: cy - sz.height / 2))
        }
    }
    annImg.unlockFocus()
    try? FileManager.default.createDirectory(atPath: OUTPUT_DIR, withIntermediateDirectories: true)
    savePNG(annImg, to: "\(OUTPUT_DIR)/4_annotated.png")

    return (digits, conf)
}

// ──────────────────────────────────────────────────────────────
// 6. Affichage terminal
// ──────────────────────────────────────────────────────────────

let _G = "\u{001B}[32m"   // vert
let _O = "\u{001B}[33m"   // orange
let _R = "\u{001B}[31m"   // rouge
let _D = "\u{001B}[2m"    // dim
let _X = "\u{001B}[0m"    // reset

func printGrid(digits: [Int], confidence: [Float]) {
    let sep = "─────────"
    print("\n┌\(sep)┬\(sep)┬\(sep)┐")
    for row in 0..<9 {
        if row == 3 || row == 6 { print("├\(sep)┼\(sep)┼\(sep)┤") }
        var line = "│"
        for col in 0..<9 {
            if col == 3 || col == 6 { line += "│" }
            let idx = row * 9 + col
            let d = digits[idx], c = confidence[idx]
            if d == 0        { line += " \(_D)·\(_X) " }
            else if c > 0.75 { line += " \(_G)\(d)\(_X) " }
            else if c > 0.45 { line += " \(_O)\(d)\(_X) " }
            else             { line += " \(_R)\(d)\(_X) " }
        }
        print(line + "│")
    }
    print("└\(sep)┴\(sep)┴\(sep)┘")
    print("  \(_G)■\(_X) conf>75%  \(_O)■\(_X) conf>45%  \(_R)■\(_X) incertaine\n")
}

// ──────────────────────────────────────────────────────────────
// 7. Affichage Kitty inline
// ──────────────────────────────────────────────────────────────

func kittyShow(path: String, label: String = "", maxPx: Int = 900) {
    guard FileManager.default.fileExists(atPath: path),
          let cg = loadCGImage(from: path)
    else { return }

    if !label.isEmpty { print("\n── \(label) ──") }

    var w = cg.width, h = cg.height
    var finalCG: CGImage = cg
    if w > maxPx {
        let s  = CGFloat(maxPx) / CGFloat(w)
        let nh = Int(CGFloat(h) * s)
        if let sc = scaledCGImage(cg, targetSize: maxPx) {
            finalCG = sc; w = maxPx; h = nh
        }
    }

    guard let raw = rgbaData(of: finalCG) else { return }
    let b64   = raw.base64EncodedString()
    let chunk = 4096
    let parts = stride(from: 0, to: b64.count, by: chunk).map { i -> String in
        let start = b64.index(b64.startIndex, offsetBy: i)
        let end   = b64.index(start, offsetBy: min(chunk, b64.count - i))
        return String(b64[start..<end])
    }
    for (i, part) in parts.enumerated() {
        let m   = i == parts.count - 1 ? 0 : 1
        let hdr = i == 0
            ? "\u{1B}_Ga=T,f=32,s=\(w),v=\(h),m=\(m);"
            : "\u{1B}_Gm=\(m);"
        print(hdr + part + "\u{1B}\\", terminator: "")
    }
    print()
}

// ──────────────────────────────────────────────────────────────
// 8. main
// ──────────────────────────────────────────────────────────────

func run() {
    var args        = CommandLine.arguments.dropFirst()
    var imagePath   = "grille.png"
    var noKitty     = false
    var verbose     = false

    while let a = args.first {
        args = args.dropFirst()
        switch a {
        case "--no-kitty":   noKitty = true
        case "--verbose","-v": verbose = true
        case "--export-png": EXPORT = true
        default:
            if !a.hasPrefix("-") { imagePath = a }
        }
    }

    guard FileManager.default.fileExists(atPath: imagePath) else {
        fputs("Erreur : fichier introuvable : \(imagePath)\n", stderr); exit(1)
    }

    guard let (digits, confidence) = scan(imagePath: imagePath, verbose: verbose) else {
        print("Échec : grille non détectée."); exit(1)
    }

    if !noKitty {
        kittyShow(path: "\(OUTPUT_DIR)/1_detection.png",  label: "1 — Détection (Vision)")
        kittyShow(path: "\(OUTPUT_DIR)/2_rectified.png",  label: "2 — Rectification (CIPerspectiveCorrection)")
        kittyShow(path: "\(OUTPUT_DIR)/3_binary.png",     label: "3 — Binarisation normalisée")
        kittyShow(path: "\(OUTPUT_DIR)/4_annotated.png",  label: "4 — Résultat OCR")
    }

    printGrid(digits: digits, confidence: confidence)
    let found = digits.filter { $0 > 0 }.count
    print("Résultat : \(found)/81 chiffres reconnus")
    if EXPORT { print("Images : \(OUTPUT_DIR)/  (détection, rectifiée, binaire, strips, cellules)") }
}

run()
