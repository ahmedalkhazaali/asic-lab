"""Hash quality: the spread over one switch, and over two in series, where the same hash twice is useless."""

import itertools
import random
import struct
import zlib
from collections import Counter
from pathlib import Path

import cocotb
import pytest
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge
from cocotb_tools.runner import get_runner

# Chi-square, 99.9% quantile, by degrees of freedom. A random assignment of flows stays below it 999 times in 1000.
LIMIT = {1: 10.83, 2: 13.82, 3: 16.27, 4: 18.47, 5: 20.52, 6: 22.46, 7: 24.32}


def key(src, dst, sport, dport=443, proto=17):
    return struct.pack(">IIBHH", src, dst, proto, sport, dport)


def output(key, outputs, tier, seed=0):
    """The output SPEC.md gives for a flow key. The switch has no seed: that is to show it would not help."""
    crc = zlib.crc32(key, seed)
    return ((crc << 8 * tier | crc >> 32 - 8 * tier) >> 16 & 0xFFFF) * outputs >> 16


def chi_square(ports, outputs):
    mean = len(ports) / outputs
    counts = Counter(ports)
    return sum((counts[n] - mean) ** 2 / mean for n in range(outputs))


A, B = 0x0A000001, 0x0A010001
FLOWS = {
    "random": [random.Random(1).randbytes(13 * 4096)[13 * i :][:13] for i in range(4096)],
    "source port + 1": [key(A, B, 49152 + i) for i in range(4096)],
    "source port + 2": [key(A, B, 32768 + 2 * i) for i in range(4096)],
    "source IP + 1": [key(A + i, B, 50000) for i in range(4096)],
    "destination IP + 1": [key(A, B + i, 50000) for i in range(4096)],
    "both IPs + 1": [key(A + i, B + i, 4789, 4789) for i in range(4096)],
    "64 sources x 64 destinations": [key(A + i // 64, B + i % 64, 50000) for i in range(4096)],
    "64 sources x 64 ports": [key(A + i // 64, B, 49152 + i % 64) for i in range(4096)],
}


@pytest.mark.parametrize("tier", range(4))
@pytest.mark.parametrize("outputs", range(2, 9))
@pytest.mark.parametrize("flows", FLOWS)
def test_spread(flows, outputs, tier):
    """One switch spreads flows about as evenly as random assignment would, or better."""
    ports = [output(k, outputs, tier) for k in FLOWS[flows]]
    assert chi_square(ports, outputs) < LIMIT[outputs - 1]


def second_switch(flows, outputs, tiers, seed=0):
    """Per output of the first switch, where its flows leave the second."""
    for port in range(outputs):
        yield [output(k, outputs, tiers[1], seed) for k in FLOWS[flows] if output(k, outputs, tiers[0]) == port]


@pytest.mark.parametrize("outputs", range(2, 9))
def test_seed_does_not_help(outputs):
    """With another CRC seed in the second switch, 2, 4 or 8 outputs are as bad as before, and the rest still uneven."""
    for seed in [random.Random(n).getrandbits(32) for n in range(20)]:
        groups = [Counter(ports) for ports in second_switch("random", outputs, (0, 0), seed)]
        if outputs in (2, 4, 8):
            assert all(len(g) == 1 for g in groups)
        else:
            assert max(max(g.values()) * outputs / sum(g.values()) for g in groups) > 1.5


@pytest.mark.parametrize("outputs", range(2, 9))
def test_tiers(outputs):
    """Between any two tiers, the second spreads as evenly as random, or for 5 to 7 outputs within 1.8 times."""
    for flows in FLOWS:
        for tiers in itertools.permutations(range(4), 2):
            for ports in second_switch(flows, outputs, tiers):
                if outputs in (5, 6, 7):
                    assert max(Counter(ports).values()) < 1.8 * len(ports) / outputs
                else:
                    assert chi_square(ports, outputs) < LIMIT[outputs - 1]


def packet(key):
    """A minimal Ethernet, IPv4, UDP packet of this flow."""
    ip = bytearray(struct.pack(">BBHHHBBH8s", 0x45, 0, 28, 0, 0, 64, key[8], 0, key[:8]))
    total = sum(struct.unpack(">10H", ip))
    total = (total & 0xFFFF) + (total >> 16)
    ip[10:12] = struct.pack(">H", ~total & 0xFFFF)
    return bytes(12) + b"\x08\x00" + ip + key[9:] + bytes(4)


@cocotb.test()
async def series(dut):
    """Every flow leaves both switches where the model says. In the same tier, all leave the second on one output."""
    tier, outputs = dut.TIER.value.to_unsigned(), dut.NE.value.to_unsigned()
    flows = random.Random(2).sample(FLOWS["random"], 1000)
    flows = [k[:8] + b"\x11" + k[9:] for k in flows]  # UDP
    first = [output(k, outputs, 0) for k in flows]
    second = [output(k, outputs, tier) for k, port in zip(flows, first) if port == 0]

    cocotb.start_soon(Clock(dut.clk, 10).start())
    dut.rst.value, dut.s_valid.value = 1, 0
    await ClockCycles(dut.clk, 2)
    await FallingEdge(dut.clk)
    dut.rst.value = 0

    seen = {"a": Counter(), "b": Counter()}

    async def watch(name):
        valid, last = getattr(dut, f"{name}_valid"), getattr(dut, f"{name}_last")
        while True:
            await FallingEdge(dut.clk)
            for n in range(outputs):
                # Every output always takes, but a's link to the second switch: count its packets there.
                if valid.value[n] and last.value[n] and (name, n) != ("a", 0):
                    seen[name][n] += 1

    cocotb.start_soon(watch("a"))
    cocotb.start_soon(watch("b"))
    for k in flows:
        data = packet(k)
        for i, byte in enumerate(data):
            dut.s_valid.value, dut.s_data.value, dut.s_last.value = 1, byte, i == len(data) - 1
            await FallingEdge(dut.clk)
        dut.s_valid.value = 0
        while not dut.s_ready.value:
            await FallingEdge(dut.clk)
    await ClockCycles(dut.clk, 1000)

    assert seen["a"] == Counter(n for n in first if n != 0)
    assert seen["b"] == Counter(second)
    dut._log.info(f"second switch: {dict(sorted(seen['b'].items()))}, chi-square {chi_square(second, outputs):.1f}")
    if tier == 0:
        assert len(seen["b"]) == 1
    else:
        assert chi_square(second, outputs) < LIMIT[outputs - 1]


@pytest.mark.parametrize("tier", [0, 1])
def test_series(tier, tmp_path):
    here = Path(__file__).parent
    blocks = ["packet_fifo", "packet_mux", "pkt_parser", "rr_arbiter", "skid_buffer"]
    runner = get_runner("icarus")
    runner.build(
        sources=[here / "series.sv", here / "ecmp_switch.sv"] + [here.parent / b / f"{b}.sv" for b in blocks],
        hdl_toplevel="series",
        parameters={"TIER": tier},
        build_dir=tmp_path,
    )
    runner.test(hdl_toplevel="series", test_module="test_series", test_dir=here)
