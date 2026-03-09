# Sudoku Bali

An iOS app that scans, solves, and manages Sudoku puzzles.

## Features

### Scan
Point the camera at any printed Sudoku grid (or pick a photo from the library). The app:
1. Detects the grid rectangle with Vision's `VNDetectRectanglesRequest`
2. Corrects the perspective with Core Image's `CIFilter.perspectiveCorrection()`
3. Rectifies the image to a 900 × 900 square
4. Binarizes each row strip and each cell independently using `CIColorThresholdOtsu` (local Otsu threshold), which handles uneven lighting across the photo
5. Runs `VNRecognizeTextRequest` in two passes — first per row, then per individual cell for any cell still empty — to maximise recognition accuracy

After scanning, a review screen shows the detected digits colour-coded by confidence (green / orange / red). Any misread cell can be corrected by tapping it before confirming.

### Solve
The solver uses **Dancing Links (DLX)**, Knuth's Algorithm X applied to the exact-cover formulation of Sudoku:
- **324 constraint columns**: one cell filled, digit in row, digit in column, digit in 3 × 3 box
- **729 candidate rows**: one per (row, column, digit) triple
- **MRV heuristic**: always covers the column with fewest remaining candidates first
- Given clues are pre-selected upfront, eliminating all conflicting candidates before the search begins

Solving runs off the main thread (`Task.detached`) and typically completes in under 1 ms. The elapsed time is shown after solving.

The solver searches for up to two solutions. If more than one exists the result is labelled **"solution non unique"**.

The reset button has two stages: first tap removes only the solved digits (restoring the puzzle state), second tap clears the grid entirely.

### Save & Export
A dedicated screen (tray icon in the toolbar) lets you:
- **Save** the current puzzle (given digits only, not the solution) with an automatic timestamp
- **Load** any saved puzzle by tapping it
- **Delete** saved puzzles with a swipe
- **Export** the current puzzle to the clipboard as a 9 × 9 grid drawn with Unicode box-drawing characters:

```
┌───────┬───────┬───────┐
│ 5 3 . │ . 7 . │ . . . │
│ 6 . . │ 1 9 5 │ . . . │
│ . 9 8 │ . . . │ . 6 . │
├───────┼───────┼───────┤
│ 8 . . │ . 6 . │ . . 3 │
│ 4 . . │ 8 . 3 │ . . 1 │
│ 7 . . │ . 2 . │ . . 6 │
├───────┼───────┼───────┤
│ . 6 . │ . . . │ 2 8 . │
│ . . . │ 4 1 9 │ . . 5 │
│ . . . │ . 8 . │ . 7 9 │
└───────┴───────┴───────┘
```

Saved grids are persisted in `UserDefaults` as JSON.

## Architecture

| File | Role |
|---|---|
| `ContentView.swift` | Main grid UI, manual input, camera/photo picker, solve action |
| `ScanReviewView.swift` | Post-scan review — digit correction before confirming |
| `SudokuScanner.swift` | Vision + Core Image pipeline (detection, rectification, OCR) |
| `SudokuSolver.swift` | DLX solver, grid validation, uniqueness check |
| `SavedGridsView.swift` | Save / load / export screen, `UserDefaults` persistence |

## Requirements

- iOS 26.2+
- Xcode 26+

## Tests

The test suite uses Swift Testing (`@Test`, `@Suite`).

**`SudokuSolverTests`** — unit tests for the solver:
- Solves a known easy grid and verifies the result
- Rejects boards with duplicate digits in a row, column, or box
- Handles the empty board and malformed inputs

**`SudokuScannerTests`** — baseline harness for the OCR pipeline:
- Reads fixture pairs (`<name>.jpg` + `<name>.txt`) from `sudokuTests/Fixtures/`
- Runs the full scan pipeline and reports per-fixture accuracy (correct cells / 81)
- Verifies that the rectified image is exactly 900 × 900 px
- Dumps rectified images to `/tmp/sudoku_rectified/` for visual inspection

To add a fixture, drop a `.jpg` photo and a `.txt` file with the 81 expected digits (`.` or `0` for empty) into `sudokuTests/Fixtures/`.

