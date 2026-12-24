#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -f "$tmp/main.swift" "$tmp/check"; rmdir "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
func check(_ text: String, sameAs reference: String) {
    let actual = MusicJapanesePronunciation.units(text)
    let expected = MusicJapanesePronunciation.units(reference)
    precondition(actual?.map(\.text).joined() == text, "Changed lyric text: \(text)")
    precondition(actual?.flatMap(\.phones) == expected?.flatMap(\.phones), "Wrong phones: \(text)")
}
check("「空」", sameAs: "空")
check("〝きみ〞", sameAs: "きみ")
check("空（そら）へ", sameAs: "空へ")
check("空(ソラ)へ", sameAs: "空へ")
check("光（ひかり）", sameAs: "光")
check("空 （そら）へ", sameAs: "そらそらへ")
check("空（うみ）へ", sameAs: "そらうみへ")
check("空（そら（うみ））へ", sameAs: "そらそらうみへ")
check("きみ（きみ）", sameAs: "きみきみ")
print("9 Japanese alignment fixtures passed")
SWIFT
swiftc Sources/HapticEngineCore/Core/Models/Furigana/*.swift \
    Sources/HapticEngineCore/Core/Player/MusicJapanesePronunciation.swift "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"
