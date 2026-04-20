import SwiftUI

struct ScanReviewView: View {
    let scanOutput: ScanOutput
    let onCancel: () -> Void
    let onConfirm: ([Int]) -> Void

    @State private var editedDigits: [Int]
    @State private var selectedCell: Int? = nil

    init(scanOutput: ScanOutput, onCancel: @escaping () -> Void, onConfirm: @escaping ([Int]) -> Void) {
        self.scanOutput = scanOutput
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        _editedDigits = State(initialValue: scanOutput.grid.digits)
    }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 9)

    var body: some View {
        VStack(spacing: 12) {
            Text("Vérifier la grille")
                .font(.title2.bold())
                .padding(.top)

            rectifiedThumbnail

            ZStack {
                LazyVGrid(columns: columns, spacing: 0) {
                    ForEach(0..<81, id: \.self) { index in
                        ReviewCell(
                            value: editedDigits[index],
                            confidence: scanOutput.grid.confidence[index],
                            isSelected: selectedCell == index
                        )
                        .onTapGesture {
                            selectedCell = (selectedCell == index) ? nil : index
                        }
                    }
                }
                .border(Color.black, width: 1)

                SudokuGridLines()
            }
            .aspectRatio(1, contentMode: .fit)
            .padding(.horizontal, 24)

            correctionKeypad

            legend

            HStack(spacing: 20) {
                Button("Annuler") { onCancel() }
                    .buttonStyle(.bordered)

                Button("Valider") {
                    onConfirm(editedDigits)
                    onCancel()
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.bottom, 20)
        }
        .padding(.horizontal)
    }

    // MARK: - Sous-vues

    @ViewBuilder
    private var rectifiedThumbnail: some View {
        if let cgImage = scanOutput.rectifiedImage {
            Image(decorative: cgImage, scale: 1.0, orientation: .up)
                .resizable()
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 250)
                .cornerRadius(8)
                .shadow(radius: 3)
        }
    }

    @ViewBuilder
    private var correctionKeypad: some View {
        if let cell = selectedCell {
            HStack(spacing: 6) {
                ForEach(1...9, id: \.self) { n in
                    Button("\(n)") {
                        editedDigits[cell] = n
                        selectedCell = nil
                    }
                    .font(.headline)
                    .frame(width: 34, height: 34)
                    .background(Color.blue)
                    .foregroundColor(.white)
                    .cornerRadius(6)
                }
                Button {
                    editedDigits[cell] = 0
                    selectedCell = nil
                } label: {
                    Image(systemName: "delete.left")
                        .font(.headline)
                        .frame(width: 34, height: 34)
                        .background(Color.red.opacity(0.8))
                        .foregroundColor(.white)
                        .cornerRadius(6)
                }
            }
        } else {
            Text("Touchez une case pour la corriger")
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(height: 34)
        }
    }

    private var legend: some View {
        HStack(spacing: 12) {
            LegendDot(color: .green.opacity(0.15), label: "Haute conf.")
            LegendDot(color: .orange.opacity(0.2), label: "Moyenne")
            LegendDot(color: .red.opacity(0.2), label: "Incertaine")
        }
        .font(.caption2)
        .foregroundColor(.secondary)
    }
}

// MARK: - Cellule de révision

struct ReviewCell: View {
    let value: Int
    let confidence: Float
    let isSelected: Bool

    var body: some View {
        Text(value == 0 ? "" : "\(value)")
            .font(.system(.caption, design: .rounded))
            .fontWeight(.bold)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .aspectRatio(1, contentMode: .fit)
            .background(background)
            .foregroundColor(.black)
            .overlay(
                Rectangle()
                    .stroke(isSelected ? Color.blue : Color.gray.opacity(0.3),
                            lineWidth: isSelected ? 2 : 0.5)
            )
    }

    private var background: Color {
        if isSelected { return .blue.opacity(0.12) }
        if value == 0 { return .white.opacity(0.7) }
        if confidence > 0.75 { return .green.opacity(0.1) }
        if confidence > 0.45 { return .orange.opacity(0.12) }
        return .red.opacity(0.12)
    }
}

// MARK: - Légende

private struct LegendDot: View {
    let color: Color
    let label: String

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 10, height: 10)
            Text(label)
        }
    }
}
