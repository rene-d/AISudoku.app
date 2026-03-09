import Testing
import Foundation
import UIKit
@testable import sudoku

/// Baseline harness : lit chaque paire (fixture.jpg, fixture.txt) du dossier `Fixtures/`
/// bundlé avec la cible de tests, lance le scanner, et imprime un tableau de réussite
/// par cellule. Sert de référence avant/après chaque étape d'amélioration.
@Suite("SudokuScanner baseline")
struct SudokuScannerTests {

    struct Fixture {
        let name: String
        let image: CGImage
        let expected: [Int]
    }

    @Test func baselineReport() async {
        let fixtures = Self.loadFixtures()
        guard !fixtures.isEmpty else {
            Issue.record("""
                Aucune fixture trouvée.
                Ajoutez des paires <nom>.jpg / <nom>.txt dans sudokuTests/Fixtures/
                (voir README_TESTS.md à la racine du projet).
                """)
            return
        }

        let scanner = SudokuScanner()
        var totalCells = 0
        var totalCorrect = 0

        print("")
        print("=== SudokuScanner baseline ===")
        for fixture in fixtures {
            let start = Date()
            let result = await scanner.scan(fixture.image)
            let elapsedMs = Int(-start.timeIntervalSinceNow * 1000)
            switch result {
            case .failure(let err):
                print("[\(fixture.name)] ÉCHEC scan: \(err)  (\(elapsedMs)ms)")
            case .success(let output):
                let scanned = output.grid
                let correct = zip(scanned.digits, fixture.expected).reduce(0) { $0 + ($1.0 == $1.1 ? 1 : 0) }
                let pct = Int(Double(correct) / 81.0 * 100)
                print("[\(fixture.name)] \(correct)/81 (\(pct)%)  \(elapsedMs)ms")
                totalCells += 81
                totalCorrect += correct
            }
        }
        if totalCells > 0 {
            let totalPct = Int(Double(totalCorrect) / Double(totalCells) * 100)
            print("TOTAL: \(totalCorrect)/\(totalCells) (\(totalPct)%)")
        }
        print("================================")
    }

    @Test func rectifyProducesSquareImage() async {
        let fixtures = Self.loadFixtures()
        guard !fixtures.isEmpty else { return }
        let scanner = SudokuScanner()
        for fixture in fixtures {
            guard let rectified = await scanner.rectify(fixture.image) else {
                print("[\(fixture.name)] rectify = nil (pas de grille détectée)")
                continue
            }
            #expect(rectified.width == Int(SudokuScanner.rectifiedSize))
            #expect(rectified.height == Int(SudokuScanner.rectifiedSize))
            print("[\(fixture.name)] rectified: \(rectified.width)×\(rectified.height)")
        }
    }

    /// Sauve l'image rectifiée de chaque fixture dans /tmp/ pour inspection visuelle.
    /// Utile pour valider l'étape 3 à l'œil avant de regarder les scores OCR.
    @Test func dumpRectifiedImagesToTmp() async {
        let fixtures = Self.loadFixtures()
        guard !fixtures.isEmpty else { return }
        let scanner = SudokuScanner()
        let outDir = URL(fileURLWithPath: "/tmp/sudoku_rectified")
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        for fixture in fixtures {
            guard let rectified = await scanner.rectify(fixture.image) else { continue }
            let ui = UIImage(cgImage: rectified)
            guard let data = ui.jpegData(compressionQuality: 0.9) else { continue }
            let url = outDir.appendingPathComponent("\(fixture.name)_rectified.jpg")
            try? data.write(to: url)
            print("→ \(url.path)")
        }
    }

    // MARK: - Fixtures loader

    static func loadFixtures() -> [Fixture] {
        let bundle = Bundle(for: BundleLocator.self)
        guard let urls = bundle.urls(forResourcesWithExtension: "jpg", subdirectory: "Fixtures") else {
            return []
        }
        var result: [Fixture] = []
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = url.deletingPathExtension().lastPathComponent
            guard let image = UIImage(contentsOfFile: url.path)?.cgImage else { continue }
            guard let txtURL = bundle.url(forResource: name, withExtension: "txt", subdirectory: "Fixtures"),
                  let text = try? String(contentsOf: txtURL, encoding: .utf8) else { continue }
            let expected = parseExpected(text)
            guard expected.count == 81 else { continue }
            result.append(Fixture(name: name, image: image, expected: expected))
        }
        return result
    }

    static func parseExpected(_ text: String) -> [Int] {
        text.compactMap { c -> Int? in
            if c == "." || c == "0" { return 0 }
            if let d = c.wholeNumberValue, d >= 1, d <= 9 { return d }
            return nil
        }
    }
}

private final class BundleLocator {}
