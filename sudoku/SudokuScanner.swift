import Foundation
@preconcurrency import Vision
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins

struct ScannedGrid: Sendable, Equatable {
    var digits: [Int]
    var confidence: [Float]

    static let empty = ScannedGrid(
        digits: Array(repeating: 0, count: 81),
        confidence: Array(repeating: 0, count: 81)
    )
}

struct ScanOutput: @unchecked Sendable, Identifiable {
    let id = UUID()
    let grid: ScannedGrid
    let rectifiedImage: CGImage?
}

enum ScanError: Error, Sendable {
    case noGridDetected
    case visionFailed(String)
    case rectificationFailed
}

struct SudokuScanner: Sendable {
    nonisolated static let rectifiedSize: CGFloat = 900
    private static let inset: CGFloat = 0.12
    private static let cornerShrink: CGFloat = 0.035

    nonisolated init() {}

    // performScan est synchrone et bloquant : on le détache du main thread
    // pour que l'overlay spinner puisse s'afficher pendant le calcul.
    // onProgress est @MainActor → implicitement Sendable → franchit Task.detached.
    nonisolated func scan(
        _ cgImage: CGImage,
        onProgress: @MainActor @escaping (String) -> Void = { _ in }
    ) async -> Result<ScanOutput, ScanError> {
        await Task.detached(priority: .userInitiated) {
            Self.performScan(cgImage) { msg in
                Task { @MainActor in onProgress(msg) }
            }
        }.value
    }

    nonisolated func rectify(_ cgImage: CGImage) async -> CGImage? {
        guard let obs = Self.detectGrid(in: cgImage) else { return nil }
        return Self.rectifyGrid(cgImage, observation: obs)
    }

    // MARK: - Pipeline

    private static func performScan(
        _ cgImage: CGImage,
        progress: @Sendable (String) -> Void = { _ in }
    ) -> Result<ScanOutput, ScanError> {
        let dim = "[SCAN] Image : \(cgImage.width)×\(cgImage.height)"
        print(dim); progress(dim)
        guard let obs = detectGrid(in: cgImage) else {
            print("[SCAN] ✗ Aucune grille détectée")
            return .failure(.noGridDetected)
        }
        let det = String(format: "[SCAN] ✓ Grille détectée (conf %.2f)", obs.confidence)
        print(det); progress(det)
        guard let rectified = rectifyGrid(cgImage, observation: obs) else {
            return .failure(.rectificationFailed)
        }
        let rect = "[SCAN] ✓ Rectifié → \(rectified.width)×\(rectified.height)"
        print(rect); progress(rect)
        switch recognizeWithVision(rectified, original: cgImage, observation: obs, progress: progress) {
        case .failure(let err): return .failure(err)
        case .success(let grid): return .success(ScanOutput(grid: grid, rectifiedImage: rectified))
        }
    }

    // MARK: - Détection

    private static func detectGrid(in cgImage: CGImage) -> VNRectangleObservation? {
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

    // MARK: - Rectification + corner shrink

    private static func rectifyGrid(
        _ cgImage: CGImage,
        observation obs: VNRectangleObservation
    ) -> CGImage? {
        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)

        // Tire chaque coin vers le centroïde de cornerShrink pour exclure
        // la bordure épaisse de la grille (évite que les chiffres de bord
        // soient coupés par la barre noire après rectification).
        let tl = obs.topLeft, tr = obs.topRight
        let bl = obs.bottomLeft, br = obs.bottomRight
        let cx = (tl.x + tr.x + bl.x + br.x) / 4
        let cy = (tl.y + tr.y + bl.y + br.y) / 4
        let s  = cornerShrink

        func adj(_ p: CGPoint) -> CGPoint {
            CGPoint(x: (p.x + (cx - p.x) * s) * w,
                    y: (p.y + (cy - p.y) * s) * h)
        }

        let filter = CIFilter.perspectiveCorrection()
        filter.inputImage  = CIImage(cgImage: cgImage)
        filter.topLeft     = adj(tl)
        filter.topRight    = adj(tr)
        filter.bottomLeft  = adj(bl)
        filter.bottomRight = adj(br)
        guard let corrected = filter.outputImage else { return nil }

        let normalized = corrected.transformed(
            by: CGAffineTransform(translationX: -corrected.extent.minX,
                                  y: -corrected.extent.minY))
        let ext = normalized.extent
        guard ext.width > 0, ext.height > 0 else { return nil }
        let scaled = normalized.transformed(
            by: CGAffineTransform(scaleX: rectifiedSize / ext.width,
                                  y: rectifiedSize / ext.height))
        let ctx = CIContext(options: [.useSoftwareRenderer: false])
        return ctx.createCGImage(scaled,
                                 from: CGRect(x: 0, y: 0,
                                              width: rectifiedSize, height: rectifiedSize))
    }

    // MARK: - Binarisation locale (Otsu normalisé par le fond)

    private static func binarizeLocal(_ cgImage: CGImage) -> CGImage {
        let ci     = CIImage(cgImage: cgImage)
        let ctx    = CIContext(options: [.useSoftwareRenderer: false])
        let extent = ci.extent

        let grayF = CIFilter.colorControls()
        grayF.inputImage = ci
        grayF.saturation = 0.0
        guard let gray = grayF.outputImage else { return cgImage }

        let radius = CGFloat(min(max(min(extent.width, extent.height) / 2, 15), 80))
        guard let blurF = CIFilter(name: "CIGaussianBlur") else { return cgImage }
        blurF.setValue(gray.clampedToExtent(), forKey: kCIInputImageKey)
        blurF.setValue(radius,                 forKey: kCIInputRadiusKey)
        guard let bgRaw = blurF.outputImage else { return cgImage }
        let bg = bgRaw.cropped(to: extent)

        guard let divF = CIFilter(name: "CIDivideBlendMode") else { return cgImage }
        divF.setValue(bg,   forKey: kCIInputImageKey)
        divF.setValue(gray, forKey: "inputBackgroundImage")
        guard let normalized = divF.outputImage else { return cgImage }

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

    // MARK: - Disambiguation 6 / 9

    /// Décide 6 ou 9 par position verticale des pixels d'encre dans la bbox du chiffre.
    /// 6 : boucle en bas  → majorité des pixels sous le milieu.
    /// 9 : boucle en haut → majorité au-dessus.
    private static func check6or9(_ cgImage: CGImage, digit: Int) -> Int {
        guard digit == 6 || digit == 9 else { return digit }
        let w = cgImage.width, h = cgImage.height
        var raw = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(
            data: &raw, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return digit }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        let m = max(2, min(w, h) / 12)
        guard w > 2 * m, h > 2 * m else { return digit }
        let iw = w - 2 * m, ih = h - 2 * m
        var pixels = [UInt8](); pixels.reserveCapacity(iw * ih)
        for y in m..<(h - m) {
            pixels.append(contentsOf: raw[(y * w + m)..<(y * w + m + iw)])
        }

        let pmin = Int(pixels.min()!), pmax = Int(pixels.max()!)
        guard pmax - pmin >= 40 else { return digit }
        let thr = Double(pmin + pmax) / 2.0

        var darkYs = [Int]()
        for y in 0..<ih {
            let row = pixels[(y * iw)..<(y * iw + iw)]
            let dark = row.filter { Double($0) < thr }
            if Double(dark.count) >= Double(iw) * 0.6 { continue }
            darkYs.append(contentsOf: [Int](repeating: y, count: dark.count))
        }
        guard darkYs.count >= 20 else { return digit }

        let yMin = darkYs.min()!, yMax = darkYs.max()!
        guard yMax - yMin >= 8 else { return digit }
        let mid = Double(yMin + yMax) / 2.0
        let darkTop = darkYs.filter { Double($0) < mid }.count
        let darkBot = darkYs.count - darkTop
        return darkBot > darkTop ? 6 : 9
    }

    // MARK: - Helpers CGImage

    private static func makeTextRequest(
        _ handler: @escaping (VNRequest, Error?) -> Void
    ) -> VNRecognizeTextRequest {
        let req = VNRecognizeTextRequest(completionHandler: handler)
        req.recognitionLevel     = .accurate
        req.usesLanguageCorrection = false
        req.recognitionLanguages = ["en-US"]
        req.customWords          = ["1","2","3","4","5","6","7","8","9"]
        return req
    }

    private static func scaledCG(_ cgImage: CGImage, targetSize: Int) -> CGImage? {
        let mx    = max(cgImage.width, cgImage.height)
        let scale = CGFloat(targetSize) / CGFloat(mx)
        let ci    = CIImage(cgImage: cgImage)
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let ctx   = CIContext(options: [.useSoftwareRenderer: false])
        return ctx.createCGImage(ci, from: CGRect(x: 0, y: 0,
                                                   width: targetSize, height: targetSize))
    }

    private static func paddedCG(_ cgImage: CGImage, pad: Int) -> CGImage? {
        let w = cgImage.width, h = cgImage.height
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

    /// Crop bilinéaire de la cellule (row,col) depuis l'image originale non-rectifiée.
    private static func cropCellOriginal(
        _ cgImage: CGImage,
        obs: VNRectangleObservation,
        row: Int, col: Int
    ) -> CGImage? {
        let imgW = CGFloat(cgImage.width), imgH = CGFloat(cgImage.height)
        let tl = obs.topLeft, tr = obs.topRight
        let bl = obs.bottomLeft, br = obs.bottomRight
        let cx = (tl.x + tr.x + bl.x + br.x) / 4
        let cy = (tl.y + tr.y + bl.y + br.y) / 4
        let s  = cornerShrink

        func adj(_ p: CGPoint) -> CGPoint {
            CGPoint(x: p.x + (cx - p.x) * s, y: p.y + (cy - p.y) * s)
        }
        let tla = adj(tl), tra = adj(tr), bla = adj(bl), bra = adj(br)

        let cf  = 1.0 / 9.0 as CGFloat
        let u0  = CGFloat(col) * cf
        let u1  = CGFloat(col + 1) * cf
        let v0  = 1.0 - CGFloat(row + 1) * cf
        let v1  = 1.0 - CGFloat(row) * cf

        func interp(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
            let nx = (1-u)*(1-v)*bla.x + u*(1-v)*bra.x + (1-u)*v*tla.x + u*v*tra.x
            let ny = (1-u)*(1-v)*bla.y + u*(1-v)*bra.y + (1-u)*v*tla.y + u*v*tra.y
            return CGPoint(x: nx * imgW, y: (1.0 - ny) * imgH)
        }

        let pts = [interp(u0, v1), interp(u1, v1), interp(u1, v0), interp(u0, v0)]
        let xs = pts.map { $0.x }, ys = pts.map { $0.y }
        let x0 = max(0, Int(xs.min()!));  let x1 = min(Int(imgW), Int(xs.max()!) + 1)
        let y0 = max(0, Int(ys.min()!));  let y1 = min(Int(imgH), Int(ys.max()!) + 1)
        guard x1 > x0, y1 > y0 else { return nil }
        return cgImage.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
    }

    // MARK: - Reconnaissance OCR (passe 1 par bande + passe 2 par cellule)

    private static func recognizeWithVision(
        _ cgImage: CGImage,
        original: CGImage,
        observation obs: VNRectangleObservation,
        progress: @Sendable (String) -> Void = { _ in }
    ) -> Result<ScannedGrid, ScanError> {
        var digits     = [Int](repeating: 0, count: 81)
        var confidence = [Float](repeating: 0, count: 81)
        let ciCtx      = CIContext(options: [.useSoftwareRenderer: false])
        let cellW      = CGFloat(cgImage.width)  / 9
        let cellH      = CGFloat(cgImage.height) / 9

        // ── Passe 1 : par ligne ──────────────────────────────────────────
        let p1msg = "[SCAN] Passe 1 : per-row…"
        print(p1msg); progress(p1msg)
        for row in 0..<9 {
            let insetY = cellH * 0.13
            let y = CGFloat(row) * cellH + insetY
            let h = cellH - 2 * insetY
            guard let stripCG = cgImage.cropping(to: CGRect(x: 0, y: y,
                                                              width: CGFloat(cgImage.width),
                                                              height: h))
            else { continue }

            let binStrip = binarizeLocal(stripCG)
            let scale  = 200.0 / CGFloat(binStrip.height)
            let stripW = Int(CGFloat(binStrip.width) * scale)
            let scCI   = CIImage(cgImage: binStrip)
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            guard let strip = ciCtx.createCGImage(scCI,
                                                    from: CGRect(x: 0, y: 0,
                                                                 width: stripW, height: 200))
            else { continue }

            var rowFinds = [(col: Int, digit: Int, conf: Float)]()
            let req = makeTextRequest { req, _ in
                guard let obs2 = req.results as? [VNRecognizedTextObservation] else { return }
                for observation in obs2 {
                    for cand in observation.topCandidates(3) {
                        let s    = String(cand.string.filter { $0.isNumber })
                        let conf = cand.confidence
                        let bb   = observation.boundingBox
                        if s.count == 1, let n = Int(s), n >= 1, n <= 9 {
                            let col = min(8, max(0, Int(floor(bb.midX * 9))))
                            rowFinds.append((col, n, conf))
                            break
                        } else if s.count >= 2 {
                            // Vision a fusionné plusieurs chiffres adjacents : on répartit
                            for (i, ch) in s.enumerated() {
                                guard let n = Int(String(ch)), n >= 1, n <= 9 else { continue }
                                let frac   = (Double(i) + 0.5) / Double(s.count)
                                let xFrac  = bb.origin.x + bb.size.width * CGFloat(frac)
                                let col    = min(8, max(0, Int(xFrac * 9)))
                                rowFinds.append((col, n, conf))
                            }
                            break
                        }
                    }
                }
            }
            try? VNImageRequestHandler(cgImage: strip, options: [:]).perform([req])

            for f in rowFinds {
                var digit = f.digit
                if digit == 6 || digit == 9 {
                    let cx2 = Int(CGFloat(f.col) * cellW + cellW * inset)
                    let cy2 = Int(CGFloat(row)   * cellH + cellH * inset)
                    let cw2 = Int(cellW * (1 - 2 * inset))
                    let ch2 = Int(cellH * (1 - 2 * inset))
                    if let crop = cgImage.cropping(to: CGRect(x: cx2, y: cy2, width: cw2, height: ch2)) {
                        digit = check6or9(crop, digit: digit)
                    }
                }
                let idx = row * 9 + f.col
                if f.conf > confidence[idx] { digits[idx] = digit; confidence[idx] = f.conf }
            }
        }
        let r1 = "[SCAN]   → \(digits.filter { $0 > 0 }.count) chiffres"
        print(r1); progress(r1)

        // ── Passe 2 : par cellule (cases encore vides) ─────────────────
        let binCG = binarizeLocal(cgImage)  // binaire global pour les crops cellule
        let p2msg = "[SCAN] Passe 2 : per-cell…"
        print(p2msg); progress(p2msg)

        for row in 0..<9 {
            for col in 0..<9 {
                let idx = row * 9 + col
                guard digits[idx] == 0 else { continue }

                let x  = CGFloat(col) * cellW + cellW * inset
                let y  = CGFloat(row) * cellH + cellH * inset
                let cw = cellW * (1 - 2 * inset)
                let ch = cellH * (1 - 2 * inset)
                guard let cellCG  = cgImage.cropping(to: CGRect(x: x, y: y, width: cw, height: ch)),
                      let cellBin = binCG.cropping(to: CGRect(x: x, y: y, width: cw, height: ch))
                else { continue }

                func ocr(_ cg: CGImage) -> (Int, Float)? {
                    guard let up = scaledCG(cg, targetSize: 280) else { return nil }
                    var best: (Int, Float)?
                    let req = makeTextRequest { req, _ in
                        guard let obs2 = req.results as? [VNRecognizedTextObservation] else { return }
                        for observation in obs2 {
                            for cand in observation.topCandidates(3) {
                                let s = String(cand.string.filter { $0.isNumber })
                                guard s.count == 1, let n = Int(s), n >= 1, n <= 9 else { continue }
                                if best == nil || cand.confidence > best!.1 {
                                    best = (n, cand.confidence)
                                }
                                break
                            }
                        }
                    }
                    try? VNImageRequestHandler(cgImage: up, options: [:]).perform([req])
                    return best
                }

                var result: (Int, Float)?

                // 1. Binaire
                result = ocr(cellBin)

                // 2. Niveaux de gris
                if result == nil { result = ocr(cellCG) }

                // 3. Canevas blanc 3× (évite le rejet "glyphe trop grand")
                if result == nil,
                   let padded = paddedCG(cellBin, pad: max(Int(cw), Int(ch))),
                   let ps     = scaledCG(padded, targetSize: 280) {
                    result = ocr(ps)
                }

                // 4. Inset asymétrique (retire uniquement la bordure de bloc épaisse)
                if result == nil {
                    let boost = 0.10 as CGFloat
                    let li = inset + (col == 3 || col == 6 ? boost : 0)
                    let ri = inset + (col == 2 || col == 5 ? boost : 0)
                    let ti = inset + (row == 3 || row == 6 ? boost : 0)
                    let bi = inset + (row == 2 || row == 5 ? boost : 0)
                    let x2  = CGFloat(col) * cellW + cellW * li
                    let y2  = CGFloat(row) * cellH + cellH * ti
                    let cw2 = cellW * (1 - li - ri)
                    let ch2 = cellH * (1 - ti - bi)
                    if let c2b = binCG.cropping(to: CGRect(x: x2, y: y2, width: cw2, height: ch2)) {
                        result = ocr(c2b)
                    }
                    if result == nil,
                       let c2g = cgImage.cropping(to: CGRect(x: x2, y: y2, width: cw2, height: ch2)) {
                        result = ocr(c2g)
                    }
                }

                // 5. Contexte 3 colonnes (aide Vision à localiser la région texte)
                if result == nil {
                    let xCtx  = max(0, CGFloat(col - 1) * cellW)
                    let xCtx2 = min(CGFloat(cgImage.width), CGFloat(col + 2) * cellW)
                    let ctxW  = xCtx2 - xCtx
                    if let ctxGray = cgImage.cropping(to: CGRect(x: xCtx, y: y, width: ctxW, height: ch)) {
                        let ctxS  = 280.0 / CGFloat(max(ctxGray.width, ctxGray.height))
                        let ctxCI = CIImage(cgImage: ctxGray)
                            .transformed(by: CGAffineTransform(scaleX: ctxS, y: ctxS))
                        let ctxW2 = Int(CGFloat(ctxGray.width) * ctxS)
                        let ctxH2 = Int(CGFloat(ctxGray.height) * ctxS)
                        if let ctxSc = ciCtx.createCGImage(ctxCI,
                                                             from: CGRect(x: 0, y: 0,
                                                                          width: ctxW2, height: ctxH2)) {
                            var found: (Int, Float)?
                            let req = makeTextRequest { req, _ in
                                guard let obs2 = req.results as? [VNRecognizedTextObservation] else { return }
                                for observation in obs2 {
                                    for cand in observation.topCandidates(3) {
                                        let s = String(cand.string.filter { $0.isNumber })
                                        guard s.count == 1, let n = Int(s), n >= 1, n <= 9 else { continue }
                                        let bb      = observation.boundingBox
                                        let cxNorm  = bb.origin.x + bb.size.width / 2
                                        let xInGrid = xCtx + cxNorm * ctxW
                                        let realCol = min(8, max(0, Int(xInGrid / cellW)))
                                        if realCol == col { found = (n, cand.confidence) }
                                        break
                                    }
                                }
                            }
                            try? VNImageRequestHandler(cgImage: ctxSc, options: [:]).perform([req])
                            result = found
                        }
                    }
                }

                // 6. Crop direct sur l'image originale (sans rectification)
                if result == nil,
                   let origCell = cropCellOriginal(original, obs: obs, row: row, col: col),
                   let origSc   = scaledCG(origCell, targetSize: 280) {
                    result = ocr(origSc)
                }

                if let (d, c) = result {
                    digits[idx]     = check6or9(cellCG, digit: d)
                    confidence[idx] = c
                }
            }
        }
        let r2 = "[SCAN]   → \(digits.filter { $0 > 0 }.count) chiffres reconnus"
        print(r2); progress(r2)

        return .success(ScannedGrid(digits: digits, confidence: confidence))
    }
}
