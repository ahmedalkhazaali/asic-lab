import random
from collections import deque
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge
from cocotb_tools.runner import get_runner

N = 2000


async def reset(dut):
    dut.wrst.value = dut.rrst.value = 1
    dut.wr_en.value = dut.rd_en.value = 0
    await ClockCycles(dut.wclk, 3)
    await ClockCycles(dut.rclk, 3)
    dut.wrst.value = dut.rrst.value = 0


async def writer(dut, sent, rate):
    for _ in range(N):
        while True:
            await FallingEdge(dut.wclk)
            wr, din = random.random() < rate, random.getrandbits(len(dut.din))
            dut.wr_en.value, dut.din.value = wr, din
            if wr and not dut.full.value:  # full is stable until the next edge
                sent.append(din)
                break
    await FallingEdge(dut.wclk)
    dut.wr_en.value = 0


async def reader(dut, sent, rate):
    for _ in range(N):
        while True:
            await FallingEdge(dut.rclk)
            rd = random.random() < rate
            dut.rd_en.value = rd
            if rd and not dut.empty.value:
                assert dut.dout.value == sent.popleft()
                break


@cocotb.test()
@cocotb.parametrize(wper=[10, 37], rper=[10, 23], wrate=[0.3, 1.0], rrate=[0.3, 1.0])
async def stream(dut, wper, rper, wrate, rrate):
    """Every word comes out once, in order, at any clock ratio."""
    cocotb.start_soon(Clock(dut.wclk, wper, "ns").start())
    cocotb.start_soon(Clock(dut.rclk, rper, "ns").start())
    await reset(dut)
    sent = deque()
    cocotb.start_soon(writer(dut, sent, wrate))
    await reader(dut, sent, rrate)


@cocotb.test()
async def fill_reset_fill(dut):
    """Holds exactly 2**AW words; resetting both sides empties it."""
    cocotb.start_soon(Clock(dut.wclk, 10, "ns").start())
    cocotb.start_soon(Clock(dut.rclk, 23, "ns").start())

    async def fill():
        words = deque()
        await FallingEdge(dut.wclk)
        while not dut.full.value:
            words.append(random.getrandbits(len(dut.din)))
            dut.wr_en.value, dut.din.value = 1, words[-1]
            await FallingEdge(dut.wclk)
        dut.wr_en.value = 0
        return words

    await reset(dut)
    await fill()
    await reset(dut)
    assert dut.empty.value and not dut.full.value
    sent = await fill()
    assert len(sent) == 2**dut.AW.value.to_unsigned()
    await ClockCycles(dut.rclk, 3, rising=False)
    dut.rd_en.value = 1
    while not dut.empty.value:
        assert dut.dout.value == sent.popleft()
        await FallingEdge(dut.rclk)
    assert not sent, "empty with words left"


def test_async_fifo(tmp_path):
    here = Path(__file__).parent
    runner = get_runner("icarus")
    runner.build(
        sources=[here / "async_fifo.sv"],
        hdl_toplevel="async_fifo",
        timescale=("1ns", "1ps"),
        build_dir=tmp_path,
    )
    runner.test(hdl_toplevel="async_fifo", test_module="test_async_fifo", test_dir=here)
