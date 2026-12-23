"""Synthesize every design with Yosys and write the chip viewer to site/index.html."""

import json
import subprocess
import tempfile
from functools import cache
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RTL = sorted(p for p in ROOT.glob("designs/*/*.sv") if p.stem == p.parent.name)
# The packet queues become flip-flops here, so draw them small.
PARAMS = {"ecmp_switch": "-chparam AW 3 -chparam NE 2"}


def synth(sv):
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp, "net.json").as_posix()
        files = " ".join(p.as_posix() for p in RTL)  # a design can use others
        top = f"{PARAMS.get(sv.stem, '')} -top {sv.stem}"
        script = f"read_verilog -sv {files}; hierarchy {top}; synth -flatten; write_json {out}"
        subprocess.run(["yosys", "-q", "-p", script], check=True)
        return json.loads(Path(out).read_text())["modules"].popitem()[1]


def block(sv):
    net = synth(sv)
    cells = list(net["cells"].values())

    def pins(cell, direction):
        dirs = cell["port_directions"]
        return {
            b
            for p, bits in cell["connections"].items()
            if dirs[p] == direction
            for b in bits
        }

    driver = {b: i for i, c in enumerate(cells) for b in pins(c, "output")}
    fanin = [
        sorted({driver[b] for b in pins(c, "input") if b in driver}) for c in cells
    ]

    @cache
    def level(i):  # flops start a path, so they sit at level 0
        if "DFF" in cells[i]["type"]:
            return 0
        return 1 + max((level(j) for j in fanin[i]), default=0)

    types = sorted({c["type"] for c in cells})
    folder = sv.parent
    checks = [
        name
        for name, found in [
            ("formal", any(folder.glob("*.sby"))),
            ("cocotb", any(folder.glob("test_*.py"))),
            ("SystemVerilog testbench", (folder / "tb.sv").exists()),
            ("UVM testbench", (folder / "uvm_tb.sv").exists()),
            ("C reference model (DPI-C)", any(folder.glob("*.c"))),
        ]
        if found
    ]
    return {
        "name": sv.stem,
        "about": sv.read_text(encoding="utf-8").splitlines()[0].lstrip("/ "),
        "checks": checks,
        "ports": [[n, p["direction"], len(p["bits"])] for n, p in net["ports"].items()],
        "types": [t.strip("$_") for t in types],
        "cells": [[types.index(c["type"]), level(i)] for i, c in enumerate(cells)],
        "fanin": fanin,
    }


def main():
    blocks = [block(sv) for sv in RTL]
    data = json.dumps(blocks, separators=(",", ":")).replace("</", "<\\/")
    page = (
        (ROOT / "chip/index.html")
        .read_text(encoding="utf-8")
        .replace("/*CHIP*/[]", data)
    )
    site = ROOT / "site"
    site.mkdir(exist_ok=True)
    (site / "index.html").write_text(page, encoding="utf-8")
    print(
        f"{sum(len(b['cells']) for b in blocks)} cells in {len(blocks)} blocks -> site/index.html"
    )


if __name__ == "__main__":
    main()
