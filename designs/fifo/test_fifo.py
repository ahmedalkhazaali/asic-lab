import random
from collections import deque
from pathlib import Path

import cocotb
import pytest
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge
from cocotb_tools.runner import get_runner


@cocotb.test()
async def random_traffic(dut):
    """Random reads and writes against a queue model."""
    cocotb.start_soon(Clock(dut.clk, 10).start())
    dut.rst.value = 1
    dut.wr_en.value = 0
    dut.rd_en.value = 0
    await FallingEdge(dut.clk)
    dut.rst.value = 0

    depth = 2 ** (len(dut.count) - 1)
    model = deque()
    seen = set()
    for i in range(5000):
        if i % 100 == 0:
            bias = random.random()  # swing between filling and draining
        await FallingEdge(dut.clk)
        assert dut.count.value == len(model)
        assert dut.full.value == (len(model) == depth)
        assert dut.empty.value == (not model)
        if model:
            assert dut.dout.value == model[0]
        seen.add(len(model))

        wr, rd = random.random() < bias, random.random() > bias
        din = random.getrandbits(len(dut.din))
        dut.wr_en.value, dut.rd_en.value, dut.din.value = wr, rd, din
        push = wr and len(model) < depth  # full blocks writes, even with a read
        if rd and model:
            model.popleft()
        if push:
            model.append(din)

    assert {0, depth} <= seen, "never hit empty and full"


@pytest.mark.parametrize("aw", [1, 4])
def test_fifo(aw, tmp_path):
    here = Path(__file__).parent
    runner = get_runner("icarus")
    runner.build(
        sources=[here / "fifo.sv"],
        hdl_toplevel="fifo",
        parameters={"AW": aw},
        build_dir=tmp_path,
    )
    runner.test(hdl_toplevel="fifo", test_module="test_fifo", test_dir=here)
