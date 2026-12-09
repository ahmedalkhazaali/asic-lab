# asic-lab

Learning ASIC design and verification in the open: small SystemVerilog designs, each checked by simulation and formal proof, plus reproductions of bugs in open-source chip tools.

[![designs](https://github.com/ahmedalkhazaali/asic-lab/actions/workflows/designs.yml/badge.svg)](https://github.com/ahmedalkhazaali/asic-lab/actions/workflows/designs.yml)
[![chip](https://github.com/ahmedalkhazaali/asic-lab/actions/workflows/chip.yml/badge.svg)](https://ahmedalkhazaali.github.io/asic-lab/)

## Chip viewer

**[ahmedalkhazaali.github.io/asic-lab](https://ahmedalkhazaali.github.io/asic-lab/)** shows every design synthesized to gates and placed on one die. Each tile is a real cell from the Yosys netlist (flip-flop, mux or logic gate), and columns run by logic depth. Hover a gate to trace its fan-in and fan-out; pick a block to see its ports and how it is verified. Link to one block with its name, e.g. [`#uart`](https://ahmedalkhazaali.github.io/asic-lab/#uart).

[`chip/build.py`](chip/build.py) runs `yosys synth -flatten` on each design and injects the netlists into [`chip/index.html`](chip/index.html). CI rebuilds and deploys it on every push to `main`.

## Designs

| Folder | What | Checks |
|---|---|---|
| [`designs/fifo`](designs/fifo) | Synchronous FIFO | cocotb random test vs. a queue model, formal proof of the count bound |
| [`designs/async_fifo`](designs/async_fifo) | Dual-clock FIFO (Gray pointers, 2-flop sync) | cocotb stream test over 16 clock-ratio and rate combinations |
| [`designs/skid_buffer`](designs/skid_buffer) | AXI-Stream register slice | formal proof of the AXI handshake rules, constrained-random SystemVerilog testbench (Verilator) |
| [`designs/rr_arbiter`](designs/rr_arbiter) | Round-robin arbiter | formal proof: one-hot grant, only to requesters, no request waits N cycles |
| [`designs/axil_regs`](designs/axil_regs) | AXI4-Lite register file with byte strobes | formal proof of the AXI handshake rules, cocotb random access test using [cocotbext-axi](https://github.com/alexforencich/cocotbext-axi) |
| [`designs/uart`](designs/uart) | UART, 8N1, mid-bit sampling | bounded formal check (100 cycles): with tx wired to rx, every byte arrives intact; cocotb loopback at 4, 7 and 16 clocks per bit, framing error and glitch rejection |

CI lints every design with `verilator -Wall`, runs every `*.sby` proof, then every cocotb test.

## Run it locally

Needs [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build) (Yosys, SymbiYosys, Icarus, Verilator) on `PATH`, and Python 3.9+.

```
pip install cocotb cocotbext-axi pytest
pytest designs                        # simulations
cd designs/fifo && sby -f fifo.sby    # one formal proof
python chip/build.py                  # chip viewer -> site/index.html
```

## Repros

| Folder | Upstream issue | Status |
|---|---|---|
| [`repros/cocotb-5094`](repros/cocotb-5094) | [cocotb#5094](https://github.com/cocotb/cocotb/issues/5094): Icarus segfaults when a test ends right after a write | Not reproduced: 0 crashes in 80 CI runs (Icarus 11 and 12, cocotb 2.1.0 and master, Python 3.9 and 3.12) plus 15 local runs on Icarus 14-devel (Windows) |
| [`repros/cocotb-runner-test-without-build`](repros/cocotb-runner-test-without-build) | `Runner.test()` fails without `build()` (regression on master) | Fix on my fork |

Run one locally (needs Icarus Verilog and `pip install cocotb`):

```
python repros/cocotb-5094/run.py 10
```
