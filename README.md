# asic-lab

Learning ASIC design and verification in the open: small SystemVerilog designs checked by formal proof, simulation or both, plus reproductions of bugs in open-source chip tools.

[![designs](https://github.com/ahmedalkhazaali/asic-lab/actions/workflows/designs.yml/badge.svg)](https://github.com/ahmedalkhazaali/asic-lab/actions/workflows/designs.yml)
[![chip](https://github.com/ahmedalkhazaali/asic-lab/actions/workflows/chip.yml/badge.svg)](https://ahmedalkhazaali.github.io/asic-lab/)

## Chip viewer

**[ahmedalkhazaali.github.io/asic-lab](https://ahmedalkhazaali.github.io/asic-lab/)** shows every design synthesized to gates and placed on one die. Each tile is a real cell from the Yosys netlist (flip-flop, mux or logic gate), and columns run by logic depth. Hover a gate to trace its fan-in and fan-out; pick a block to see its ports and how it is verified. Link to one block with its name, e.g. [`#uart`](https://ahmedalkhazaali.github.io/asic-lab/#uart).

[`chip/build.py`](chip/build.py) runs `yosys synth -flatten` on each design and injects the netlists into [`chip/index.html`](chip/index.html). CI rebuilds and deploys it on every push to `main`.

## Designs

| Folder | What | Proven, for any length of run | Simulated |
|---|---|---|---|
| [`fifo`](designs/fifo) | Synchronous FIFO | words come out in order, `count`, `full` and `empty` are exact | cocotb: random traffic vs. a queue model, depths 2 and 16 |
| [`async_fifo`](designs/async_fifo) | Dual-clock FIFO (Gray pointers, 2-flop sync) | words come out in order at any clock ratio and phase, no overflow, pointers change one bit at a time | cocotb: 16 clock-ratio and rate combinations, fill, reset, drain |
| [`skid_buffer`](designs/skid_buffer) | AXI-Stream register slice | AXI handshake rules, no beat lost or added | constrained-random SystemVerilog testbench (Verilator), which also checks the data |
| [`rr_arbiter`](designs/rr_arbiter) | Round-robin arbiter | one-hot grant, only to requesters, no request waits N cycles | |
| [`axil_regs`](designs/axil_regs) | AXI4-Lite register file with byte strobes | AXI handshake rules, one response per request, reads return the bytes last written | [pyuvm](https://github.com/pyuvm/pyuvm) testbench with functional coverage; cocotb with [cocotbext-axi](https://github.com/alexforencich/cocotbext-axi) |
| [`uart`](designs/uart) | UART, 8N1, mid-bit sampling | with tx wired to rx, every byte arrives intact, after a fixed delay | cocotb: loopback at 4, 7 and 16 clocks per bit, framing error, glitch rejection |
| [`pkt_parser`](designs/pkt_parser) | Packet header parser: Ethernet II, 802.1Q VLAN, IPv4 with options and header checksum, TCP/UDP ports | | every packet checked against a C reference model over DPI-C: 20,000 random packets plus directed ones |

What the proofs do and don't say:

- They are unbounded (k-induction, or PDR for the UART), but each holds for one set of parameters: 16-word FIFOs, 4 requesters, 4 registers, 4 clocks per bit.
- Every proof has a `cover` task showing that the interesting cases (full then drained, pointers wrapped, responses stalled) can happen under its assumptions.
- The async FIFO proof assumes both sides are reset together at power-up. It works on RTL, so it cannot see metastability: it proves that a pointer caught mid-change reads as the old or the new value, but it would still pass with one synchronizer flop instead of two.
- The UART proof uses one clock for both ends, so it says nothing about baud rate mismatch.

CI lints every design with `verilator -Wall`, checks that the AXI designs have no combinational path from input to output, runs every `*.sby` proof, every cocotb test, then every SystemVerilog testbench on Verilator with coverage. [`designs/coverage.py`](designs/coverage.py) reads Verilator's `coverage.dat` and fails the build if any line or toggle point in the design was never hit:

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

```
cd designs/pkt_parser
verilator --binary --timing tb.sv pkt_parser.sv ref_model.c --top tb && obj_dir/Vtb
```

## Do the checks catch bugs?

[`designs/mutants.py`](designs/mutants.py) injects 20 bugs into the RTL, one at a time, and CI fails unless the check named next to each one finds it. A proof only counts if it gives a counterexample from reset. Some of them got past earlier versions of these checks:

- The UART proof passed with a receiver that never reported a byte. It now requires each byte to arrive on time.
- The cocotb test of `axil_regs` always took responses at once, so it missed a `bvalid` that did not wait for `bready`. The pyuvm testbench stalls responses, overlaps reads and writes, and sends address and data in either order.
- The packet parser's testbench never reset it mid-packet, so it passed with the reset removed.

Two bugs tried on the parser turned out to be equivalent, i.e. unable to change any output: dropping the checksum's second end-around carry (the sum is under 2^21, so it can never yield `0xffff`; that logic was removed) and swapping bytes within checksum words (the ones' complement sum doesn't depend on byte order, RFC 1071).

## Run it locally

Needs [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build) (Yosys, SymbiYosys, Icarus, Verilator) on `PATH`, and Python 3.9+.

```
pip install cocotb cocotbext-axi pyuvm pytest
pytest designs                        # simulations
(cd designs/fifo && sby -f fifo.sby)  # one formal proof
python designs/mutants.py fifo        # inject bugs into one design
python chip/build.py                  # chip viewer -> site/index.html
```

## Repros

| Folder | Upstream issue | Status |
|---|---|---|
| [`repros/cocotb-5094`](repros/cocotb-5094) | [cocotb#5094](https://github.com/cocotb/cocotb/issues/5094): Icarus segfaults when a test ends right after a write | Not reproduced: 0 crashes in 80 CI runs (Icarus 11 and 12, cocotb 2.1.0 and master, Python 3.9 and 3.12) plus 15 local runs on Icarus 14-devel (Windows) |
| [`repros/cocotb-runner-test-without-build`](repros/cocotb-runner-test-without-build) | [cocotb#5979](https://github.com/cocotb/cocotb/issues/5979), opened by another user: `Runner.test()` raises `AttributeError` without `build()` | Reproduced on master. The maintainers don't support this flow for now and want a redesign, so my fork only has a local workaround and a regression test |

Run one locally (needs Icarus Verilog and `pip install cocotb`):

```
python repros/cocotb-5094/run.py 10
```
