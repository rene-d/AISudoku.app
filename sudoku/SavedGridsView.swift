import SwiftUI
import UIKit

// MARK: - Model

struct SavedGrid: Codable, Identifiable {
    let id: UUID
    let date: Date
    let digits: [Int]   // 81 given digits, 0 = empty

    init(digits: [Int]) {
        id = UUID()
        date = Date()
        self.digits = digits
    }

    var digitCount: Int { digits.filter { $0 > 0 }.count }

    var displayName: String {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.locale = Locale(identifier: "fr_FR")
        return f.string(from: date)
    }

    // 9×9 grid with Unicode box-drawing characters
    // digit for given cells, '.' for empty/solved
    var exportText: String {
        let bar = String(repeating: "─", count: 7)
        let top = "┌\(bar)┬\(bar)┬\(bar)┐"
        let mid = "├\(bar)┼\(bar)┼\(bar)┤"
        let bot = "└\(bar)┴\(bar)┴\(bar)┘"

        var lines = [top]
        for row in 0..<9 {
            if row > 0 && row % 3 == 0 { lines.append(mid) }
            var line = "│"
            for box in 0..<3 {
                for col in (box * 3)..<(box * 3 + 3) {
                    let v = digits[row * 9 + col]
                    line += " \(v > 0 ? "\(v)" : ".")"
                }
                line += " │"
            }
            lines.append(line)
        }
        lines.append(bot)
        return lines.joined(separator: "\n")
    }
}

// MARK: - Persistence

enum GridStore {
    private static let key = "savedGrids_v1"

    static func load() -> [SavedGrid] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let grids = try? JSONDecoder().decode([SavedGrid].self, from: data)
        else { return [] }
        return grids
    }

    static func save(_ grids: [SavedGrid]) {
        if let data = try? JSONEncoder().encode(grids) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

// MARK: - View

struct SavedGridsView: View {
    let givenDigits: [Int]          // current given-only grid passed in from ContentView
    let onLoad: ([Int]) -> Void     // called when user taps a saved grid

    @Environment(\.dismiss) private var dismiss
    @State private var grids: [SavedGrid] = GridStore.load()
    @State private var copied = false

    private var isEmpty: Bool { givenDigits.allSatisfy { $0 == 0 } }

    var body: some View {
        NavigationStack {
            List {
                if grids.isEmpty {
                    Text("Aucune grille enregistrée")
                        .foregroundStyle(.secondary)
                        .italic()
                }
                ForEach(grids) { grid in
                    Button {
                        onLoad(grid.digits)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(grid.displayName)
                            Text("\(grid.digitCount) chiffres donnés")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
                }
                .onDelete { offsets in
                    grids.remove(atOffsets: offsets)
                    GridStore.save(grids)
                }
            }
            .navigationTitle("Grilles sauvegardées")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Fermer") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    EditButton()
                }
            }

            // ── Bottom action buttons ──────────────────────────────────────────
            VStack(spacing: 10) {
                Divider()

                Button {
                    let grid = SavedGrid(digits: givenDigits)
                    grids.insert(grid, at: 0)
                    GridStore.save(grids)
                } label: {
                    Label("Enregistrer la grille", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isEmpty)

                Button {
                    UIPasteboard.general.string = SavedGrid(digits: givenDigits).exportText
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        copied = false
                    }
                } label: {
                    Label(
                        copied ? "Copié !" : "Exporter la grille",
                        systemImage: copied ? "checkmark.circle" : "doc.on.doc"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isEmpty)
            }
            .padding([.horizontal, .bottom])
        }
    }
}
