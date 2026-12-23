# ecmp_switch

Spreads Ethernet traffic over several equal-cost uplinks (ECMP). Packets arrive on `NI` ports, are parsed and checked, and leave on one of `NE` ports chosen by a hash of their flow, so one flow always takes the same uplink. Packets are forwarded unmodified.

```
             per input                                      per output
s ──┬─> pkt_parser ─> flow key ─> CRC-32 ─> port ─┐
    │                                             v commit or drop
    └─────────────────────────────────> packet_fifo x NE ──> packet_mux (rr_arbiter, skid_buffer) ─> m
```

## Parameters

| Name | Meaning | Default | Range |
|---|---|---|---|
| `NI` | input ports | 2 | 1 and up |
| `NE` | output ports | 4 | 1 to 256, any number |
| `AW` | each queue holds 2^`AW` bytes | 11 | 2 and up |
| `TIER` | which hash bits pick the output, see [Switches in series](#switches-in-series) | 0 | 0 to 3 |

There is one queue per input and output pair, `NI * NE` in all, so a stalled output never blocks traffic to another one.

## Interfaces

One clock, synchronous active-high reset. Both sides are AXI-Stream, one byte per beat, `last` on the final byte. Inputs carry Ethernet frames from the destination MAC on, without preamble or FCS. No output depends combinationally on an input.

- **Input.** `s_ready` drops for exactly three cycles after each packet, while it is classified, and never for any other reason: a MAC can't be paused, so congestion causes drops, not backpressure. Ethernet's gap (at least 20 byte times of preamble and idle) covers the three cycles.
- **Output.** `m_ready` may stall at any time.
- **Counters.** Per input, 32 bits, wrapping: `n_sent`, `n_bad`, `n_full`.

## Guarantees

1. **Whole packets.** Everything that leaves an output is a complete, unmodified packet. Packets are never interleaved, cut short or duplicated.
2. **Drops.** A packet is dropped, whole, only if
   - it is *bad*: it ends inside a header it needs, or its EtherType is IPv4 and the version, IHL or header checksum is wrong; or
   - it *doesn't fit*: its queue filled up while it was arriving. A packet longer than 2^`AW` bytes never fits.
3. **Accounting.** Each packet adds one to exactly one counter of its input: `n_bad` if it is bad, otherwise `n_full` or `n_sent`.
4. **Flow order.** Packets of one flow that arrive on one input all leave on the same output, in the order they arrived.
5. **Fairness.** Once a packet is at the head of its queue, at most `NI - 1` other packets leave its output before it.
6. **Latency.** Packets are stored in full before they are forwarded, since a drop is only known at the end.

Outputs send one byte per cycle within a packet and are idle for one cycle between packets.

Reset empties the queues and clears the counters, and packets inside are lost. Reset the sources as well: the rest of a packet they were sending would be taken for a new one.

## Flows

| Packet | Flow key |
|---|---|
| IPv4, TCP or UDP, not a fragment | source and destination IP, protocol, source and destination port |
| Any other IPv4 | source and destination IP, protocol |
| Not IPv4 | source and destination MAC |

Only the first fragment of a datagram carries the ports. If it were hashed with them it could overtake the rest, so no fragment is. Guarantee 4 is per key: a connection that sends both whole and fragmented datagrams can use two outputs. A VLAN tag (one 802.1Q tag) is parsed but is not part of the key.

The output is `(hash * NE) >> 16`, where `hash` is the top 16 bits of `crc` rotated left by 8 * `TIER`, and `crc` is the CRC-32 (IEEE 802.3) of the 13-byte key: the fields above in that order, in network byte order, with zeros for ports that aren't used and a zero byte after the MAC addresses. This works for any `NE`, not only powers of two.

## Switches in series

If two switches in a row pick with the same hash, the second undoes the spreading: all flows it gets from one output of the first have similar hashes, so with 2, 4 or 8 outputs each they all leave it on one output (hash polarization).

Another CRC seed is not the fix. CRC is linear, so a new seed XORs every hash with the same constant. With 2, 4 or 8 outputs that only renames the outputs. With 3, 5, 6 or 7 it does move some flows, but with each of 300 random seeds tried, some output still got at least 1.5 times its share of the flows from one output of the first switch.

Give each switch on a path its own `TIER` instead. It picks the output from other bits of the CRC, which costs only wires. [`test_series.py`](test_series.py) runs two switches in series both ways, and measures the hash for 2 to 8 outputs on 4096 flows, random or counting up in addresses and ports:

- One switch: no less even than random assignment (chi-square below its 99.9% quantile).
- Two switches with different tiers: the same with 2, 3, 4 or 8 outputs. With 5, 6 or 7, flows that count up can be less even: the busiest output got up to 1.76 times its share.

## Not included

- IPv6 and double-tagged packets are hashed by MAC address.
- TTL is not decremented and no routes are looked up.
- The IPv4 total length is not compared with the bytes received.
- Flows are balanced by count, not by bytes: one heavy flow stays on one uplink.
