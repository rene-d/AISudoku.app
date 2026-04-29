//
//  ContentView.swift
//  sudoku
//
//  Created by rene-d on 09/03/2026.
//

import SwiftUI
import UIKit
import PhotosUI
import AVFoundation

enum ActiveSheet: Identifiable {
    case camera
    case photoLibrary

    var id: String {
        switch self {
        case .camera: return "camera"
        case .photoLibrary: return "photoLibrary"
        }
    }
}

struct ContentView: View {
    // État de la grille (0 signifie vide)
    @State private var grid: [Int] = Array(repeating: 0, count: 81)

    // Chiffres "donnés" : scannés depuis une photo ou saisis par l'utilisateur avant résolution
    @State private var givenIndices: Set<Int> = []

    // Chiffres calculés par le solveur
    @State private var solvedIndices: Set<Int> = []

    // Le chiffre ou l'action actuellement sélectionné (1-9 pour les chiffres, 0 pour "Effacer")
    @State private var selectedInput: Int? = nil

    // États pour les alertes
    @State private var showImpossibleAlert = false
    @State private var errorMessage: String?
    @State private var isProcessing = false
    @State private var isSolving = false
    @State private var solveMessage: String? = nil

    @State private var showSavedGrids = false
    @State private var activeSheet: ActiveSheet?
    @State private var pendingImage: UIImage?
    @State private var showSourcePicker = false
    @State private var scanOutput: ScanOutput?
    @State private var scanMessage = ""

    let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 9)

    var body: some View {
        // ZStack racine : le spinner est ici, au-dessus de tout (sheets inclus).
        ZStack {
            mainContent
            if isProcessing {
                ScanningOverlayView(message: scanMessage)
            }
        }
    }

    // MARK: - Contenu principal

    private var mainContent: some View {
        ZStack {
            Image("BoatBackground")
                .resizable()
                .aspectRatio(contentMode: .fill)
                .opacity(0.15)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                HStack(spacing: 25) {
                    Spacer()

                    Button(action: { showSourcePicker = true }) {
                        Image(systemName: "camera.fill")
                            .font(.title2)
                            .foregroundColor(.blue)
                    }
                    .disabled(isProcessing)
                    .confirmationDialog("Choisir une source", isPresented: $showSourcePicker) {
                        Button("Appareil Photo") { openCamera() }
                        Button("Galerie Photos") { activeSheet = .photoLibrary }
                        Button("Annuler", role: .cancel) {}
                    }

                    Text("Sudoku")
                        .font(.largeTitle)
                        .fontWeight(.bold)

                    Button(action: resetGrid) {
                        Image(systemName: "arrow.counterclockwise.circle.fill")
                            .font(.title2)
                            .foregroundColor(.red)
                    }

                    Button(action: { showSavedGrids = true }) {
                        Image(systemName: "tray.full.fill")
                            .font(.title2)
                            .foregroundColor(.blue)
                    }

                    Spacer()
                }
                .padding(.top)

                ZStack {
                    LazyVGrid(columns: columns, spacing: 0) {
                        ForEach(0..<81, id: \.self) { index in
                            CellView(
                                value: grid[index],
                                kind: cellKind(at: index)
                            )
                            .onTapGesture { handleCellTap(at: index) }
                        }
                    }
                    .background(Color.white.opacity(0.8))
                    .border(Color.black, width: 1)

                    SudokuGridLines()
                }
                .aspectRatio(1, contentMode: .fit)

                Spacer()

                if let msg = solveMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .transition(.opacity)
                }

                NumericKeypad(
                    selectedInput: $selectedInput,
                    isSolving: isSolving,
                    onSolveTap: solveSudokuAction
                )
                .padding(.bottom, 30)
            }
        }
        .background(Color(UIColor.systemGroupedBackground))
        .sheet(isPresented: $showSavedGrids) {
            SavedGridsView(
                givenDigits: grid.enumerated().map { givenIndices.contains($0.offset) ? $0.element : 0 }
            ) { digits in
                grid = digits
                givenIndices = Set(digits.enumerated().compactMap { $1 != 0 ? $0 : nil })
                solvedIndices.removeAll()
                solveMessage = nil
            }
        }
        .sheet(item: $activeSheet, onDismiss: processPendingImage) { sheet in
            switch sheet {
            case .camera:
                ImagePicker(sourceType: .camera) { image in pendingImage = image }
                    .ignoresSafeArea()
            case .photoLibrary:
                PhotoLibraryPicker { image in pendingImage = image }
            }
        }
        .overlay {
            if let output = scanOutput {
                ScanReviewView(
                    scanOutput: output,
                    onCancel: { scanOutput = nil }
                ) { confirmedDigits in
                    grid = confirmedDigits
                    givenIndices = Set(confirmedDigits.enumerated().compactMap { $1 != 0 ? $0 : nil })
                    solvedIndices.removeAll()
                    scanOutput = nil
                    if givenIndices.isEmpty {
                        errorMessage = "Aucun chiffre n'a été reconnu dans la grille."
                    }
                }
                .background(Color(UIColor.systemBackground).ignoresSafeArea())
            }
        }
        .alert("Message", isPresented: Binding<Bool>(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(errorMessage ?? "")
        }
        .alert("Impossible", isPresented: $showImpossibleAlert) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Ce Sudoku ne peut pas être résolu avec les chiffres actuels.")
        }
    }

    private func cellKind(at index: Int) -> CellView.Kind {
        if solvedIndices.contains(index) { return .solved }
        if givenIndices.contains(index) { return .given }
        return .empty
    }

    private func resetGrid() {
        if !solvedIndices.isEmpty {
            for i in solvedIndices { grid[i] = 0 }
            solvedIndices.removeAll()
            solveMessage = nil
        } else {
            grid = Array(repeating: 0, count: 81)
            givenIndices.removeAll()
            selectedInput = nil
        }
    }

    private func handleCellTap(at index: Int) {
        guard let input = selectedInput else { return }

        if input == 0 {
            grid[index] = 0
            givenIndices.remove(index)
            solvedIndices.remove(index)
        } else {
            var tempBoard = grid
            tempBoard[index] = 0

            if SudokuSolver.isValid(tempBoard, index: index, num: input) {
                grid[index] = input
                givenIndices.insert(index)
                solvedIndices.remove(index)
            }
        }
    }

    private func solveSudokuAction() {
        selectedInput = nil
        let boardToSolve = grid
        guard SudokuSolver.isGridValid(boardToSolve) else {
            showImpossibleAlert = true
            return
        }
        let emptyBefore = Set(boardToSolve.enumerated().compactMap { $1 == 0 ? $0 : nil })
        isSolving = true
        solveMessage = nil
        Task {
            let start = Date()
            let result = await Task.detached(priority: .userInitiated) {
                var b = boardToSolve
                return SudokuSolver.solveChecked(&b)
            }.value
            let ms = Date().timeIntervalSince(start) * 1000
            isSolving = false
            switch result {
            case .noSolution:
                showImpossibleAlert = true
            case .unique(let board):
                grid = board
                solvedIndices = emptyBefore
                withAnimation { solveMessage = String(format: "Résolu en %.2f ms", ms) }
                Task {
                    try? await Task.sleep(for: .seconds(4))
                    withAnimation { solveMessage = nil }
                }
            case .multiple(let board):
                grid = board
                solvedIndices = emptyBefore
                withAnimation { solveMessage = String(format: "Résolu en %.2f ms · solution non unique", ms) }
                Task {
                    try? await Task.sleep(for: .seconds(6))
                    withAnimation { solveMessage = nil }
                }
            }
        }
    }

    private func openCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            errorMessage = "L'appareil photo n'est pas disponible."
            return
        }

        // Vérifie que la clé NSCameraUsageDescription est présente dans Info.plist
        guard Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil else {
            errorMessage = "L'accès à l'appareil photo n'est pas configuré. Ajoutez \"Privacy - Camera Usage Description\" dans les propriétés de la cible."
            return
        }

        Task {
            let status = AVCaptureDevice.authorizationStatus(for: .video)
            switch status {
            case .authorized:
                activeSheet = .camera
            case .notDetermined:
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                if granted {
                    activeSheet = .camera
                } else {
                    errorMessage = "L'accès à l'appareil photo a été refusé."
                }
            case .denied, .restricted:
                errorMessage = "L'accès à l'appareil photo est refusé. Activez-le dans Réglages > Confidentialité > Appareil photo."
            @unknown default:
                break
            }
        }
    }

    private func dbg(_ msg: String) {
        let ts = String(format: "%.1f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))
        print("[DEBUG] [\(ts)] \(msg)")
    }

    /// Appelé par onDismiss une fois le picker complètement fermé.
    private func processPendingImage() {
        dbg("onDismiss fired, pendingImage=\(pendingImage != nil)")
        guard let image = pendingImage else { return }
        pendingImage = nil
        processImage(image)
    }

    private func processImage(_ image: UIImage) {
        dbg("processImage: size=\(image.size) orient=\(image.imageOrientation.rawValue)")

        let maxDimension: CGFloat = 4096
        let needsResize = max(image.size.width, image.size.height) > maxDimension
        let needsOrientationFix = image.imageOrientation != .up
        dbg("needsResize=\(needsResize) needsOrientationFix=\(needsOrientationFix)")

        let cgImage: CGImage
        if needsResize || needsOrientationFix {
            let targetSize: CGSize
            if needsResize {
                let scale = maxDimension / max(image.size.width, image.size.height)
                targetSize = CGSize(width: round(image.size.width * scale),
                                    height: round(image.size.height * scale))
            } else {
                targetSize = image.size
            }
            dbg("Rendering to \(targetSize)...")
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
            let normalized = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }
            dbg("Render done")
            guard let cg = normalized.cgImage else {
                isProcessing = false
                errorMessage = "Impossible de traiter l'image."
                dbg("ERROR: cgImage nil after render")
                return
            }
            cgImage = cg
        } else {
            guard let cg = image.cgImage else {
                isProcessing = false
                errorMessage = "Impossible de traiter l'image."
                dbg("ERROR: cgImage nil")
                return
            }
            cgImage = cg
        }

        dbg("Starting scan task (cgImage \(cgImage.width)x\(cgImage.height))")
        isProcessing = true
        scanMessage = "[SCAN] Analyse en cours…"
        let scanner = SudokuScanner()
        Task { @MainActor in
            // Laisse SwiftUI rendre l'overlay avant de démarrer le scan.
            await Task.yield()
            dbg("Scan task running, calling scanner.scan...")
            let result = await scanner.scan(cgImage) { msg in
                scanMessage = msg
            }
            dbg("Scan returned: \(result)")
            isProcessing = false
            switch result {
            case .success(let output):
                dbg("Presenting scan review sheet")
                scanOutput = output
            case .failure(let error):
                switch error {
                case .noGridDetected:
                    errorMessage = "Impossible de trouver une grille sur la photo."
                case .rectificationFailed:
                    errorMessage = "Impossible de redresser la grille."
                case .visionFailed(let message):
                    errorMessage = "Erreur d'analyse : \(message)"
                }
            }
        }
        dbg("processImage returned (scan task launched)")
    }
}

struct CellView: View {
    enum Kind { case given, solved, empty }

    let value: Int
    let kind: Kind

    var body: some View {
        Text(value == 0 ? "" : "\(value)")
            .font(.system(.title, design: .rounded))
            .fontWeight(.bold)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .aspectRatio(1, contentMode: .fit)
            .background(Color.white.opacity(0.7))
            .foregroundColor(color)
            .border(Color.gray.opacity(0.3), width: 0.5)
    }

    private var color: Color {
        switch kind {
        case .given: return .black
        case .solved: return .blue
        case .empty: return .clear
        }
    }
}

struct SudokuGridLines: View {
    var body: some View {
        GeometryReader { geo in
            Path { path in
                let step = geo.size.width / 3
                for i in 1...2 {
                    path.move(to: CGPoint(x: step * CGFloat(i), y: 0))
                    path.addLine(to: CGPoint(x: step * CGFloat(i), y: geo.size.height))
                    path.move(to: CGPoint(x: 0, y: step * CGFloat(i)))
                    path.addLine(to: CGPoint(x: geo.size.width, y: step * CGFloat(i)))
                }
            }
            .stroke(Color.black, lineWidth: 3)
        }
        .allowsHitTesting(false)
    }
}

struct NumericKeypad: View {
    @Binding var selectedInput: Int?
    let isSolving: Bool
    let onSolveTap: () -> Void

    let buttons = [[1, 2, 3], [4, 5, 6], [7, 8, 9]]

    var body: some View {
        VStack(spacing: 12) {
            ForEach(buttons, id: \.self) { row in
                HStack(spacing: 12) {
                    ForEach(row, id: \.self) { number in
                        Button(action: {
                            selectedInput = (selectedInput == number) ? nil : number
                        }) {
                            Text("\(number)")
                                .font(.title)
                                .frame(width: 70, height: 60)
                                .background(selectedInput == number ? Color.blue : Color.white.opacity(0.9))
                                .foregroundColor(selectedInput == number ? .white : .primary)
                                .cornerRadius(10)
                                .shadow(radius: 1)
                        }
                    }
                }
            }

            HStack(spacing: 12) {
                Button(action: {
                    selectedInput = (selectedInput == 0) ? nil : 0
                }) {
                    Image(systemName: "delete.left")
                        .font(.title)
                        .frame(width: 70, height: 60)
                        .background(selectedInput == 0 ? Color.red : Color.gray.opacity(0.2))
                        .foregroundColor(selectedInput == 0 ? .white : .red)
                        .cornerRadius(10)
                        .shadow(radius: 1)
                }

                Button(action: onSolveTap) {
                    ZStack {
                        if isSolving {
                            ProgressView().tint(.white)
                        } else {
                            Text("Résoudre").font(.headline)
                        }
                    }
                    .frame(width: 152, height: 60)
                    .background(Color.blue)
                    .foregroundColor(.white)
                    .cornerRadius(10)
                    .shadow(radius: 1)
                }
                .disabled(isSolving)
            }
        }
    }
}

struct PhotoLibraryPicker: UIViewControllerRepresentable {
    var onImagePicked: (UIImage?) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    class Coordinator: NSObject, PHPickerViewControllerDelegate {
        var parent: PhotoLibraryPicker

        init(_ parent: PhotoLibraryPicker) {
            self.parent = parent
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            print("[DEBUG] didFinishPicking: \(results.count) result(s)")

            guard let provider = results.first?.itemProvider else {
                print("[DEBUG] No itemProvider, dismissing")
                parent.onImagePicked(nil)
                parent.dismiss()
                return
            }

            print("[DEBUG] canLoadObject(UIImage): \(provider.canLoadObject(ofClass: UIImage.self))")
            print("[DEBUG] registeredTypeIdentifiers: \(provider.registeredTypeIdentifiers)")

            guard provider.canLoadObject(ofClass: UIImage.self) else {
                print("[DEBUG] Cannot load UIImage, dismissing")
                parent.onImagePicked(nil)
                parent.dismiss()
                return
            }

            print("[DEBUG] Calling loadObject...")
            provider.loadObject(ofClass: UIImage.self) { object, error in
                print("[DEBUG] loadObject completed - image: \(object != nil), error: \(String(describing: error))")
                if let img = object as? UIImage {
                    print("[DEBUG] UIImage size: \(img.size), orientation: \(img.imageOrientation.rawValue)")
                }
                DispatchQueue.main.async {
                    print("[DEBUG] On main thread, calling onImagePicked + dismiss")
                    self.parent.onImagePicked(object as? UIImage)
                    self.parent.dismiss()
                    print("[DEBUG] onImagePicked + dismiss done")
                }
            }
            print("[DEBUG] loadObject call returned (async pending)")
        }
    }
}

struct ImagePicker: UIViewControllerRepresentable {
    var sourceType: UIImagePickerController.SourceType
    var didFinishPicking: (UIImage?) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.delegate = context.coordinator
        picker.sourceType = sourceType
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: ImagePicker

        init(_ parent: ImagePicker) {
            self.parent = parent
        }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey : Any]) {
            parent.didFinishPicking(info[.originalImage] as? UIImage)
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.didFinishPicking(nil)
            parent.dismiss()
        }
    }
}

// MARK: - Sablier animé

private struct HourglassView: View {
    @State private var topFilled = true
    @State private var angle: Double = 0

    var body: some View {
        Image(systemName: topFilled ? "hourglass.tophalf.filled" : "hourglass.bottomhalf.filled")
            .font(.system(size: 56, weight: .light))
            .foregroundStyle(.white)
            .rotationEffect(.degrees(angle))
            .task { await animate() }
    }

    private func animate() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(700))
            withAnimation(.easeInOut(duration: 0.55)) { angle += 180 }
            try? await Task.sleep(for: .milliseconds(350))
            topFilled.toggle()
        }
    }
}

private struct ScanningOverlayView: View {
    let message: String

    var body: some View {
        Color.black.opacity(0.45)
            .ignoresSafeArea()
            .overlay {
                VStack(spacing: 20) {
                    HourglassView()
                    Text(message.isEmpty ? "Analyse en cours…" : message)
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .animation(.easeInOut(duration: 0.2), value: message)
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 32)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
            }
    }
}

#Preview {
    ContentView()
}
