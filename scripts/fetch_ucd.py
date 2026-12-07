#!/usr/bin/env python3
"""Fetch the pinned Unicode Character Database files into data/.

The vendored files under data/ are the build inputs. This script
records their provenance and updates the pinned Unicode version:
it downloads the UCD and conformance files for UNICODE_VERSION
from unicode.org and rewrites data/SHA256SUMS.

Usage: python3 scripts/fetch_ucd.py
"""

import hashlib
import sys
import urllib.request
from pathlib import Path

UNICODE_VERSION = "16.0.0"
BASE = f"https://www.unicode.org/Public/{UNICODE_VERSION}/ucd"

# (remote path relative to BASE, local path relative to data/)
FILES = [
    ("UnicodeData.txt", "ucd/UnicodeData.txt"),
    ("CompositionExclusions.txt", "ucd/CompositionExclusions.txt"),
    ("DerivedNormalizationProps.txt", "ucd/DerivedNormalizationProps.txt"),
    ("CaseFolding.txt", "ucd/CaseFolding.txt"),
    ("SpecialCasing.txt", "ucd/SpecialCasing.txt"),
    ("DerivedCoreProperties.txt", "ucd/DerivedCoreProperties.txt"),
    ("LineBreak.txt", "ucd/LineBreak.txt"),
    ("EastAsianWidth.txt", "ucd/EastAsianWidth.txt"),
    ("auxiliary/WordBreakProperty.txt", "ucd/WordBreakProperty.txt"),
    ("auxiliary/SentenceBreakProperty.txt", "ucd/SentenceBreakProperty.txt"),
    ("emoji/emoji-data.txt", "ucd/emoji-data.txt"),
    ("NormalizationTest.txt", "conformance/NormalizationTest.txt"),
    ("auxiliary/WordBreakTest.txt", "conformance/WordBreakTest.txt"),
    ("auxiliary/SentenceBreakTest.txt", "conformance/SentenceBreakTest.txt"),
    ("auxiliary/LineBreakTest.txt", "conformance/LineBreakTest.txt"),
]


def fetch(url: str, dest: Path) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    with urllib.request.urlopen(url) as response:
        dest.write_bytes(response.read())


def main() -> int:
    root = Path(__file__).resolve().parent.parent
    data = root / "data"
    checksums = []
    for remote, local in FILES:
        dest = data / local
        fetch(f"{BASE}/{remote}", dest)
        digest = hashlib.sha256(dest.read_bytes()).hexdigest()
        checksums.append(f"{digest}  data/{local}")
    (data / "SHA256SUMS").write_text("\n".join(sorted(checksums)) + "\n")
    print(f"Fetched Unicode {UNICODE_VERSION} UCD files.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
