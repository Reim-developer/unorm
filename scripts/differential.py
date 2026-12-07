#!/usr/bin/env python3
"""Generate the differential test corpus for unorm.

Oracle: Python's unicodedata (Unicode 15.0.0). The corpus is
restricted to code points assigned in Unicode 15.0.0, for which
canonical/compatibility decomposition mappings and case folding
mappings are stable across Unicode versions (Unicode stability
policy), so expected values remain valid for the pinned Unicode
16.0.0 tables.

Output format, one case per line, fields separated by ';':
  input ; nfc ; nfd ; nfkc ; nfkd ; casefold ; upper ; lower ; title_cp
Each field is a space-separated list of hex code points.
upper and lower are whole-string mappings (lower includes the
Final_Sigma context rule). title_cp is the concatenation of
per-code-point titlecase mappings, the oracle for the
per-code-point titlecase API; whole-string titlecase has no
direct Python oracle because str.title() splits words at
apostrophes, unlike the Unicode word definition used by
unorm, so string titlecase is covered by unit tests and
idempotence instead.

Regenerate: python3 scripts/differential.py > tests/data/differential.txt
"""

import random
import unicodedata

SEED = 20261207
CASES = 20000


def assigned(cp: int) -> bool:
    # Exclude unassigned (Cn) and surrogates (Cs): surrogates
    # have no UTF-8 encoding.
    return unicodedata.category(chr(cp)) not in ("Cn", "Cs")


def build_pools():
    combining = []
    starters = []
    compat = []
    hangul = []
    foldable = []
    cased = []
    greek = []
    for cp in range(0x110000):
        if not assigned(cp):
            continue
        ch = chr(cp)
        if unicodedata.combining(ch):
            combining.append(cp)
        elif 0x1100 <= cp <= 0x11FF or 0xAC00 <= cp <= 0xD7A3:
            hangul.append(cp)
        else:
            starters.append(cp)
        decomp = unicodedata.decomposition(ch)
        if decomp.startswith("<"):
            compat.append(cp)
        if ch.casefold() != ch:
            foldable.append(cp)
        if ch.lower() != ch or ch.upper() != ch or ch.title() != ch:
            cased.append(cp)
        if 0x0370 <= cp <= 0x03FF or cp in (0x0027, 0x2019, 0x0301, 0x0345):
            greek.append(cp)
    return combining, starters, compat, hangul, foldable, cased, greek


def main():
    rng = random.Random(SEED)
    combining, starters, compat, hangul, foldable, cased, greek = build_pools()
    interesting_starters = [cp for cp in starters if unicodedata.decomposition(chr(cp))]

    def pick_cp():
        r = rng.random()
        if r < 0.30:
            return rng.choice(combining)
        if r < 0.45:
            return rng.choice(interesting_starters)
        if r < 0.58:
            return rng.choice(compat)
        if r < 0.70:
            return rng.choice(hangul)
        if r < 0.80:
            return rng.choice(foldable)
        if r < 0.88:
            return rng.choice(cased)
        if r < 0.95:
            return rng.choice(greek)
        return rng.choice(starters)

    def fmt(s):
        return " ".join(f"{ord(c):04X}" for c in s)

    for _ in range(CASES):
        n = rng.randint(1, 12)
        s = "".join(chr(pick_cp()) for _ in range(n))
        fields = [
            fmt(s),
            fmt(unicodedata.normalize("NFC", s)),
            fmt(unicodedata.normalize("NFD", s)),
            fmt(unicodedata.normalize("NFKC", s)),
            fmt(unicodedata.normalize("NFKD", s)),
            fmt(s.casefold()),
            fmt(s.upper()),
            fmt(s.lower()),
            fmt("".join(ch.title() for ch in s)),
        ]
        print(";".join(fields))


if __name__ == "__main__":
    main()
