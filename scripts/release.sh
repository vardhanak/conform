#!/bin/zsh
# Usage: scripts/release.sh <version>
# Run after the tag v<version> has been pushed. Updates Formula/conform.rb with the release
# tarball URL and its SHA-256 checksum, then publishes the same formula to the Homebrew tap
# (github.com/vardhanak/homebrew-conform), which `brew install vardhanak/conform/conform` reads.
set -euo pipefail
version=${1:?Usage: scripts/release.sh <version>}
cd "${0:A:h}/.."
url="https://github.com/vardhanak/conform/archive/refs/tags/v$version.tar.gz"
sha=$(curl -fsSL "$url" | shasum -a 256 | cut -d' ' -f1)
sed -i '' -e "s|^  url \".*\"|  url \"$url\"|" -e "s|^  sha256 \".*\"|  sha256 \"$sha\"|" Formula/conform.rb
echo "Formula/conform.rb updated for v$version ($sha)"

tap=$(mktemp -d)
trap 'rm -rf "$tap"' EXIT
git clone -q https://github.com/vardhanak/homebrew-conform.git "$tap"
cp Formula/conform.rb "$tap/Formula/conform.rb"
if git -C "$tap" diff --quiet; then
  echo "Tap already up to date."
else
  git -C "$tap" commit -qam "Conform $version"
  git -C "$tap" push -q origin main
  echo "Published v$version to vardhanak/homebrew-conform"
fi
