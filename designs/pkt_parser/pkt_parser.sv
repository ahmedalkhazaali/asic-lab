// Packet header parser: Ethernet II, one 802.1Q tag, IPv4 (with options and checksum), TCP/UDP ports.
module pkt_parser (
    input  logic        clk,
    input  logic        rst,
    input  logic        s_valid,
    input  logic        s_last,
    input  logic [ 7:0] s_data,
    output logic        s_ready,    // low for one cycle after each packet, while its result is out
    output logic        m_valid,    // one cycle per packet
    output logic        truncated,  // the packet ended inside a header it needed
    output logic        vlan,
    output logic        ipv4,       // a complete IPv4 header with version 4 and IHL >= 5
    output logic        csum_ok,    // the IPv4 header checksum is right
    output logic        fragment,   // any IPv4 fragment, the first one included
    output logic        l4,         // TCP or UDP, first fragment, both ports present
    output logic [47:0] dst_mac,
    output logic [47:0] src_mac,
    output logic [11:0] vlan_id,
    output logic [15:0] ethertype,
    output logic [ 7:0] proto,
    output logic [31:0] src_ip,
    output logic [31:0] dst_ip,
    output logic [15:0] src_port,
    output logic [15:0] dst_port
);
  logic [15:0] len;  // bytes so far
  logic [ 3:0] ver, ihl;
  logic        more;  // more fragments follow
  logic [12:0] frag;
  logic [20:0] sum;  // ones' complement sum of the IPv4 header, up to 30 words

  // verilator coverage_off
  // (constant bits: l3 is 14 or 18, hl a multiple of 4)
  wire  [15:0] l3 = vlan ? 16'd18 : 16'd14;  // where the IPv4 header starts
  wire  [15:0] hl = {10'b0, ihl, 2'b0};  // IPv4 header bytes
  // verilator coverage_on
  wire  [15:0] r = len - l3;  // offset in the IPv4 header (wraps high before it)
  wire  [15:0] r4 = r - hl;  // offset in the TCP/UDP header
  wire         hdr_ok = ver == 4'd4 && ihl >= 4'd5;
  wire         ports = (proto == 8'd6 || proto == 8'd17) && frag == 0;
  wire         take = s_valid && s_ready;

  always_ff @(posedge clk) begin
    if (rst || m_valid) begin
      m_valid <= 0;
      len <= 0;
      vlan <= 0;
      ver <= 0;
      ihl <= 0;
      more <= 0;
      frag <= 0;
      sum <= 0;
    end else if (take) begin
      m_valid <= s_last;
      if (len != 16'hffff) len <= len + 1;
      if (len < 6) dst_mac <= {dst_mac[39:0], s_data};
      else if (len < 12) src_mac <= {src_mac[39:0], s_data};
      else if (len < 14) ethertype <= {ethertype[7:0], s_data};
      else if (vlan && len < 16) vlan_id <= {vlan_id[3:0], s_data};
      else if (vlan && len < 18) ethertype <= {ethertype[7:0], s_data};
      if (len == 13 && {ethertype[7:0], s_data} == 16'h8100) vlan <= 1;
      if (r == 0) {ver, ihl} <= s_data;
      if (r == 6) {more, frag[12:8]} <= s_data[5:0];
      if (r == 7) frag[7:0] <= s_data;
      if (r == 9) proto <= s_data;
      if (r >= 12 && r < 16) src_ip <= {src_ip[23:0], s_data};
      if (r >= 16 && r < 20) dst_ip <= {dst_ip[23:0], s_data};
      if (r == 0 || r < hl) sum <= sum + (r[0] ? {13'b0, s_data} : {5'b0, s_data, 8'b0});
      if (hdr_ok && r4 < 2) src_port <= {src_port[7:0], s_data};
      if (hdr_ok && r4 >= 2 && r4 < 4) dst_port <= {dst_port[7:0], s_data};
    end
  end

  // One fold is exact here: sum < 2^21, so a carry out of it leaves at most 0x1d, never 0xffff.
  assign csum_ok = {1'b0, sum[15:0]} + {12'b0, sum[20:16]} == 17'h0ffff;

  wire eth_ok = len >= l3;
  wire is_ip = ethertype == 16'h0800;
  assign ipv4 = eth_ok && is_ip && hdr_ok && len >= l3 + hl;
  assign fragment = ipv4 && (more || frag != 0);
  assign l4 = ipv4 && ports && len >= l3 + hl + 4;
  assign truncated = !eth_ok || is_ip && (len < l3 + 20 || hdr_ok && len < l3 + hl)
                     || ipv4 && ports && len < l3 + hl + 4;
  assign s_ready = !m_valid;
endmodule
