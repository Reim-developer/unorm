#!/bin/sh
# Fetch the pinned UCD files into data/ and record checksums.
# The vendored files are the build inputs; this script exists
# for provenance and for updating the pinned Unicode version.
set -eu

UNICODE_VERSION=16.0.0
BASE="https://www.unicode.org/Public/${UNICODE_VERSION}/ucd"
ROOT="$(dirname "$0")/.."

cd "$ROOT"
mkdir -p data/ucd data/conformance

for f in UnicodeData.txt CompositionExclusions.txt \
         DerivedNormalizationProps.txt CaseFolding.txt; do
    curl -fsSL -o "data/ucd/$f" "$BASE/$f"
done
for f in WordBreakProperty.txt SentenceBreakProperty.txt; do
    curl -fsSL -o "data/ucd/$f" "$BASE/auxiliary/$f"
done
curl -fsSL -o data/ucd/emoji-data.txt "$BASE/emoji/emoji-data.txt"

curl -fsSL -o data/conformance/NormalizationTest.txt "$BASE/NormalizationTest.txt"
curl -fsSL -o data/conformance/WordBreakTest.txt "$BASE/auxiliary/WordBreakTest.txt"
curl -fsSL -o data/conformance/SentenceBreakTest.txt "$BASE/auxiliary/SentenceBreakTest.txt"

sha256sum data/ucd/*.txt data/conformance/*.txt > data/SHA256SUMS
echo "Fetched Unicode ${UNICODE_VERSION} UCD files."
