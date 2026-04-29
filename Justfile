build:
  xcodebuild build  -project sudoku.xcodeproj  -scheme sudoku  -configuration Debug  -destination 'generic/platform=iOS'  -derivedDataPath ./build

scan-debug:
  swiftc -O scan_debug.swift -o scan_debug_bin

deploy:
  xcrun devicectl device install app --device "iPhone-de-Rene.coredevice.local" ./build/Build/Products/Debug-iphoneos/sudoku.app/

# list the devices
devices:
  xcrun devicectl list devices