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

# Error handling: damaged, empty and non-UTF-8 inputs give clear messages, never system errors.
head -c 3000 /dev/urandom > "$T/damaged.pdf"; : > "$T/empty.jpg"; mkdir "$T/nothing"
printf '# Caf\xe9\n' > "$T/latin1.md"
msg=$("$CF" convert "$T/damaged.pdf" --to png 2>&1 || true)
[[ "$msg" == *"could not be opened"* && "$msg" != *Error* && "$msg" != *CoreGraphics* ]] || { echo "FAIL: damaged PDF: $msg"; exit 1 }
echo "ok    damaged PDF reported"
msg=$("$CF" convert "$T/empty.jpg" --to png 2>&1 || true)
[[ "$msg" == *"The file is empty."* ]] || { echo "FAIL: empty file: $msg"; exit 1 }
echo "ok    empty file reported"
msg=$("$CF" convert "$T/nothing" --to pdf 2>&1 || true)
[[ "$msg" == *"No supported files were found."* ]] || { echo "FAIL: empty folder: $msg"; exit 1 }
echo "ok    empty folder reported"
"$CF" convert "$T/latin1.md" --to html;               exists "$T/latin1.html"
grep -q "Café" "$T/latin1.html" && echo "ok    Latin-1 Markdown decoded"

# Spreadsheets: CSV → Excel → CSV keeps text that only looks numeric.
printf 'Name,Postal code,Card,Amount\r\n"Doe, Jane",00123,4111111111111111,1234.5\r\n' > "$T/table.csv"
"$CF" convert "$T/table.csv" --to xlsx;                exists "$T/table.xlsx"
"$CF" convert "$T/table.xlsx" --to csv --out "$T/back"; exists "$T/back/table.csv"
grep -q '"Doe, Jane",00123,4111111111111111,1234.5' "$T/back/table.csv" && echo "ok    CSV round trip preserved values"

# Size ranges: a small photo is enlarged into the range, never padded.
sips -Z 120 -s format jpeg "$T/photo.jpg" --out "$T/thumb.jpg" >/dev/null
"$CF" reduce "$T/thumb.jpg" --max 20KB-50KB
size=$(stat -f%z "$T/thumb (20 KB – 50 KB).jpg")
(( size >= 20000 && size <= 50000 )) || { echo "FAIL: range result is $size bytes"; exit 1 }
echo "ok    enlarged into 20–50 KB ($size bytes)"
echo "All tests passed."
