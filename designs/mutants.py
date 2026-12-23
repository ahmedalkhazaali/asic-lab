"""Inject one bug at a time into a copy of a design; every bug must make its check fail.

usage: python designs/mutants.py [design ...]
The ecmp_switch testbench needs UVM_HOME (see ecmp_switch/sim.f).
"""

import os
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
    "uvm": (["verilator", "--binary", "+incdir+{uvm}", "{uvm}/uvm_pkg.sv", "-f", "sim.f", "-j", "0"], r"UVM_ERROR .*uvm_tb_pkg"),
}
# What a Verilator build is run with.
RUN = {
    "verilator": ["obj_dir/Vtb"],
    "uvm": ["obj_dir/Vuvm_tb", "+UVM_TESTNAME={arg}", "+UVM_MAX_QUIT_COUNT=1"],
}

PYUVM = "pytest test_axil_regs_uvm.py"
MODEL = "verilator ref_model.c"
UVM_TEST = "uvm traffic_test"

# design, check, bug, RTL text, what it becomes
MUTANTS = [
    ("fifo", "sby prove", "never writes the data", "[AW-1:0]] <= din;", "[AW-1:0]] <= 0;"),
    ("fifo", "sby prove", "full one word late", "full  = count[AW]", "full  = count > 2**AW"),
    ("async_fifo", "sby bmc", "binary pointer crosses", "{wbin_n, wbin_n ^ (wbin_n >> 1),", "{wbin_n, wbin_n,"),
    ("async_fifo", "sby bmc", "full compares one Gray bit", "{2'b11, {AW - 1", "{2'b10, {AW - 1"),
    ("async_fifo", "sby bmc", "write when full", "if (wr_en && !full) mem", "if (wr_en) mem"),
    ("packet_fifo", "sby prove", "keeps a packet that did not fit", "if (commit && !lost) cp", "if (commit) cp"),
    ("packet_fifo", "sby prove", "readable before it is kept", "valid <= rp_n != cp", "valid <= rp_n != wp"),
    ("packet_mux", "sby prove", "changes input mid-packet", "valid && out_ready && last", "valid && out_ready"),
    ("ecmp_switch", "sby prove", "takes a byte while classifying", "!parsed && !keyed && !hashed", "!parsed && !keyed"),
    ("ecmp_switch", UVM_TEST, "first fragment hashed with ports", "l4 && !fragment ?", "l4 ?"),
    ("ecmp_switch", UVM_TEST, "forwards a bad checksum", "!(ipv4 && csum_ok)", "!ipv4"),
    ("ecmp_switch", UVM_TEST, "protocol left out of the key", "dst_ip, proto, l4", "dst_ip, 8'b0, l4"),
    ("ecmp_switch", "pytest test_series.py", "same hash in every tier", "48 - 8 * TIER", "48"),
    ("rr_arbiter", "sby prove", "fixed priority", "= (req & mask) != 0 ? req & mask : req", "= req"),
    ("skid_buffer", "sby prove", "drops the parked beat", "<= parked || s_valid", "<= s_valid"),
    ("uart", "sby prove", "never reports a byte", "rx_valid <= 1;", "rx_valid <= 0;"),
    ("uart", "sby prove", "samples at the bit edge", "CW'(CLKS_PER_BIT / 2)", "0"),
    ("axil_regs", "sby prove", "ignores the strobes", "wr && s_axil_wstrb[i]", "wr"),
    ("axil_regs", "sby prove", "write without a valid", "wready && s_axil_awvalid && s_axil_wvalid;", "wready;"),
    ("axil_regs", PYUVM, "bvalid does not wait for bready", "wr || (s_axil_bvalid && !s_axil_bready)", "wr"),
    ("axil_regs", PYUVM, "accepts a read while one is stalled", "arready = !s_axil_rvalid", "arready = 1"),
    ("axil_regs", PYUVM, "address taken before the data", "s_axil_awvalid && s_axil_wvalid && !wready", "s_axil_awvalid && !wready"),
    ("pkt_parser", MODEL, "ports off by one byte", "l4 = ipv4 && ports && len >= l3 + hl + 4", "l4 = ipv4 && ports && len >= l3 + hl + 3"),
    ("pkt_parser", MODEL, "8 of 13 fragment offset bits", "&& frag == 0;", "&& frag[7:0] == 0;"),
    ("pkt_parser", MODEL, "checksum skips the options", "r == 0 || r < hl", "r == 0 || r < 20"),
    ("pkt_parser", MODEL, "checksum skips the first byte", "r == 0 || r < hl", "r != 0 && r < hl"),
    ("pkt_parser", MODEL, "reset ignored mid-packet", "if (rst || m_valid)", "if (m_valid)"),
    ("pkt_parser", MODEL, "VLAN ID byte order", "vlan_id <= {vlan_id[3:0], s_data}", "vlan_id <= {s_data[3:0], vlan_id[11:4]}"),
]


def caught(design, check, old, new):
    tool, arg = check.split()
    command, found = CHECKS[tool]
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as tmp:
        for folder in HERE.iterdir():  # a design can use others
            if folder.is_dir():
                shutil.copytree(folder, Path(tmp, folder.name), ignore=lambda d, names: [n for n in names if Path(d, n).is_dir()])
        work = Path(tmp, design)
        rtl = work / f"{design}.sv"
        text = rtl.read_text(encoding="utf-8")
        assert text.count(old) == 1, f"{old!r} must appear once in {design}.sv"
        rtl.write_text(text.replace(old, new), encoding="utf-8")

        def run(args):
            done = subprocess.run(args, cwd=work, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            return done.returncode, done.stdout.decode(errors="replace")

        names = {"design": design, "arg": arg, "uvm": os.environ.get("UVM_HOME", "") + "/src"}
        code, out = run([part.format(**names) for part in command])
        if tool in RUN and code == 0:
            binary, *plusargs = [part.format(**names) for part in RUN[tool]]
            code, out = run([str(work / binary), *plusargs])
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
