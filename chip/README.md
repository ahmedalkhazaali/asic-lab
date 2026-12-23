# From RTL to layout

## Place and route

![Routed layout of the switch](layout.webp)

[`pnr`](pnr) takes the switch from RTL to GDS with [OpenROAD-flow-scripts](https://github.com/The-OpenROAD-Project/OpenROAD-flow-scripts) on SkyWater 130 nm (`sky130hd`). It is a small version, with 2 inputs, 2 outputs and 64-byte queues, because the queues become flip-flops here instead of SRAMs. From [this run](https://github.com/ahmedalkhazaali/asic-lab/actions/runs/51454196206):

| | |
|---|---|
| Clock target | 8 ns (one byte per clock at 1 Gb/s), with 1.6 ns kept back at each pin |
| Worst setup / hold slack | 3.22 ns / 0.40 ns |
| Estimated maximum clock | 209 MHz |
| Standard cells | 12,264, of which 3,268 flip-flops |
| Cell area / die | 147,752 um2 / 572 x 572 um, 46% utilization |
| Estimated power | 35 mW, not based on simulated activity |
| Setup, hold, slew, capacitance, fanout violations | 0 |
| Routing and antenna violations | 0, as checked by the router |

The slowest path is in the packet parser: from the VLAN flag, through the header offsets it shifts, to the port registers.

This is not signoff. Timing is for the typical corner only, and there was no separate DRC or LVS run on the GDS. To repeat it, start the [place-and-route workflow](https://github.com/ahmedalkhazaali/asic-lab/actions/workflows/pnr.yml) by hand; the GDS and reports are attached to the run.

## Area and timing before layout

[`chip/ppa.py`](ppa.py) maps each design to the open [SkyWater 130 nm](https://github.com/google/skywater-pdk) standard cells (`sky130_fd_sc_hd`, typical corner, 25C, 1.8 V) with Yosys and ABC, aiming for 8 ns:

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

These are synthesis estimates, before placement. The path is logic only: it leaves out wires, flip-flop delays and SRAM access, so a real clock would be slower. The section above has a small version of the switch after place and route. `ecmp_switch` has 2 inputs, 4 outputs and 2 KB queues; the eight queue memories would be SRAMs and are not in its area. The small memories of the other designs are, as flip-flops.

## Chip viewer

**[ahmedalkhazaali.github.io/asic-lab](https://ahmedalkhazaali.github.io/asic-lab/)** shows every design synthesized to gates and placed on one die. Each tile is a real cell from the Yosys netlist (flip-flop, mux or logic gate), and columns run by logic depth. Hover a gate to trace its fan-in and fan-out; pick a block to see its ports and how it is verified. Link to one block with its name, e.g. [`#uart`](https://ahmedalkhazaali.github.io/asic-lab/#uart).

[`chip/build.py`](build.py) runs `yosys synth -flatten` on each design and injects the netlists into [`chip/index.html`](index.html). CI rebuilds and deploys it on every push to `main`.
