import Foundation

// MARK: - DLX node (file-private, single-threaded use only)

private final class DLXNode: @unchecked Sendable {
    nonisolated(unsafe) var L: DLXNode!
    nonisolated(unsafe) var R: DLXNode!
    nonisolated(unsafe) var U: DLXNode!
    nonisolated(unsafe) var D: DLXNode!
    nonisolated(unsafe) var C: DLXNode!
    nonisolated(unsafe) var size = 0   // column header: # candidate rows currently linked
    nonisolated(unsafe) var tag  = -1  // data node: r*81 + c*9 + (d-1),  d∈1..9

    nonisolated init() {}
}

// MARK: -

struct SudokuSolver {

    // MARK: Validation (unchanged)

    nonisolated static func isValid(_ board: [Int], index: Int, num: Int) -> Bool {
        let row = index / 9
        let col = index % 9
        for i in 0..<9 { if board[row * 9 + i] == num { return false } }
        for i in 0..<9 { if board[i * 9 + col] == num { return false } }
        let startRow = (row / 3) * 3
        let startCol = (col / 3) * 3
        for i in 0..<3 {
            for j in 0..<3 {
                if board[(startRow + i) * 9 + (startCol + j)] == num { return false }
            }
        }
        return true
    }

    nonisolated static func isGridValid(_ board: [Int]) -> Bool {
        guard board.count == 81 else { return false }
        for i in 0..<81 {
            let val = board[i]
            guard val >= 0 && val <= 9 else { return false }
            if val != 0 {
                var temp = board
                temp[i] = 0
                if !isValid(temp, index: i, num: val) { return false }
            }
        }
        return true
    }

    // MARK: Public entry points

    enum SolveResult: Sendable {
        case noSolution
        case unique([Int])
        case multiple([Int])   // first solution returned, but puzzle has several
    }

    nonisolated static func solve(_ board: inout [Int]) -> Bool {
        switch dlxSolve(board) {
        case .noSolution:              return false
        case .unique(let r),
             .multiple(let r):        board = r; return true
        }
    }

    nonisolated static func solveChecked(_ board: inout [Int]) -> SolveResult {
        dlxSolve(board)
    }

    // MARK: - Dancing Links (Knuth's Algorithm X)
    //
    // Exact-cover encoding — 324 constraint columns:
    //   [  0.. 80] cell (r,c) filled            index = r*9 + c
    //   [ 81..161] digit d in row r             index = 81  + r*9 + (d-1)
    //   [162..242] digit d in col c             index = 162 + c*9 + (d-1)
    //   [243..323] digit d in box b             index = 243 + b*9 + (d-1), b=(r/3)*3+(c/3)
    // 729 candidate rows: one per (r, c, d) triple, each with exactly 4 ones.

    nonisolated private static func dlxSolve(_ puzzle: [Int]) -> SolveResult {

        // ── Build column-header list ───────────────────────────────────────────
        let root = DLXNode()
        root.L = root; root.R = root; root.U = root; root.D = root; root.C = root

        var headers = [DLXNode]()
        var prev: DLXNode = root
        for _ in 0..<324 {
            let h = DLXNode()
            h.U = h; h.D = h; h.C = h
            h.L = prev; prev.R = h
            h.R = root; root.L = h
            headers.append(h)
            prev = h
        }

        // ── Build 729 candidate rows ───────────────────────────────────────────
        // clueNode[cellIdx] = the cell-constraint node for the given digit
        var clueNodes = [Int: DLXNode]()

        for r in 0..<9 {
            for c in 0..<9 {
                let b = (r / 3) * 3 + (c / 3)
                let given = puzzle[r * 9 + c]
                for d in 0..<9 {
                    let tag    = r * 81 + c * 9 + d
                    let colIdx = [r*9+c, 81+r*9+d, 162+c*9+d, 243+b*9+d]
                    var first: DLXNode? = nil
                    var prevNode: DLXNode? = nil
                    for ci in colIdx {
                        let h    = headers[ci]
                        let node = DLXNode()
                        node.tag = tag; node.C = h
                        // Append to bottom of column
                        node.U = h.U; node.D = h
                        h.U.D = node; h.U = node
                        h.size += 1
                        // Link into row (circular doubly-linked)
                        if let p = prevNode, let f = first {
                            node.L = p; p.R = node
                            node.R = f; f.L = node
                        } else {
                            node.L = node; node.R = node
                            first = node
                        }
                        prevNode = node
                    }
                    if given == d + 1, let f = first {
                        clueNodes[r * 9 + c] = f   // cell-constraint node for this clue
                    }
                }
            }
        }

        // ── Pre-select given clues (cover all 4 columns of each clue row) ──────
        for r in 0..<9 {
            for c in 0..<9 {
                guard puzzle[r * 9 + c] > 0, let node = clueNodes[r * 9 + c] else { continue }
                cover(node.C)
                var j: DLXNode = node.R
                while j !== node { cover(j.C); j = j.R }
            }
        }

        // ── Algorithm X search (collect up to 2 solutions) ───────────────────
        var chosen    = [DLXNode]()
        var solutions = [[Int]]()

        func search() {
            guard solutions.count < 2 else { return }

            if root.R === root {
                var board = puzzle
                for node in chosen {
                    let t = node.tag
                    board[(t / 81) * 9 + (t % 81) / 9] = (t % 9) + 1
                }
                solutions.append(board)
                return
            }

            // MRV heuristic: choose column with fewest candidates
            var col: DLXNode = root.R
            var h:   DLXNode = root.R
            while h !== root {
                if h.size < col.size { col = h }
                h = h.R
            }
            guard col.size > 0 else { return }   // dead end

            cover(col)
            var row: DLXNode = col.D
            while row !== col {
                guard solutions.count < 2 else { break }
                chosen.append(row)
                var j: DLXNode = row.R
                while j !== row { cover(j.C); j = j.R }

                search()

                chosen.removeLast()
                j = row.L
                while j !== row { uncover(j.C); j = j.L }
                row = row.D
            }
            uncover(col)
        }

        search()

        switch solutions.count {
        case 0:  return .noSolution
        case 1:  return .unique(solutions[0])
        default: return .multiple(solutions[0])
        }
    }

    // MARK: Cover / Uncover

    nonisolated private static func cover(_ c: DLXNode) {
        c.R.L = c.L; c.L.R = c.R
        var i: DLXNode = c.D
        while i !== c {
            var j: DLXNode = i.R
            while j !== i {
                j.D.U = j.U; j.U.D = j.D
                j.C.size -= 1
                j = j.R
            }
            i = i.D
        }
    }

    nonisolated private static func uncover(_ c: DLXNode) {
        var i: DLXNode = c.U
        while i !== c {
            var j: DLXNode = i.L
            while j !== i {
                j.C.size += 1
                j.D.U = j; j.U.D = j
                j = j.L
            }
            i = i.U
        }
        c.R.L = c; c.L.R = c
    }
}
