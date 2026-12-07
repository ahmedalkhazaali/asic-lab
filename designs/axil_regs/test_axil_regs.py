import random
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles
from cocotb_tools.runner import get_runner
from cocotbext.axi import AxiLiteBus, AxiLiteMaster


@cocotb.test()
async def random_access(dut):
    """Random byte writes and reads against a byte-array model."""
    cocotb.start_soon(Clock(dut.clk, 10, "ns").start())
    axil = AxiLiteMaster(AxiLiteBus.from_prefix(dut, "s_axil"), dut.clk, dut.rst)
    dut.rst.value = 1
    await ClockCycles(dut.clk, 2)
    dut.rst.value = 0

    model = bytearray(2 ** len(dut.s_axil_awaddr))
    for addr in range(0, len(model), 4):  # registers power up unknown
        await axil.write(addr, bytes(4))
    for _ in range(500):
        addr = random.randrange(len(model))
        n = random.randint(1, 4 - addr % 4)  # stay inside one register
        if random.random() < 0.5:
            data = random.randbytes(n)
            await axil.write(addr, data)
            model[addr : addr + n] = data
        else:
            assert (await axil.read(addr, n)).data == model[addr : addr + n]


def test_axil_regs(tmp_path):
    here = Path(__file__).parent
    runner = get_runner("icarus")
    runner.build(
        sources=[here / "axil_regs.sv"],
        hdl_toplevel="axil_regs",
        timescale=("1ns", "1ps"),
        build_dir=tmp_path,
    )
    runner.test(hdl_toplevel="axil_regs", test_module="test_axil_regs", test_dir=here)
