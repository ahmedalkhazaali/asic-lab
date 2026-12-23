# asic-lab

**A data center packet switch, from written spec to chip layout, using only open-source tools.** Plus the smaller SystemVerilog blocks behind it, each checked by formal proof, simulation or both.

[![designs](https://github.com/ahmedalkhazaali/asic-lab/actions/workflows/designs.yml/badge.svg)](https://github.com/ahmedalkhazaali/asic-lab/actions/workflows/designs.yml)
[![chip](https://github.com/ahmedalkhazaali/asic-lab/actions/workflows/chip.yml/badge.svg)](https://ahmedalkhazaali.github.io/asic-lab/)

<img src="chip/layout.webp" width="420" align="right" alt="Routed layout of the packet switch: standard cells, signal wires and power stripes on a square die, with pins along the edges">

- **Spec first**: [one page](designs/ecmp_switch/SPEC.md) of interfaces, guarantees and drop rules
- **SystemVerilog UVM** testbench, scored against a C model, with 100% functional coverage
- **Unbounded formal proofs** of 9 of the 10 designs
- **28 injected bugs**, one at a time; CI fails unless every one is caught
- **Placed and routed** on SkyWater 130 nm: meets 125 MHz with 3.2 ns to spare, no routing violations

**[Explore the gates in the chip viewer](https://ahmedalkhazaali.github.io/asic-lab/#ecmp_switch)**

*Right: the switch with 2 inputs, 2 outputs and 64-byte queues, 0.57 mm on a side.*

<br clear="right">

## The switch

[`ecmp_switch`](designs/ecmp_switch) spreads Ethernet traffic over equal-cost uplinks, as data center switches do (ECMP). Packets of one flow always take the same uplink, so they stay in order.

```
per input                                          per output
bytes in ─┬─> parse headers ─> hash flow ─> pick output ─┐
          │                                              v keep or drop
          └──────────────────────────────────> packet queues ──> round-robin merge ─> bytes out
```

| Step | Result |
|---|---|
| [RTL](designs/ecmp_switch/ecmp_switch.sv) | Any number of inputs and outputs, built from five of the blocks below |
| Proofs | Packets leave a [queue](designs/packet_fifo) whole and in order, are refused only if it was full, and are never [interleaved](designs/packet_mux); each one is counted exactly once. Proved [piece by piece](designs/README.md#what-the-proofs-do-and-dont-say), at small sizes |
| [UVM testbench](designs/ecmp_switch/uvm_tb_pkg.sv) | Constrained-random traffic in three switch sizes, with congestion, a stuck output, exact-fit packets and resets mid-packet |
| [Layout](chip/README.md#place-and-route) | 12,264 cells, 209 MHz estimated after routing (typical corner), 0 setup, hold, antenna or routing violations |

### Two problems worth reading about

**A hash too slow for the wire.** Synthesis showed what no functional test could: the CRC-32 hash, written as the usual bit-by-bit loop, became one long chain of XOR gates: 9.42 ns, too slow for 1 Gb/s at a byte per clock (8 ns). CRC is linear, so each output bit is the parity of a fixed set of input bits. Computing those sets at elaboration gives balanced trees, the longest path drops to 4.26 ns, and the logic shrinks by 23% (estimates before layout).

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

[**How the designs are checked**](designs/README.md) covers what the proofs assume and leave out, coverage, the C reference model, and the injected bugs that got past earlier versions of these checks.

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

## Repros

| Folder | Upstream issue | Status |
|---|---|---|
| [`repros/cocotb-5094`](repros/cocotb-5094) | [cocotb#5094](https://github.com/cocotb/cocotb/issues/5094): Icarus segfaults when a test ends right after a write | Not reproduced: 0 crashes in 80 CI runs (Icarus 11 and 12, cocotb 2.1.0 and master, Python 3.9 and 3.12) plus 15 local runs on Icarus 14-devel (Windows) |
| [`repros/cocotb-runner-test-without-build`](repros/cocotb-runner-test-without-build) | [cocotb#5979](https://github.com/cocotb/cocotb/issues/5979), opened by another user: `Runner.test()` raises `AttributeError` without `build()` | Reproduced on master. The maintainers don't support this flow for now and want a redesign, so my fork only has a local workaround and a regression test |

Run one locally (needs Icarus Verilog and `pip install cocotb`):

```
python repros/cocotb-5094/run.py 10
```
