import os
import random
from pathlib import Path

import cocotb
import pytest
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge
from cocotb_tools.runner import get_runner

CPB = int(os.environ.get("CPB", "16"))


async def reset(dut):
    cocotb.start_soon(Clock(dut.clk, 10).start())
    dut.rst.value = 1
    dut.tx_valid.value = 0
    dut.rx.value = 1
    await ClockCycles(dut.clk, 3)
    await FallingEdge(dut.clk)
    dut.rst.value = 0


async def drive_rx(dut, bits):
    for bit in bits:
        dut.rx.value = bit
        await ClockCycles(dut.clk, CPB)
    dut.rx.value = 1


async def received(dut, cycles):
    """rx outputs from each rx_valid pulse in the next `cycles` clocks."""
    out = []
    for _ in range(cycles):
        await FallingEdge(dut.clk)
        if dut.rx_valid.value:
            out.append((int(dut.rx_data.value), int(dut.rx_err.value)))
    return out


@cocotb.test()
async def loopback(dut):
    """Random bytes with random gaps, tx wired to rx."""
    await reset(dut)

    async def wire():
        while True:
            await FallingEdge(dut.clk)
            dut.rx.value = dut.tx.value

    cocotb.start_soon(wire())
    sent = [random.getrandbits(8) for _ in range(40)]
    got = cocotb.start_soon(received(dut, 40 * 12 * CPB))
    for byte in sent:
        while not dut.tx_ready.value:
            await FallingEdge(dut.clk)
        await ClockCycles(dut.clk, random.choice([0, 0, 1, CPB * 3]), rising=False)
        dut.tx_valid.value, dut.tx_data.value = 1, byte
        await FallingEdge(dut.clk)
        dut.tx_valid.value = 0
    assert await got == [(b, 0) for b in sent]


@cocotb.test()
async def bad_frames(dut):
    """A low stop bit flags rx_err; a short low glitch is ignored."""
    await reset(dut)
    got = cocotb.start_soon(received(dut, 30 * CPB))
    await drive_rx(dut, [0, 0, 1, 0, 1, 0, 0, 1, 1, 0])  # 0xCA, stop bit low
    await ClockCycles(dut.clk, 2 * CPB)
    dut.rx.value = 0
    await ClockCycles(dut.clk, max(1, CPB // 2 - 1))
    dut.rx.value = 1
    assert await got == [(0xCA, 1)]


@pytest.mark.parametrize("cpb", [4, 7, 16])
def test_uart(cpb, tmp_path):
    here = Path(__file__).parent
    runner = get_runner("icarus")
    runner.build(
        sources=[here / "uart.sv"],
        hdl_toplevel="uart",
        parameters={"CLKS_PER_BIT": cpb},
        build_dir=tmp_path,
    )
    runner.test(
        hdl_toplevel="uart",
        test_module="test_uart",
        test_dir=here,
        extra_env={"CPB": str(cpb)},
    )
