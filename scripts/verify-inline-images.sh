#!/bin/zsh
# A throwaway local sandbox protects both production files and the Preview app.
set -eu
cd "$(dirname "$0")/.."
mkdir -p build
executable="$(mktemp -d "$PWD/build/editor-smoke.XXXXXXXX")"
trap 'rm -f "$executable/editor-check"; rmdir "$executable"' EXIT
swiftc -swift-version 5 -D DAYLINE_LOCAL -module-name LifeOSImageSmoke -parse-as-library \
    Sources/DaylineCore/*.swift App/InlineImages.swift App/InlinePictures.swift \
    App/RichTextEditor.swift Design/*.swift scripts/InlineImagesSmoke.swift \
    -o "$executable/editor-check"
"$executable/editor-check"
