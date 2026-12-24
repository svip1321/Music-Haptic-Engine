#!/bin/bash
# Host-only tests of the actual typography/timing sources, independent of
# unrelated application test targets. Never invokes iOS automation.
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HARNESS_ROOT="$(mktemp -d /tmp/coda-lyrics-tests.XXXXXX)"
trap 'rm -rf "$HARNESS_ROOT"' EXIT
mkdir -p "$HARNESS_ROOT/Sources/HapticEngineCore" "$HARNESS_ROOT/Tests/HapticEngineCoreTests"
cat > "$HARNESS_ROOT/Package.swift" <<'PACKAGE'
// swift-tools-version: 6.1
import PackageDescription
let package = Package(name: "CodaLyricsChecks", platforms: [.macOS(.v15)], targets: [
    .target(name: "HapticEngineCore", swiftSettings: [.swiftLanguageMode(.v5)]),
    .testTarget(name: "HapticEngineCoreTests", dependencies: ["HapticEngineCore"], swiftSettings: [.swiftLanguageMode(.v5)])
])
PACKAGE
for source in \
    Sources/HapticEngineCore/Core/PlatformCompatibility.swift \
    Sources/HapticEngineCore/DesignSystem/RubyText.swift \
    Sources/HapticEngineCore/Features/Player/KaraokeGlyphRenderer.swift \
    Sources/HapticEngineCore/Core/Player/Lyrics/LyricModels.swift \
    Sources/HapticEngineCore/Core/Player/Lyrics/LyricHighlightProjection.swift \
    Sources/HapticEngineCore/Core/Player/Lyrics/LyricTranslationPhrasing.swift \
    Sources/HapticEngineCore/Core/Player/Lyrics/LyricVocalDurationEstimator.swift \
    Sources/HapticEngineCore/Core/Models/RomajiTranscriber.swift \
    Sources/HapticEngineCore/Core/Models/Furigana/ReadingOverrides.swift \
    Sources/HapticEngineCore/Core/Models/Furigana/Kana.swift \
    Sources/HapticEngineCore/Core/Player/Lyrics/LyricTimingTextAttribute.swift \
    Sources/HapticEngineCore/Core/Player/Lyrics/TimedLyricTextBuilder.swift \
    Sources/HapticEngineCore/Core/Player/Lyrics/LyricWordSegmenter.swift \
    Sources/HapticEngineCore/Core/Player/Lyrics/LyricLongToneEmphasis.swift \
    Sources/HapticEngineCore/Core/Player/Lyrics/LyricHighlightRevealProgress.swift; do
    cp "$PROJECT_ROOT/$source" "$HARNESS_ROOT/Sources/HapticEngineCore/"
done
# Use the production model declarations without the API/parser dependencies.
python3 - "$PROJECT_ROOT" "$HARNESS_ROOT" <<'PY'
import pathlib, sys
root, harness = map(pathlib.Path, sys.argv[1:])
models = (root / 'Sources/HapticEngineCore/Core/Models/LyricsParser.swift').read_text().split('struct ParsedLyrics:')[0]
ruby = (root / 'Sources/HapticEngineCore/Core/Models/Furigana/RubyAligner.swift').read_text().split('/// Splits a word')[0]
(harness / 'Sources/HapticEngineCore/Models.swift').write_text(models + '\n' + ruby)
PY
cp "$PROJECT_ROOT/Tests/HapticEngineCoreTests/KaraokeGlyphVisualStateTests.swift" "$HARNESS_ROOT/Tests/HapticEngineCoreTests/"
cp "$PROJECT_ROOT/Tests/HapticEngineCoreTests/KaraokeGlyphRendererTests.swift" "$HARNESS_ROOT/Tests/HapticEngineCoreTests/"
swift test --jobs 2 --package-path "$HARNESS_ROOT"
