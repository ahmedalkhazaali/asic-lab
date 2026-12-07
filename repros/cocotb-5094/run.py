"""Runs the cocotb #5094 test N times with Icarus and reports how many simulator runs crashed."""
import sys
from pathlib import Path

from cocotb_tools.runner import get_runner

here = Path(__file__).resolve().parent
runs = int(sys.argv[1]) if len(sys.argv) > 1 else 10
runner = get_runner("icarus")
runner.build(sources=[here / "sample_module.sv"], hdl_toplevel="sample_module",
             build_dir=here / "sim_build", always=True)
crashed = 0
for i in range(runs):
    try:
        runner.test(hdl_toplevel="sample_module", test_module="issue_5094",
                    test_dir=here, build_dir=here / "sim_build")
    except SystemExit as e:
        crashed += 1
        print(f"run {i}: simulator exited with {e.code}")
print(f"CRASHED {crashed}/{runs}")
sys.exit(1 if crashed else 0)
