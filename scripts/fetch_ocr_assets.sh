#!/bin/bash
# Download the pinned upstream archives for the local web OCR engine.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ "${1:-}" != --licenses-only ] && { [ -e assets/tesseract ] || [ -L assets/tesseract ]; }; then
  echo 'assets/tesseract already exists; refusing to overwrite it.' >&2
  exit 1
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/trimatrix-ocr.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/vendor" "$work/out"
fetch() {
  local name="$1" url="$2"
  mkdir -p "$work/vendor/$name"
  curl --fail --location --silent --show-error --connect-timeout 15 --max-time 180 \
    "$url" -o "$work/$name.tgz"
  tar -xzf "$work/$name.tgz" -C "$work/vendor/$name"
}
fetch js https://registry.npmjs.org/tesseract.js/-/tesseract.js-6.0.1.tgz
copy_dist_licenses() {
  local target="$1" license
  for license in "$work/vendor/js/package/dist/"*.LICENSE.txt; do
    if [ -f "$license" ]; then cp "$license" "$target/"; fi
  done
  test -s "$target/worker.min.js.LICENSE.txt"
  test -s "$target/tesseract.min.js.LICENSE.txt"
}
if [ "${1:-}" = --licenses-only ]; then
  test -d assets/tesseract
  (cd assets/tesseract && shasum -c SHA256SUMS)
  copy_dist_licenses assets/tesseract
  (cd assets/tesseract && find . -maxdepth 1 -type f ! -name SHA256SUMS -print | sort | xargs shasum -a 256 > "$work/SHA256SUMS")
  cp "$work/SHA256SUMS" assets/tesseract/
  echo 'PASS: OCR distribution licenses saved'
  exit 0
fi
copy_dist_licenses "$work/out"
fetch core https://registry.npmjs.org/tesseract.js-core/-/tesseract.js-core-6.0.0.tgz
cp "$work/vendor/js/package/dist/tesseract.min.js" "$work/out/"
cp "$work/vendor/js/package/dist/worker.min.js" "$work/out/"
# Both LSTM variants let the worker select SIMD or plain WASM. The legacy
# core is not needed for OEM 1 (LSTM-only) recognition.
for variant in tesseract-core-lstm tesseract-core-simd-lstm; do
  cp "$work/vendor/core/package/$variant.wasm.js" "$work/out/"
  if [ -f "$work/vendor/core/package/$variant.wasm" ]; then
    cp "$work/vendor/core/package/$variant.wasm" "$work/out/"
  fi
done
for lang in eng deu rus; do
  fetch "$lang" "https://registry.npmjs.org/@tesseract.js-data/$lang/-/$lang-1.0.0.tgz"
  cp "$work/vendor/$lang/package/4.0.0_best_int/$lang.traineddata.gz" "$work/out/"
  gzip -t "$work/out/$lang.traineddata.gz"
done
# Keep upstream package metadata and licenses with the vendored distribution.
for name in js core eng deu rus; do
  cp "$work/vendor/$name/package/package.json" "$work/out/$name-package.json"
  for license in "$work/vendor/$name/package"/[Ll][Ii][Cc][Ee][Nn][Ss][Ee]*; do
    if [ -f "$license" ]; then
      cp "$license" "$work/out/$name-$(basename "$license")"
    fi
  done
done
for file in "$work/out/"*; do test -s "$file"; done
mv "$work/out" assets/tesseract
(cd assets/tesseract && shasum -a 256 ./* > "$work/SHA256SUMS")
cp "$work/SHA256SUMS" assets/tesseract/
echo 'PASS: local OCR assets downloaded to assets/tesseract'
ls -lh assets/tesseract
