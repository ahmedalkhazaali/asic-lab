# How the designs are checked

The [main README](../README.md#building-blocks) lists what is proven and simulated for each design. This page has the details.

## What the proofs do and don't say

- They are unbounded (k-induction, or PDR for `uart` and `packet_mux`), but each holds for one set of parameters: 16-word FIFOs, 4 requesters, 4 registers, 4 clocks per bit, 3 merged streams, a switch with 2 inputs, 3 outputs and 16-byte queues.
- Every proof has a `cover` task showing that the interesting cases (full then drained, pointers wrapped, responses stalled) can happen under its assumptions.
- The switch is proved in pieces: its queues and merge separately, then the control around them. No single proof follows a packet from input to output; the UVM testbench does.
- The async FIFO proof assumes both sides are reset together at power-up. It works on RTL, so it cannot see metastability: it proves that a pointer caught mid-change reads as the old or the new value, but it would still pass with one synchronizer flop instead of two.
- The UART proof uses one clock for both ends, so it says nothing about baud rate mismatch.

## Coverage

CI lints every design with `verilator -Wall`, checks that the AXI designs have no combinational path from input to output, and runs every proof and testbench. [`designs/coverage.py`](coverage.py) reads Verilator's `coverage.dat` and fails the build if a line in the switch, or a line or toggle point in these two blocks, was never hit:

| Design | Line coverage | Toggle coverage |
|---|---|---|
| pkt_parser | 32/32 (100%) | 688/688 (100%) |
| skid_buffer | 6/6 (100%) | 62/62 (100%) |

Getting the parser to 100% took two more tests: jumbo payloads to toggle the length counter's upper bits, and a 70,000-byte packet that drives it into saturation (it must stop at 65,535, not wrap and lose the headers). Two wires with bits that are constant by construction are waived with `coverage_off`.

## Checking RTL against a C model

[`designs/pkt_parser`](pkt_parser) is checked the way production networking ASICs are: against a reference model written in C from the spec.

- [`ref_model.c`](pkt_parser/ref_model.c) parses a packet from its bytes, the simple way. [`tb.sv`](pkt_parser/tb.sv) calls it through DPI-C (`import "DPI-C" function void ref_parse(...)`) and compares it with the RTL, field by field, on every packet.
- Packets are random but shaped to reach every path: VLAN tags, IPv4 with options, bad versions and IHLs, bad checksums, fragments, TCP, UDP, other protocols, and packets cut off mid-header. Each case is a coverage bin, and the test fails if any bin is never hit.
- A known-answer packet (a real IPv4/UDP header with checksum `0xb861`) catches mistakes the RTL and the model could share.

```
cd designs/pkt_parser
verilator --binary --timing tb.sv pkt_parser.sv ref_model.c --top tb && obj_dir/Vtb
```

## Do the checks catch bugs?

[`designs/mutants.py`](mutants.py) injects 28 bugs into the RTL, one at a time, and CI fails unless the check named next to each one finds it. A proof only counts if it gives a counterexample from reset. Some of them got past earlier versions of these checks:

- The UART proof passed with a receiver that never reported a byte. It now requires each byte to arrive on time.
- The cocotb test of `axil_regs` always took responses at once, so it missed a `bvalid` that did not wait for `bready`. The pyuvm testbench stalls responses, overlaps reads and writes, and sends address and data in either order.
- The packet parser's testbench never reset it mid-packet, so it passed with the reset removed.

Two bugs tried on the parser turned out to be equivalent, i.e. unable to change any output: dropping the checksum's second end-around carry (the sum is under 2^21, so it can never yield `0xffff`; that logic was removed) and swapping bytes within checksum words (the ones' complement sum doesn't depend on byte order, RFC 1071).
