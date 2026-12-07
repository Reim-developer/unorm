#!/usr/bin/env python3
"""Fetch the pinned Unicode data files into data/.

The vendored files under data/ are the build inputs. This script
records their provenance and updates the pinned Unicode version:
it downloads the UCD, UCA, and IDNA files for UNICODE_VERSION
from unicode.org and rewrites data/SHA256SUMS.

Usage: python3 scripts/fetch_ucd.py
"""

import hashlib
import io
import sys
import urllib.request
import zipfile
from pathlib import Path

UNICODE_VERSION = "16.0.0"
UCD_BASE = f"https://www.unicode.org/Public/{UNICODE_VERSION}/ucd"
UCA_BASE = f"https://www.unicode.org/Public/UCA/{UNICODE_VERSION}"
IDNA_BASE = f"https://www.unicode.org/Public/idna/{UNICODE_VERSION}"

# (remote URL, local path relative to data/)
FILES = [
    (f"{UCD_BASE}/UnicodeData.txt", "ucd/UnicodeData.txt"),
    (f"{UCD_BASE}/CompositionExclusions.txt", "ucd/CompositionExclusions.txt"),
    (f"{UCD_BASE}/DerivedNormalizationProps.txt", "ucd/DerivedNormalizationProps.txt"),
    (f"{UCD_BASE}/CaseFolding.txt", "ucd/CaseFolding.txt"),
    (f"{UCD_BASE}/SpecialCasing.txt", "ucd/SpecialCasing.txt"),
    (f"{UCD_BASE}/DerivedCoreProperties.txt", "ucd/DerivedCoreProperties.txt"),
    (f"{UCD_BASE}/LineBreak.txt", "ucd/LineBreak.txt"),
    (f"{UCD_BASE}/EastAsianWidth.txt", "ucd/EastAsianWidth.txt"),
    (f"{UCD_BASE}/auxiliary/WordBreakProperty.txt", "ucd/WordBreakProperty.txt"),
    (f"{UCD_BASE}/auxiliary/SentenceBreakProperty.txt", "ucd/SentenceBreakProperty.txt"),
    (f"{UCD_BASE}/emoji/emoji-data.txt", "ucd/emoji-data.txt"),
    (f"{UCD_BASE}/extracted/DerivedJoiningType.txt", "ucd/DerivedJoiningType.txt"),
    (f"{UCD_BASE}/Scripts.txt", "ucd/Scripts.txt"),
    (f"{UCD_BASE}/extracted/DerivedBidiClass.txt", "ucd/DerivedBidiClass.txt"),
    (f"{UCD_BASE}/PropList.txt", "ucd/PropList.txt"),
    (f"{UCA_BASE}/allkeys.txt", "ucd/allkeys.txt"),
    (f"{IDNA_BASE}/IdnaMappingTable.txt", "ucd/IdnaMappingTable.txt"),
    (f"{UCD_BASE}/NormalizationTest.txt", "conformance/NormalizationTest.txt"),
    (f"{UCD_BASE}/auxiliary/WordBreakTest.txt", "conformance/WordBreakTest.txt"),
    (f"{UCD_BASE}/auxiliary/SentenceBreakTest.txt", "conformance/SentenceBreakTest.txt"),
    (f"{UCD_BASE}/auxiliary/LineBreakTest.txt", "conformance/LineBreakTest.txt"),
    (f"{IDNA_BASE}/IdnaTestV2.txt", "conformance/IdnaTestV2.txt"),
]

# The UCA conformance tests ship as a zip archive; the members below
# are extracted into data/conformance/.
COLLATION_TEST_ZIP = f"{UCA_BASE}/CollationTest.zip"
COLLATION_TEST_MEMBERS = [
    "CollationTest/CollationTest_NON_IGNORABLE.txt",
    "CollationTest/CollationTest_SHIFTED.txt",
]


def fetch(url: str, dest: Path) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    with urllib.request.urlopen(url) as response:
        dest.write_bytes(response.read())


def fetch_collation_test(data: Path) -> list[str]:
    with urllib.request.urlopen(COLLATION_TEST_ZIP) as response:
        archive = zipfile.ZipFile(io.BytesIO(response.read()))
    checksums = []
    for member in COLLATION_TEST_MEMBERS:
        dest = data / "conformance" / Path(member).name
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(archive.read(member))
        digest = hashlib.sha256(dest.read_bytes()).hexdigest()
        checksums.append(f"{digest}  data/conformance/{dest.name}")
    return checksums


def main() -> int:
    root = Path(__file__).resolve().parent.parent
    data = root / "data"
    checksums = []
    for url, local in FILES:
        dest = data / local
        fetch(url, dest)
        digest = hashlib.sha256(dest.read_bytes()).hexdigest()
        checksums.append(f"{digest}  data/{local}")
    checksums.extend(fetch_collation_test(data))
    (data / "SHA256SUMS").write_text("\n".join(sorted(checksums)) + "\n")
    print(f"Fetched Unicode {UNICODE_VERSION} data files.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
