import Testing
@testable import sudoku

@Suite("SudokuSolver")
struct SudokuSolverTests {

    @Test func solvesEasyGrid() {
        var board: [Int] = [
            5,3,0, 0,7,0, 0,0,0,
            6,0,0, 1,9,5, 0,0,0,
            0,9,8, 0,0,0, 0,6,0,

            8,0,0, 0,6,0, 0,0,3,
            4,0,0, 8,0,3, 0,0,1,
            7,0,0, 0,2,0, 0,0,6,

            0,6,0, 0,0,0, 2,8,0,
            0,0,0, 4,1,9, 0,0,5,
            0,0,0, 0,8,0, 0,7,9
        ]
        #expect(SudokuSolver.solve(&board))
        #expect(SudokuSolver.isGridValid(board))
        #expect(!board.contains(0))
    }

    @Test func rejectsDuplicateInRow() {
        var board = Array(repeating: 0, count: 81)
        board[0] = 5
        board[1] = 5
        #expect(!SudokuSolver.isGridValid(board))
    }

    @Test func rejectsDuplicateInColumn() {
        var board = Array(repeating: 0, count: 81)
        board[0] = 5
        board[9] = 5
        #expect(!SudokuSolver.isGridValid(board))
    }

    @Test func rejectsDuplicateInBox() {
        var board = Array(repeating: 0, count: 81)
        board[0] = 5
        board[10] = 5
        #expect(!SudokuSolver.isGridValid(board))
    }

    @Test func emptyGridIsSolvable() {
        var board = Array(repeating: 0, count: 81)
        #expect(SudokuSolver.solve(&board))
        #expect(SudokuSolver.isGridValid(board))
    }

    @Test func rejectsMalformedBoard() {
        #expect(!SudokuSolver.isGridValid(Array(repeating: 0, count: 80)))
        var tooLarge = Array(repeating: 0, count: 81)
        tooLarge[0] = 10
        #expect(!SudokuSolver.isGridValid(tooLarge))
    }
}
