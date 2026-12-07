# asic-lab

Learning ASIC design and verification in the open: small verified designs, and reproductions of bugs in open-source chip tools.

## Repros

| Folder | Upstream issue | Status |
|---|---|---|
| [`repros/cocotb-5094`](repros/cocotb-5094) | [cocotb#5094](https://github.com/cocotb/cocotb/issues/5094): Icarus segfaults when a test ends right after a write | Investigating |
| [`repros/cocotb-runner-test-without-build`](repros/cocotb-runner-test-without-build) | `Runner.test()` fails without `build()` (regression on master) | Fix on my fork |

Run one locally (needs Icarus Verilog and `pip install cocotb`):

```
python repros/cocotb-5094/run.py 10
```
