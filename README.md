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
| [`designs/pkt_parser`](designs/pkt_parser) | Packet header parser: Ethernet II, 802.1Q VLAN, IPv4 with options and header checksum, TCP/UDP ports | every packet checked against a C reference model over DPI-C: 20,000 random packets plus a known-answer packet, 0 mismatches; mutation-tested |

CI lints every design with `verilator -Wall`, runs every `*.sby` proof, every cocotb test, then every SystemVerilog testbench on Verilator with coverage. [`designs/coverage.py`](designs/coverage.py) reads Verilator's `coverage.dat` and fails the build if any line or toggle point in the design was never hit:

| Design | Line coverage | Toggle coverage |
|---|---|---|
| pkt_parser | 32/32 (100%) | 684/684 (100%) |
| skid_buffer | 6/6 (100%) | 62/62 (100%) |

Getting the parser to 100% took two more tests: jumbo payloads to toggle the length counter's upper bits, and a 70,000-byte packet that drives it into saturation (it must stop at 65,535, not wrap and lose the headers). Two wires with bits that are constant by construction are waived with `coverage_off`.

## Checking RTL against a C model

[`designs/pkt_parser`](designs/pkt_parser) is checked the way production networking ASICs are: against a reference model written in C from the spec.

- [`ref_model.c`](designs/pkt_parser/ref_model.c) parses a packet from its bytes, the simple way. [`tb.sv`](designs/pkt_parser/tb.sv) calls it through DPI-C (`import "DPI-C" function void ref_parse(...)`) and compares it with the RTL, field by field, on every packet.
- Packets are random but shaped to reach every path: VLAN tags, IPv4 with options, bad versions and IHLs, bad checksums, fragments, TCP, UDP, other protocols, and packets cut off mid-header. Each case is a coverage bin, and the test fails if any bin is never hit.
- A known-answer packet (a real IPv4/UDP header with checksum `0xb861`) catches mistakes the RTL and the model could share.
- **Mutation testing**: 5 bugs injected into the RTL, one at a time (off-by-one on the TCP/UDP length check, fragment offset checked on 8 of its 13 bits, checksum skipping IPv4 options, checksum skipping the first byte, VLAN ID byte order): all 5 caught. Two more turned out to be equivalent, i.e. unable to change any output: dropping the checksum's second end-around carry (the sum is under 2^21, so it can never yield `0xffff`; that logic was removed) and swapping bytes within checksum words (the ones' complement sum doesn't depend on byte order, RFC 1071).

```
cd designs/pkt_parser
verilator --binary --timing tb.sv pkt_parser.sv ref_model.c --top tb && obj_dir/Vtb
```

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
