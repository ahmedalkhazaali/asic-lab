"""UVM-structured testbench in Python (pyuvm): overlapping reads and writes, AW and W in any order, stalled responses."""

import random
from collections import Counter, deque
from pathlib import Path

import cocotb
import pyuvm
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge
from cocotb_tools.runner import get_runner
from pyuvm import (
    uvm_analysis_port,
    uvm_driver,
    uvm_env,
    uvm_monitor,
    uvm_sequence,
    uvm_sequence_item,
    uvm_sequencer,
    uvm_subscriber,
    uvm_test,
)

N = 2000
REGS = 4


class Request(uvm_sequence_item):
    """One write (address, data, strobes) or read (address only)."""

    def __init__(self, name, reg=None, strb=None):
        super().__init__(name)
        self.addr = 4 * (random.randrange(REGS) if reg is None else reg)
        self.data = random.getrandbits(32)
        self.strb = random.getrandbits(4) if strb is None else strb
        self.gaps = random.choices([0, 1, 2, 5], [6, 2, 1, 1], k=2)  # idle cycles before AW (or AR) and W


class Requests(uvm_sequence):
    def __init__(self, name, fill=False):
        super().__init__(name)
        self.items = [(reg, 15) for reg in range(REGS)] if fill else [(None, None)] * N

    async def body(self):
        for reg, strb in self.items:
            req = Request("req", reg, strb)
            await self.start_item(req)
            await self.finish_item(req)


class Driver(uvm_driver):
    """Holds each valid until its ready. Payloads are junk while valid is low."""

    async def send(self, channel, gap, **payload):
        dut = cocotb.top
        valid, ready = getattr(dut, f"s_axil_{channel}valid"), getattr(dut, f"s_axil_{channel}ready")
        if gap:
            await ClockCycles(dut.clk, gap)
        valid.value = 1
        for name, value in payload.items():
            getattr(dut, f"s_axil_{name}").value = value
        await RisingEdge(dut.clk)
        while not ready.value:
            await RisingEdge(dut.clk)
        valid.value = 0
        for name in payload:
            sig = getattr(dut, f"s_axil_{name}")
            sig.value = random.getrandbits(len(sig))


class WriteDriver(Driver):
    async def run_phase(self):
        while True:
            req = await self.seq_item_port.get_next_item()
            aw = cocotb.start_soon(self.send("aw", req.gaps[0], awaddr=req.addr))
            await self.send("w", req.gaps[1], wdata=req.data, wstrb=req.strb)
            await aw
            self.seq_item_port.item_done()


class ReadDriver(Driver):
    async def run_phase(self):
        while True:
            req = await self.seq_item_port.get_next_item()
            await self.send("ar", req.gaps[0], araddr=req.addr)
            self.seq_item_port.item_done()


class Monitor(uvm_monitor):
    """Publishes the bus once per clock, as a dict of the values the DUT sees at the edge."""

    def build_phase(self):
        self.ap = uvm_analysis_port("ap", self)

    async def run_phase(self):
        dut = cocotb.top
        names = "awvalid awready awaddr wvalid wready wdata wstrb bvalid bready arvalid arready araddr rvalid rready rdata"
        while True:
            await RisingEdge(dut.clk)
            if not dut.rst.value:
                bus = {n: getattr(dut, f"s_axil_{n}").value for n in names.split()}
                self.ap.write({n: int(v) if v.is_resolvable else None for n, v in bus.items()})


class Scoreboard(uvm_subscriber):
    """A model of the registers. Every request gets one response, held until taken."""

    def build_phase(self):
        self.regs = [None] * REGS
        self.reads = deque()  # data owed
        self.writes = 0  # responses owed
        self.checked = Counter()
        self.prev = None

    def write(self, bus):
        prev, self.prev = self.prev, bus
        if prev and prev["bvalid"] and not prev["bready"]:
            assert bus["bvalid"], "bvalid dropped before bready"
        if prev and prev["rvalid"] and not prev["rready"]:
            assert bus["rvalid"] and bus["rdata"] == prev["rdata"], "read response changed before rready"

        if bus["bvalid"] and bus["bready"]:
            assert self.writes, "write response without a write"
            self.writes -= 1
            self.checked["write"] += 1
        if bus["rvalid"] and bus["rready"]:
            assert self.reads, "read response without a read"
            want = self.reads.popleft()
            assert bus["rdata"] == want, f"read {bus['rdata']}, expected {want}"
            self.checked["read"] += 1
        # A read taken in the same cycle as a write returns the old value.
        if bus["arvalid"] and bus["arready"]:
            self.reads.append(self.regs[bus["araddr"] >> 2])
        assert (bus["awvalid"] and bus["awready"]) == (bus["wvalid"] and bus["wready"]), "took an address without its data"
        if bus["awvalid"] and bus["awready"]:
            mask = sum(0xFF << 8 * i for i in range(4) if bus["wstrb"] >> i & 1)
            reg = bus["awaddr"] >> 2
            self.regs[reg] = (self.regs[reg] or 0) & ~mask | bus["wdata"] & mask
            self.writes += 1

    def check_phase(self):
        assert not self.writes and not self.reads, "a request never got its response"
        assert self.checked == {"write": N + REGS, "read": N}, self.checked


class Coverage(uvm_subscriber):
    BINS = (
        [f"strobe {s:04b}" for s in range(16)]
        + [f"{kind} reg {r}" for kind in ("write", "read") for r in range(REGS)]
        + ["address first", "data first", "write response stalled", "read response stalled"]
        + ["write waits for a response", "read and write one register in one cycle"]
    )

    def build_phase(self):
        self.hits = Counter()

    def write(self, bus):
        aw, ar = bus["awvalid"] and bus["awready"], bus["arvalid"] and bus["arready"]
        if aw:
            self.hits[f"strobe {bus['wstrb']:04b}"] += 1
            self.hits[f"write reg {bus['awaddr'] >> 2}"] += 1
        if ar:
            self.hits[f"read reg {bus['araddr'] >> 2}"] += 1
        self.hits["address first"] += bus["awvalid"] and not bus["wvalid"]
        self.hits["data first"] += bus["wvalid"] and not bus["awvalid"]
        self.hits["write response stalled"] += bus["bvalid"] and not bus["bready"]
        self.hits["read response stalled"] += bus["rvalid"] and not bus["rready"]
        self.hits["write waits for a response"] += bool(bus["awvalid"] and bus["wvalid"] and bus["bvalid"] and not bus["bready"])
        self.hits["read and write one register in one cycle"] += bool(aw and ar and bus["awaddr"] >> 2 == bus["araddr"] >> 2)

    def report_phase(self):
        for name in self.BINS:
            self.logger.info(f"{name:42} {self.hits[name]}")

    def check_phase(self):
        missed = [name for name in self.BINS if not self.hits[name]]
        assert not missed, f"never hit: {missed}"


class Env(uvm_env):
    def build_phase(self):
        self.write_seqr, self.read_seqr = uvm_sequencer("write_seqr", self), uvm_sequencer("read_seqr", self)
        self.write_driver, self.read_driver = WriteDriver("write_driver", self), ReadDriver("read_driver", self)
        self.monitor = Monitor("monitor", self)
        self.scoreboard, self.coverage = Scoreboard("scoreboard", self), Coverage("coverage", self)

    def connect_phase(self):
        self.write_driver.seq_item_port.connect(self.write_seqr.seq_item_export)
        self.read_driver.seq_item_port.connect(self.read_seqr.seq_item_export)
        self.monitor.ap.connect(self.scoreboard.analysis_export)
        self.monitor.ap.connect(self.coverage.analysis_export)


async def random_ready(ready):
    """Takes responses at a rate that changes now and then."""
    while True:
        rate = random.choice([0.1, 0.5, 1.0])
        for _ in range(50):
            ready.value = random.random() < rate
            await RisingEdge(cocotb.top.clk)


@pyuvm.test(timeout_time=1, timeout_unit="ms")
class RandomTraffic(uvm_test):
    def build_phase(self):
        self.env = Env("env", self)

    async def run_phase(self):
        self.raise_objection()
        dut = cocotb.top
        for name in "awvalid", "wvalid", "arvalid", "bready", "rready":
            getattr(dut, f"s_axil_{name}").value = 0
        dut.rst.value = 1
        cocotb.start_soon(Clock(dut.clk, 10, "ns").start())
        await ClockCycles(dut.clk, 2)
        dut.rst.value = 0
        cocotb.start_soon(random_ready(dut.s_axil_bready))
        cocotb.start_soon(random_ready(dut.s_axil_rready))

        await Requests("fill", fill=True).start(self.env.write_seqr)  # registers power up unknown
        writes = cocotb.start_soon(Requests("writes").start(self.env.write_seqr))
        await Requests("reads").start(self.env.read_seqr)
        await writes
        await ClockCycles(dut.clk, 200)
        self.drop_objection()


def test_axil_regs_uvm(tmp_path):
    here = Path(__file__).parent
    runner = get_runner("icarus")
    runner.build(
        sources=[here / "axil_regs.sv"],
        hdl_toplevel="axil_regs",
        timescale=("1ns", "1ps"),
        build_dir=tmp_path,
    )
    runner.test(hdl_toplevel="axil_regs", test_module="test_axil_regs_uvm", test_dir=here)
