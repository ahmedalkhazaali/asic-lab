"""Inject one bug at a time into a copy of a design; every bug must make its check fail.

usage: python designs/mutants.py [design ...]
"""

import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent

# How to run a check, and the output that means it found the bug (not that the mutant failed to build).
# For sby that is a counterexample from reset, not a proof that merely stopped being inductive.
CHECKS = {
    "sby": (["sby", "-f", "{design}.sby", "{arg}"], r"DONE \(FAIL"),
    "pytest": ([sys.executable, "-m", "pytest", "-q", "{arg}"], r"Failed \d+ of \d+ tests"),
    "verilator": (["verilator", "--binary", "--timing", "tb.sv", "{design}.sv", "{arg}", "--top", "tb"], r"%Fatal"),
}

UVM = "pytest test_axil_regs_uvm.py"
MODEL = "verilator ref_model.c"

# design, check, bug, RTL text, what it becomes
MUTANTS = [
    ("fifo", "sby prove", "never writes the data", "[AW-1:0]] <= din;", "[AW-1:0]] <= 0;"),
    ("fifo", "sby prove", "full one word late", "full  = count[AW]", "full  = count > 2**AW"),
    ("async_fifo", "sby bmc", "binary pointer crosses", "{wbin_n, wbin_n ^ (wbin_n >> 1),", "{wbin_n, wbin_n,"),
    ("async_fifo", "sby bmc", "full compares one Gray bit", "{2'b11, {AW - 1", "{2'b10, {AW - 1"),
    ("async_fifo", "sby bmc", "write when full", "if (wr_en && !full) mem", "if (wr_en) mem"),
    ("rr_arbiter", "sby prove", "fixed priority", "= (req & mask) != 0 ? req & mask : req", "= req"),
    ("skid_buffer", "sby prove", "drops the parked beat", "<= parked || s_valid", "<= s_valid"),
    ("uart", "sby prove", "never reports a byte", "rx_valid <= 1;", "rx_valid <= 0;"),
    ("uart", "sby prove", "samples at the bit edge", "CW'(CLKS_PER_BIT / 2)", "0"),
    ("axil_regs", "sby prove", "ignores the strobes", "wr && s_axil_wstrb[i]", "wr"),
    ("axil_regs", "sby prove", "write without a valid", "wready && s_axil_awvalid && s_axil_wvalid;", "wready;"),
    ("axil_regs", UVM, "bvalid does not wait for bready", "wr || (s_axil_bvalid && !s_axil_bready)", "wr"),
    ("axil_regs", UVM, "accepts a read while one is stalled", "arready = !s_axil_rvalid", "arready = 1"),
    ("axil_regs", UVM, "address taken before the data", "s_axil_awvalid && s_axil_wvalid && !wready", "s_axil_awvalid && !wready"),
    ("pkt_parser", MODEL, "ports off by one byte", "l4 = ipv4 && ports && len >= l3 + hl + 4", "l4 = ipv4 && ports && len >= l3 + hl + 3"),
    ("pkt_parser", MODEL, "8 of 13 fragment offset bits", "&& frag == 0", "&& frag[7:0] == 0"),
    ("pkt_parser", MODEL, "checksum skips the options", "r == 0 || r < hl", "r == 0 || r < 20"),
    ("pkt_parser", MODEL, "checksum skips the first byte", "r == 0 || r < hl", "r != 0 && r < hl"),
    ("pkt_parser", MODEL, "reset ignored mid-packet", "if (rst || m_valid)", "if (m_valid)"),
    ("pkt_parser", MODEL, "VLAN ID byte order", "vlan_id <= {vlan_id[3:0], s_data}", "vlan_id <= {s_data[3:0], vlan_id[11:4]}"),
]


def caught(design, check, old, new):
    tool, arg = check.split()
    command, found = CHECKS[tool]
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as tmp:
        work = Path(tmp, design)
        shutil.copytree(HERE / design, work, ignore=lambda d, names: [n for n in names if Path(d, n).is_dir()])
        rtl = work / f"{design}.sv"
        text = rtl.read_text(encoding="utf-8")
        assert text.count(old) == 1, f"{old!r} must appear once in {design}.sv"
        rtl.write_text(text.replace(old, new), encoding="utf-8")

        def run(args):
            done = subprocess.run(args, cwd=work, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            return done.returncode, done.stdout.decode(errors="replace")

        code, out = run([part.format(design=design, arg=arg) for part in command])
        if tool == "verilator" and code == 0:
            code, out = run([str(work / "obj_dir/Vtb")])
        if code and not re.search(found, out):
            sys.exit(f"{design}: the check broke instead of finding the bug\n{out[-3000:]}")
        return code != 0


def main(designs):
    missed = 0
    for design, check, bug, old, new in MUTANTS:
        if designs and design not in designs:
            continue
        ok = caught(design, check, old, new)
        missed += not ok
        print(f"{'caught' if ok else 'MISSED'}  {design:12} {check.split()[0]:10} {bug}", flush=True)
    return 1 if missed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
