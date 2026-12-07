# asic-lab

Learning ASIC design and verification in the open: small verified designs, and reproductions of bugs in open-source chip tools.

## Designs

| Folder | What | Checks |
|---|---|---|
| [`designs/fifo`](designs/fifo) | Synchronous FIFO | cocotb random test vs. a queue model, formal proof (SymbiYosys), Verilator lint |

[![fifo](https://github.com/ahmedalkhazaali/asic-lab/actions/workflows/fifo.yml/badge.svg)](https://github.com/ahmedalkhazaali/asic-lab/actions/workflows/fifo.yml)

## Repros

| Folder | Upstream issue | Status |
|---|---|---|
| [`repros/cocotb-5094`](repros/cocotb-5094) | [cocotb#5094](https://github.com/cocotb/cocotb/issues/5094): Icarus segfaults when a test ends right after a write | Not reproduced: 0 crashes in 80 CI runs (Icarus 11 and 12, cocotb 2.1.0 and master, Python 3.9 and 3.12) plus 15 local runs on Icarus 14-devel (Windows) |
| [`repros/cocotb-runner-test-without-build`](repros/cocotb-runner-test-without-build) | `Runner.test()` fails without `build()` (regression on master) | Fix on my fork |

Run one locally (needs Icarus Verilog and `pip install cocotb`):

```
python repros/cocotb-5094/run.py 10
```
