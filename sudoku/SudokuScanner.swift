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

// CGImage est immutable ; @unchecked Sendable est sans risque ici.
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

    nonisolated init() {}

    nonisolated func scan(_ cgImage: CGImage) async -> Result<ScanOutput, ScanError> {
        Self.performScan(cgImage)
    }

    /// Exposé pour les tests : renvoie l'image redressée 900×900 si la grille est détectée.
    nonisolated func rectify(_ cgImage: CGImage) async -> CGImage? {
        guard let obs = Self.detectGrid(in: cgImage) else { return nil }
        return Self.rectifyGrid(cgImage, observation: obs)
    }

    // MARK: - Pipeline

    nonisolated private static func performScan(_ cgImage: CGImage) -> Result<ScanOutput, ScanError> {
        print("[SCAN] performScan start (\(cgImage.width)x\(cgImage.height))")
        guard let observation = detectGrid(in: cgImage) else {
            print("[SCAN] No grid detected")
            return .failure(.noGridDetected)
        }
        print("[SCAN] Grid found: \(observation.boundingBox)")
        guard let rectified = rectifyGrid(cgImage, observation: observation) else {
            return .failure(.rectificationFailed)
        }
        print("[SCAN] Rectified \(rectified.width)x\(rectified.height)")
        // Pas de binarisation globale : appliquée localement par bande et par cellule
        let gridResult = recognizeWithVision(rectified)
        print("[SCAN] recognizeNumbers done")
        switch gridResult {
        case .failure(let err):
            return .failure(err)
        case .success(let grid):
            return .success(ScanOutput(grid: grid, rectifiedImage: rectified))
        }
    }

    // MARK: - Détection de la grille

    nonisolated private static func detectGrid(in cgImage: CGImage) -> VNRectangleObservation? {
        var best: VNRectangleObservation?
        let request = VNDetectRectanglesRequest { request, _ in
            guard let observations = request.results as? [VNRectangleObservation] else { return }
            best = observations.max {
                $0.boundingBox.width * $0.boundingBox.height
                < $1.boundingBox.width * $1.boundingBox.height
            }
        }
        request.minimumAspectRatio = 0.85
        request.maximumAspectRatio = 1.15
        request.minimumSize = 0.25
        request.minimumConfidence = 0.6
        request.quadratureTolerance = 20
        request.maximumObservations = 5

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])
        return best
    }

    // MARK: - Rectification perspective

    nonisolated private static func rectifyGrid(
        _ cgImage: CGImage,
        observation: VNRectangleObservation
    ) -> CGImage? {
        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)

        let tl = CGPoint(x: observation.topLeft.x * w,     y: observation.topLeft.y * h)
        let tr = CGPoint(x: observation.topRight.x * w,    y: observation.topRight.y * h)
        let bl = CGPoint(x: observation.bottomLeft.x * w,  y: observation.bottomLeft.y * h)
        let br = CGPoint(x: observation.bottomRight.x * w, y: observation.bottomRight.y * h)

        let ciImage = CIImage(cgImage: cgImage)
        let filter = CIFilter.perspectiveCorrection()
        filter.inputImage = ciImage
        filter.topLeft = tl
        filter.topRight = tr
        filter.bottomLeft = bl
        filter.bottomRight = br

        guard let corrected = filter.outputImage else { return nil }

        let normalized = corrected.transformed(
            by: CGAffineTransform(translationX: -corrected.extent.minX,
                                  y: -corrected.extent.minY)
        )
        let extent = normalized.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scaled = normalized.transformed(
            by: CGAffineTransform(scaleX: rectifiedSize / extent.width,
                                  y: rectifiedSize / extent.height)
        )

        let context = CIContext(options: [.useSoftwareRenderer: false])
        return context.createCGImage(scaled, from: CGRect(x: 0, y: 0,
                                                          width: rectifiedSize,
                                                          height: rectifiedSize))
    }

    // MARK: - Binarisation locale (Otsu par région)

    /// Normalisation par le fond local puis Otsu — gère l'éclairage non uniforme.
    /// Pipeline : grayscale → grand blur (fond) → gray/blur → Otsu.
    nonisolated private static func binarizeLocal(_ cgImage: CGImage) -> CGImage {
        let ci = CIImage(cgImage: cgImage)
        let context = CIContext(options: [.useSoftwareRenderer: false])
        let extent = ci.extent

        // 1. Niveaux de gris
        let gray = CIFilter.colorControls()
        gray.inputImage = ci
        gray.saturation = 0.0
        guard let grayOut = gray.outputImage else { return cgImage }

        // 2. Grand blur → fond local (rayon = ½ petite dim, max 80 px)
        // clampedToExtent() évite que le blur échantillonne du noir hors de l'image
        // (critique pour les bandes étroites où radius ≈ hauteur/2).
        let radius = CGFloat(min(max(min(extent.width, extent.height) / 2, 15), 80))
        guard let blur = CIFilter(name: "CIGaussianBlur") else { return cgImage }
        blur.setValue(grayOut.clampedToExtent(), forKey: kCIInputImageKey)
        blur.setValue(radius,  forKey: kCIInputRadiusKey)
        guard let bgRaw = blur.outputImage else { return cgImage }
        let bg = bgRaw.cropped(to: extent)

        // 3. gray / bg → CIDivideBlendMode = min(background/source, 1)
        //    fond ≈ 1.0, chiffres ≈ 0.x — indépendant des variations d'éclairage
        guard let divF = CIFilter(name: "CIDivideBlendMode") else { return cgImage }
        divF.setValue(bg,      forKey: kCIInputImageKey)
        divF.setValue(grayOut, forKey: "inputBackgroundImage")
        guard let normalized = divF.outputImage else { return cgImage }

        // 4. Otsu sur l'image normalisée ; fallback seuil fixe 0.85
        if let otsu = CIFilter(name: "CIColorThresholdOtsu") {
            otsu.setValue(normalized, forKey: kCIInputImageKey)
            if let out = otsu.outputImage,
               let result = context.createCGImage(out, from: extent) { return result }
        }
        if let thresh = CIFilter(name: "CIColorThreshold") {
            thresh.setValue(normalized,  forKey: kCIInputImageKey)
            thresh.setValue(Float(0.85), forKey: "inputThreshold")
            if let out = thresh.outputImage,
               let result = context.createCGImage(out, from: extent) { return result }
        }
        return cgImage
    }

    // MARK: - Vision text recognition : per-row + per-cell

    nonisolated private static func recognizeWithVision(_ cgImage: CGImage) -> Result<ScannedGrid, ScanError> {
        var digits = Array(repeating: 0, count: 81)
        var confidence = Array(repeating: Float(0), count: 81)
        let ciCtx = CIContext(options: [.useSoftwareRenderer: false])
        let cellW = CGFloat(cgImage.width) / 9
        let cellH = CGFloat(cgImage.height) / 9

        // Passe 1 : une requête Vision par ligne.
        // Binarisation Otsu LOCALE sur la bande → seuil optimal par zone.
        for row in 0..<9 {
            let insetY = cellH * 0.13
            let y = CGFloat(row) * cellH + insetY
            let h = cellH - 2 * insetY
            guard let stripCG = cgImage.cropping(to: CGRect(x: 0, y: y,
                                                             width: CGFloat(cgImage.width),
                                                             height: h)) else { continue }

            let binarizedStrip = binarizeLocal(stripCG)
            let scale  = 200.0 / CGFloat(binarizedStrip.height)
            let stripW = Int(CGFloat(binarizedStrip.width) * scale)
            let scaled = CIImage(cgImage: binarizedStrip)
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            guard let strip = ciCtx.createCGImage(scaled,
                                                   from: CGRect(x: 0, y: 0,
                                                                width: stripW, height: 200))
            else { continue }

            var rowFinds: [(col: Int, digit: Int, conf: Float)] = []
            let req = VNRecognizeTextRequest { req, _ in
                guard let obs = req.results as? [VNRecognizedTextObservation] else { return }
                for observation in obs {
                    for candidate in observation.topCandidates(3) {
                        let s = String(candidate.string.filter { $0.isNumber })
                        guard s.count == 1, let n = Int(s), n >= 1, n <= 9 else { continue }
                        let col = min(8, max(0, Int(floor(observation.boundingBox.midX * 9))))
                        rowFinds.append((col, n, candidate.confidence))
                        break
                    }
                }
            }
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = false
            req.recognitionLanguages = ["en-US"]
            req.customWords = ["1","2","3","4","5","6","7","8","9"]
            try? VNImageRequestHandler(cgImage: strip, options: [:]).perform([req])

            for f in rowFinds {
                let idx = row * 9 + f.col
                if f.conf > confidence[idx] { digits[idx] = f.digit; confidence[idx] = f.conf }
            }
        }
        print("[SCAN] After per-row: \(digits.filter { $0 > 0 }.count) digits")

        // Passe 2 : per-cell pour les cellules encore vides.
        // Binarisation Otsu LOCALE par cellule → seuil optimal indépendant.
        let inset = 0.12 as CGFloat
        for row in 0..<9 {
            for col in 0..<9 {
                let idx = row * 9 + col
                guard digits[idx] == 0 else { continue }
                let x = CGFloat(col) * cellW + cellW * inset
                let y = CGFloat(row) * cellH + cellH * inset
                let w = cellW * (1 - 2 * inset)
                let h = cellH * (1 - 2 * inset)
                guard let cellCG = cgImage.cropping(to: CGRect(x: x, y: y, width: w, height: h))
                else { continue }

                let binarizedCell = binarizeLocal(cellCG)
                let scale = 280.0 / CGFloat(max(binarizedCell.width, binarizedCell.height))
                let scaledCI = CIImage(cgImage: binarizedCell)
                    .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                guard let upscaled = ciCtx.createCGImage(scaledCI,
                                                          from: CGRect(x: 0, y: 0,
                                                                       width: 280, height: 280))
                else { continue }

                var cellResult: (Int, Float)?
                let req = VNRecognizeTextRequest { req, _ in
                    guard let obs = req.results as? [VNRecognizedTextObservation] else { return }
                    for observation in obs {
                        for candidate in observation.topCandidates(3) {
                            let s = String(candidate.string.filter { $0.isNumber })
                            guard s.count == 1, let n = Int(s), n >= 1, n <= 9 else { continue }
                            if candidate.confidence > (cellResult?.1 ?? 0) {
                                cellResult = (n, candidate.confidence)
                            }
                            break
                        }
                    }
                }
                req.recognitionLevel = .accurate
                req.usesLanguageCorrection = false
                req.recognitionLanguages = ["en-US"]
                req.customWords = ["1","2","3","4","5","6","7","8","9"]
                try? VNImageRequestHandler(cgImage: upscaled, options: [:]).perform([req])
                if let (d, c) = cellResult { digits[idx] = d; confidence[idx] = c }
            }
        }
        print("[SCAN] After per-cell: \(digits.filter { $0 > 0 }.count) digits")

        return .success(ScannedGrid(digits: digits, confidence: confidence))
    }
}
