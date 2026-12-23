"""Line and toggle coverage of one design from Verilator's coverage.dat; fails if any point was never hit.

usage: python coverage.py <coverage.dat> <design.sv>
"""

import sys
from collections import defaultdict
from pathlib import Path


def points(dat: Path):
    """Yields (fields, hits) per coverage point. A row is: C '<\\1key\\2value ...>' <hits>"""
    for row in dat.read_text(encoding="latin-1").splitlines():
        if row.startswith("C '"):
            body, hits = row[3:].rsplit("' ", 1)
            fields = dict(pair.split("\x02", 1) for pair in body.split("\x01") if "\x02" in pair)
            yield fields, int(hits)


def main(dat: str, design: str) -> int:
    name = Path(design).name
    by_kind = defaultdict(list)
    for fields, hits in points(Path(dat)):
        if Path(fields.get("f", "")).name == name:
            by_kind[fields.get("t", "line")].append((int(fields.get("l", 0)), hits))
    if not by_kind:
        print(f"{name}: no coverage points")
        return 1
    missed = set()
    for kind, rows in sorted(by_kind.items()):
        hit = sum(hits > 0 for _, hits in rows)
        missed |= {line for line, hits in rows if hits == 0}
        print(f"{name}: {kind} {hit}/{len(rows)} points ({100 * hit / len(rows):.1f}%)")
    if missed:
        print(f"{name}: never hit on lines {sorted(missed)}")
    return 1 if missed else 0


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
