"""Cell area and longest logic path of every design in the sky130 library, from synthesis alone.

The path is ABC's estimate between flip-flops or ports. It leaves out wires, flip-flop delays and SRAMs.

usage: python chip/ppa.py sky130_fd_sc_hd__tt_025C_1v80.lib
"""

import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RTL = sorted(p for p in ROOT.glob("designs/*/*.sv") if p.stem == p.parent.name)
TARGET = 8000  # ps: one byte per clock at 1 Gb/s

# A memory of 1 kbit or more would be an SRAM macro: keep it as a box, and count only the logic around it.
MACRO = """
(* techmap_celltype = "$mem_v2" *)
module sram_or_flops #(parameter MEMID = "", parameter SIZE = 0, parameter OFFSET = 0, parameter ABITS = 0,
    parameter WIDTH = 0, parameter INIT = 0, parameter RD_PORTS = 0, parameter RD_WIDE_CONTINUATION = 0,
    parameter RD_CLK_ENABLE = 0, parameter RD_CLK_POLARITY = 0, parameter RD_TRANSPARENCY_MASK = 0,
    parameter RD_COLLISION_X_MASK = 0, parameter RD_CE_OVER_SRST = 0, parameter RD_INIT_VALUE = 0,
    parameter RD_ARST_VALUE = 0, parameter RD_SRST_VALUE = 0, parameter WR_PORTS = 0,
    parameter WR_WIDE_CONTINUATION = 0, parameter WR_CLK_ENABLE = 0, parameter WR_CLK_POLARITY = 0,
    parameter WR_PRIORITY_MASK = 0) (
    input [RD_PORTS-1:0] RD_CLK, RD_EN, RD_ARST, RD_SRST, input [RD_PORTS*ABITS-1:0] RD_ADDR,
    output [RD_PORTS*WIDTH-1:0] RD_DATA, input [WR_PORTS-1:0] WR_CLK, input [WR_PORTS*WIDTH-1:0] WR_EN,
    input [WR_PORTS*ABITS-1:0] WR_ADDR, input [WR_PORTS*WIDTH-1:0] WR_DATA);
  wire _TECHMAP_FAIL_ = SIZE * WIDTH < 1024;
  (* keep *) sram #(.A(ABITS), .W(WIDTH)) macro (.ck(WR_CLK[0]), .we(WR_EN[0]), .wa(WR_ADDR), .wd(WR_DATA),
      .ra(RD_ADDR), .rd(RD_DATA));
endmodule
"""
BOX = """
(* blackbox *) module sram #(parameter A = 1, parameter W = 1) (input ck, input we, input [A-1:0] wa,
    input [W-1:0] wd, input [A-1:0] ra, output [W-1:0] rd);
endmodule
"""


def ppa(sv, lib):
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as tmp:
        Path(tmp, "map.v").write_text(MACRO)
        Path(tmp, "box.v").write_text(BOX)
        Path(tmp, "constr").write_text("set_driving_cell sky130_fd_sc_hd__buf_2\nset_load 10\n")
        files = " ".join(p.as_posix() for p in RTL)
        script = f"""
            read_verilog -sv {files}
            read_verilog box.v
            hierarchy -top {sv.stem}
            synth -flatten -run begin:fine
            memory -nomap
            techmap -map map.v
            synth -run fine:
            dfflibmap -liberty {lib}
            abc -liberty {lib} -constr constr -D {TARGET} -dont_use *lpflow* -dont_use *probe*
            opt_clean -purge
            stat -liberty {lib}
        """
        Path(tmp, "run.ys").write_text(script)
        log = subprocess.run(["yosys", "run.ys"], cwd=tmp, check=True, capture_output=True, text=True).stdout
    area = float(re.findall(r"Chip area for module .*?: +([\d.]+)", log)[-1])
    flops = sum(int(n) for n in re.findall(r"^ +(\d+) +\S+ +sky130_fd_sc_hd__e?df\w+$", log, re.M))
    delay = float(re.findall(r"Delay = +([\d.]+) ps", log)[-1])
    return area, flops, delay


def main(lib):
    lib = Path(lib).resolve().as_posix()
    print("| Design | Cell area (um2) | Flip-flops | Longest logic path (ns) |\n|---|---|---|---|")
    for sv in RTL:
        area, flops, delay = ppa(sv, lib)
        print(f"| {sv.stem} | {area:,.0f} | {flops:,} | {delay / 1000:.2f} |", flush=True)


if __name__ == "__main__":
    main(*sys.argv[1:])
