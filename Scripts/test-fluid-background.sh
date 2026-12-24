#!/bin/bash
# Host-only checks of production artwork shader, appearance and beat envelopes.
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HARNESS_ROOT="$(mktemp -d /tmp/coda-background-tests.XXXXXX)"
trap 'rm -rf "$HARNESS_ROOT"' EXIT
mkdir -p "$HARNESS_ROOT/Sources/HapticEngineCore" "$HARNESS_ROOT/Tests/HapticEngineCoreTests"
cat > "$HARNESS_ROOT/Package.swift" <<'PACKAGE'
// swift-tools-version: 6.1
import PackageDescription
let package = Package(name: "CodaBackgroundChecks", platforms: [.macOS(.v15)], targets: [
    .target(name: "HapticEngineCore", swiftSettings: [.swiftLanguageMode(.v5)]),
    .testTarget(name: "HapticEngineCoreTests", dependencies: ["HapticEngineCore"], swiftSettings: [.swiftLanguageMode(.v5)])
])
PACKAGE
for source in \
    Sources/HapticEngineCore/Core/PlatformCompatibility.swift \
    Sources/HapticEngineCore/Core/MainWindowVisibility.swift \
    Sources/HapticEngineCore/Core/Player/AudioSpectrum.swift \
    Sources/HapticEngineCore/DesignSystem/ArtworkPalette.swift \
    Sources/HapticEngineCore/Features/Player/NowPlayingFluidBackground.swift; do
    cp "$PROJECT_ROOT/$source" "$HARNESS_ROOT/Sources/HapticEngineCore/"
done
cp "$PROJECT_ROOT/Tests/HapticEngineCoreTests/FluidBackgroundTests.swift" "$HARNESS_ROOT/Tests/HapticEngineCoreTests/"
python3 - "$PROJECT_ROOT" "$HARNESS_ROOT" <<'PY_DISPLAY'
import pathlib,sys
root,harness=map(pathlib.Path,sys.argv[1:])
source=(root/'Sources/HapticEngineCore/DesignSystem/Theme.swift').read_text()
enum=source[source.index('enum AppDisplayMotion {'):source.index('/// Design tokens')]
(harness/'Sources/HapticEngineCore/DisplayMotion.swift').write_text('import Foundation\nimport SwiftUI\nimport QuartzCore\n'+enum)
PY_DISPLAY
swift test --jobs 2 --package-path "$HARNESS_ROOT"
