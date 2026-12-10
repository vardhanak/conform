#!/bin/zsh
# Builds Conform and runs it against sample files in a temporary folder.
set -euo pipefail
cd "${0:A:h}/.."
swift build -c release
CF="$PWD/.build/release/conform"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
cp "$(ls /System/Library/Desktop\ Pictures/*.heic | head -1)" "$T/photo.heic"
printf '# Title\n\nSome **bold** text.\n\n| A | B |\n|---|--:|\n| x | 1 |\n\n![Picture](photo.jpg)\n' > "$T/notes.md"

within() {
  local size=$(stat -f%z "$1")
  (( size <= $2 )) || { echo "FAIL: $1 is $size bytes, limit $2"; exit 1 }
  echo "ok    $(basename "$1") ($size bytes)"
}
exists() { test -s "$1" || { echo "FAIL: $1 missing"; exit 1 }; echo "ok    $(basename "$1")"; }

"$CF" convert "$T/photo.heic" --to jpeg --max 300KB;  within "$T/photo.jpg" 300000
"$CF" reduce "$T/photo.heic" --max 100KB;             within "$T/photo (under 100 KB).heic" 100000
"$CF" convert "$T/photo.jpg" --to pdf;                exists "$T/photo.pdf"
"$CF" reduce "$T/photo.pdf" --max 80KB;               within "$T/photo (under 80 KB).pdf" 80000
"$CF" convert "$T/notes.md" --to pdf;                 exists "$T/notes.pdf"
"$CF" convert "$T/notes.md" --to docx;                exists "$T/notes.docx"
"$CF" convert "$T/notes.docx" --to pdf --out "$T/out"; exists "$T/out/notes.pdf"
"$CF" convert "$T/notes.pdf" --to png;                exists "$T/notes.png"

# Converting onto an existing file must not overwrite it silently.
if "$CF" convert "$T/notes.md" --to pdf 2>/dev/null; then echo "FAIL: overwrote notes.pdf"; exit 1; fi
echo "ok    existing file protected"
"$CF" convert "$T/notes.md" --to pdf --keep-both;     exists "$T/notes 2.pdf"
# Same-format conversion is skipped rather than overwriting the original.
"$CF" convert "$T/photo.jpg" --to jpeg | grep -q "Already a JPEG image" && echo "ok    same format skipped"
echo "All tests passed."
