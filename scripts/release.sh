#!/bin/zsh
# Usage: scripts/release.sh <version>
# Run after the tag v<version> has been pushed. Updates Formula/conform.rb with the
# release tarball URL and its SHA-256 checksum.
set -euo pipefail
version=${1:?Usage: scripts/release.sh <version>}
cd "${0:A:h}/.."
url="https://github.com/vardhanak/conform/archive/refs/tags/v$version.tar.gz"
sha=$(curl -fsSL "$url" | shasum -a 256 | cut -d' ' -f1)
sed -i '' -e "s|^  url \".*\"|  url \"$url\"|" -e "s|^  sha256 \".*\"|  sha256 \"$sha\"|" Formula/conform.rb
echo "Formula/conform.rb updated for v$version ($sha)"
