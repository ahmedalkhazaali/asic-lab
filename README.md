# asic-lab

Learning ASIC design and verification in the open: a packet switch taken from spec to gates, the smaller SystemVerilog blocks it is built from, and reproductions of bugs in open-source chip tools.

[![designs](https://github.com/ahmedalkhazaali/asic-lab/actions/workflows/designs.yml/badge.svg)](https://github.com/ahmedalkhazaali/asic-lab/actions/workflows/designs.yml)
[![chip](https://github.com/ahmedalkhazaali/asic-lab/actions/workflows/chip.yml/badge.svg)](https://ahmedalkhazaali.github.io/asic-lab/)

## ecmp_switch: from spec to gates

[`designs/ecmp_switch`](designs/ecmp_switch) spreads Ethernet traffic over equal-cost uplinks, as data center switches do (ECMP). It parses each packet, hashes its flow to pick an output, queues it, and merges the queues onto that output.

| Step | Result |
|---|---|
| [Spec](designs/ecmp_switch/SPEC.md) | One page, written first: interfaces, drop rule, ordering and fairness guarantees, what is left out |
| [RTL](designs/ecmp_switch/ecmp_switch.sv) | Any number of inputs and outputs, built from five of the blocks below |
| Proofs (unbounded) | Only whole, kept packets leave a [queue](designs/packet_fifo), in order; a packet is refused only if its queue was full; packets are never [interleaved](designs/packet_mux); each packet is counted exactly once; the input never stalls longer than specified |
| [UVM testbench](designs/ecmp_switch/uvm_tb_pkg.sv) | SystemVerilog UVM on Verilator: constrained-random traffic, a scoreboard fed by a C model of the spec, 100% functional and line coverage in three configurations, including congestion, a stuck output, packets of exactly one queue's size and resets mid-packet |
| [Synthesis](#area-and-timing) | sky130 cells: 53,130 um2 without queue memory, longest logic path 4.26 ns (estimates) |

Synthesis found a problem that no test could. The CRC-32 hash, written as the usual bit-by-bit loop, became one long chain of XOR gates: 9.42 ns, too slow for 1 Gb/s at a byte per clock (8 ns). CRC is linear, so each output bit is the parity of a fixed set of input bits. Computing those sets at elaboration gives balanced trees, the longest path drops to 4.26 ns, and the logic shrinks by 23%.

**Hash polarization.** Put two such switches in a row and the second undoes the first: every flow it receives has a similar hash, so with 4 outputs each, all of them leave on one. A different CRC seed does not fix that, because CRC is linear and the seed only XORs a constant into every hash. A `TIER` parameter does: each switch picks its output from other bits of the CRC, at no cost in gates. [`test_series.py`](designs/ecmp_switch/test_series.py) runs two switches in series both ways and tests the spread against random assignment (chi-square) for 2 to 8 outputs; the [spec](designs/ecmp_switch/SPEC.md#switches-in-series) has the results, and where it falls short (5 to 7 outputs).

## Building blocks

| Folder | What | Proven, for any length of run | Simulated |
|---|---|---|---|
| [`fifo`](designs/fifo) | Synchronous FIFO | words come out in order, `count`, `full` and `empty` are exact | cocotb: random traffic vs. a queue model, depths 2 and 16 |
| [`async_fifo`](designs/async_fifo) | Dual-clock FIFO (Gray pointers, 2-flop sync) | words come out in order at any clock ratio and phase, no overflow, pointers change one bit at a time | cocotb: 16 clock-ratio and rate combinations, fill, reset, drain |
| [`packet_fifo`](designs/packet_fifo) | Packet queue that keeps or drops a whole packet at its end | kept packets come out whole and in order, a packet is refused only if the queue was full | in `ecmp_switch` |
| [`packet_mux`](designs/packet_mux) | Merges packet streams, round-robin | packets never interleave, beats stay in order, no input waits for N packets | in `ecmp_switch` |
| [`skid_buffer`](designs/skid_buffer) | AXI-Stream register slice | AXI handshake rules, no beat lost or added | constrained-random SystemVerilog testbench (Verilator), which also checks the data |
| [`rr_arbiter`](designs/rr_arbiter) | Round-robin arbiter | one-hot grant, only to requesters, no request waits N cycles | |
| [`axil_regs`](designs/axil_regs) | AXI4-Lite register file with byte strobes | AXI handshake rules, one response per request, reads return the bytes last written | [pyuvm](https://github.com/pyuvm/pyuvm) testbench with functional coverage; cocotb with [cocotbext-axi](https://github.com/alexforencich/cocotbext-axi) |
| [`uart`](designs/uart) | UART, 8N1, mid-bit sampling | with tx wired to rx, every byte arrives intact, after a fixed delay | cocotb: loopback at 4, 7 and 16 clocks per bit, framing error, glitch rejection |
| [`pkt_parser`](designs/pkt_parser) | Packet header parser: Ethernet II, 802.1Q VLAN, IPv4 with options and header checksum, TCP/UDP ports | | every packet checked against a C reference model over DPI-C: 20,000 random packets plus directed ones |

What the proofs do and don't say:

- They are unbounded (k-induction, or PDR for `uart` and `packet_mux`), but each holds for one set of parameters: 16-word FIFOs, 4 requesters, 4 registers, 4 clocks per bit, 3 merged streams, a switch with 2 inputs, 3 outputs and 16-byte queues.
- Every proof has a `cover` task showing that the interesting cases (full then drained, pointers wrapped, responses stalled) can happen under its assumptions.
- The switch is proved in pieces: its queues and merge separately, then the control around them. No single proof follows a packet from input to output; the UVM testbench does.
- The async FIFO proof assumes both sides are reset together at power-up. It works on RTL, so it cannot see metastability: it proves that a pointer caught mid-change reads as the old or the new value, but it would still pass with one synchronizer flop instead of two.
- The UART proof uses one clock for both ends, so it says nothing about baud rate mismatch.

CI lints every design with `verilator -Wall`, checks that the AXI designs have no combinational path from input to output, and runs every proof and testbench. [`designs/coverage.py`](designs/coverage.py) reads Verilator's `coverage.dat` and fails the build if a line in the switch, or a line or toggle point in these two blocks, was never hit:

| Design | Line coverage | Toggle coverage |
|---|---|---|
| pkt_parser | 32/32 (100%) | 688/688 (100%) |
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

## Area and timing

[`chip/ppa.py`](chip/ppa.py) maps each design to the open [SkyWater 130 nm](https://github.com/google/skywater-pdk) standard cells (`sky130_fd_sc_hd`, typical corner, 25C, 1.8 V) with Yosys and ABC, aiming for 8 ns:

| Design | Cell area (um2) | Flip-flops | Longest logic path (ns) |
|---|---|---|---|
| async_fifo | 6,205 | 166 | 1.80 |
| axil_regs | 5,766 | 163 | 1.34 |
| ecmp_switch | 53,130 | 1,288 | 4.26 |
| fifo | 5,419 | 138 | 2.78 |
| packet_fifo | 6,475 | 170 | 2.37 |
| packet_mux | 967 | 24 | 0.86 |
| pkt_parser | 10,702 | 289 | 4.94 |
| rr_arbiter | 190 | 4 | 1.57 |
| skid_buffer | 646 | 18 | 0.71 |
| uart | 1,673 | 45 | 2.23 |

These are synthesis estimates, before placement. The path is logic only: it leaves out wires, flip-flop delays and SRAM access, so a real clock would be slower. A manual CI job to place and route a small version of the switch ([`chip/pnr`](chip/pnr), OpenROAD) is written but has not been run yet. `ecmp_switch` has 2 inputs, 4 outputs and 2 KB queues; the eight queue memories would be SRAMs and are not in its area. The small memories of the other designs are, as flip-flops.

## Do the checks catch bugs?

[`designs/mutants.py`](designs/mutants.py) injects 28 bugs into the RTL, one at a time, and CI fails unless the check named next to each one finds it. A proof only counts if it gives a counterexample from reset. Some of them got past earlier versions of these checks:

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

The switch's testbench also needs [UVM](https://github.com/accellera-official/uvm-core) (tested with tag 2020.3.1) and takes a few minutes to build:

```
git clone -b 2020.3.1 https://github.com/accellera-official/uvm-core && export UVM_HOME=$PWD/uvm-core
cd designs/ecmp_switch
verilator --binary -j 0 +incdir+$UVM_HOME/src $UVM_HOME/src/uvm_pkg.sv -f sim.f
obj_dir/Vuvm_tb +UVM_TESTNAME=traffic_test   # or hash_test
```

## Chip viewer

**[ahmedalkhazaali.github.io/asic-lab](https://ahmedalkhazaali.github.io/asic-lab/)** shows every design synthesized to gates and placed on one die. Each tile is a real cell from the Yosys netlist (flip-flop, mux or logic gate), and columns run by logic depth. Hover a gate to trace its fan-in and fan-out; pick a block to see its ports and how it is verified. Link to one block with its name, e.g. [`#uart`](https://ahmedalkhazaali.github.io/asic-lab/#uart).

[`chip/build.py`](chip/build.py) runs `yosys synth -flatten` on each design and injects the netlists into [`chip/index.html`](chip/index.html). CI rebuilds and deploys it on every push to `main`.

## Repros

| Folder | Upstream issue | Status |
|---|---|---|
| [`repros/cocotb-5094`](repros/cocotb-5094) | [cocotb#5094](https://github.com/cocotb/cocotb/issues/5094): Icarus segfaults when a test ends right after a write | Not reproduced: 0 crashes in 80 CI runs (Icarus 11 and 12, cocotb 2.1.0 and master, Python 3.9 and 3.12) plus 15 local runs on Icarus 14-devel (Windows) |
| [`repros/cocotb-runner-test-without-build`](repros/cocotb-runner-test-without-build) | [cocotb#5979](https://github.com/cocotb/cocotb/issues/5979), opened by another user: `Runner.test()` raises `AttributeError` without `build()` | Reproduced on master. The maintainers don't support this flow for now and want a redesign, so my fork only has a local workaround and a regression test |

Run one locally (needs Icarus Verilog and `pip install cocotb`):

```
python repros/cocotb-5094/run.py 10
```
