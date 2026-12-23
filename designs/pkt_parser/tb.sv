// Random packets through pkt_parser, each one checked against the C model (ref_model.c) over DPI-C.
module tb;
  import "DPI-C" function void ref_parse(
    input byte unsigned pkt[], input int len, output byte unsigned flags,
    output longint unsigned dst_mac, output longint unsigned src_mac,
    output shortint unsigned vlan_id, output shortint unsigned ethertype, output byte unsigned proto,
    output int unsigned src_ip, output int unsigned dst_ip,
    output shortint unsigned src_port, output shortint unsigned dst_port);

  localparam int N = 20000;
  localparam int TRUNC = 0, VLAN = 1, IPV4 = 2, CSUM = 3, L4 = 4, ETH = 5, FRAGMENT = 6;  // ref_parse flag bits

  logic clk = 0, rst = 1, s_valid = 0, s_last = 0;
  logic [7:0] s_data = 0;
  logic s_ready, m_valid, truncated, vlan, ipv4, csum_ok, fragment, l4;
  logic [47:0] dst_mac, src_mac;
  logic [11:0] vlan_id;
  logic [15:0] ethertype, src_port, dst_port;
  logic [7:0] proto;
  logic [31:0] src_ip, dst_ip;

  pkt_parser dut (.*);
  always #5 clk = ~clk;

  byte unsigned stream[$];  // bytes of packets sent but not yet checked
  int lens[$];
  int checked = 0, mismatches = 0;
  int hits[string];

  // Ethernet, maybe a VLAN tag, maybe IPv4 (good or bad version, IHL, checksum), a payload; maybe cut short.
  function automatic void make_packet(ref byte unsigned p[$]);
    bit [15:0] etype;
    int ver, ihl, hl, cut;
    byte unsigned ip[];
    p = {};
    repeat (12) p.push_back(8'($urandom));
    if ($urandom_range(9) < 3) p = {p, 8'h81, 8'h00, 8'($urandom), 8'($urandom)};
    case ($urandom_range(9))
      0, 1, 2, 3, 4, 5: etype = 16'h0800;
      6: etype = 16'h86dd;
      7: etype = 16'h0806;
      default: etype = 16'($urandom);
    endcase
    p = {p, etype[15:8], etype[7:0]};
    if (etype == 16'h0800) begin
      ver = $urandom_range(19) == 0 ? $urandom_range(15) : 4;
      ihl = $urandom_range(9) < 6 ? 5 : $urandom_range(9) == 0 ? $urandom_range(4) : $urandom_range(15, 6);
      hl  = ihl < 5 ? 20 : ihl * 4;
      ip  = new[hl];
      foreach (ip[i]) ip[i] = 8'($urandom);
      ip[0] = 8'(ver << 4 | ihl);
      if ($urandom_range(4) != 0) ip[6] &= 8'he0;  // most packets are not fragments
      if ($urandom_range(4) != 0) ip[7] = 0;
      case ($urandom_range(9))
        0, 1, 2, 3: ip[9] = 6;
        4, 5, 6, 7: ip[9] = 17;
        8: ip[9] = 1;
        default: ;
      endcase
      if (ihl >= 5 && $urandom_range(4) != 0) begin  // a correct checksum
        int unsigned sum = 0;
        ip[10] = 0;
        ip[11] = 0;
        for (int i = 0; i < hl; i += 2) sum += 32'({ip[i], ip[i+1]});
        while (sum >> 16 != 0) sum = (sum & 32'hffff) + (sum >> 16);
        {ip[10], ip[11]} = ~16'(sum);
      end
      foreach (ip[i]) p.push_back(ip[i]);
    end
    repeat ($urandom_range(99) == 0 ? $urandom_range(1500) : $urandom_range(40)) p.push_back(8'($urandom));
    if ($urandom_range(3) == 0) begin
      cut = $urandom_range(p.size(), 1);
      while (p.size() > cut) void'(p.pop_back());
    end
  endfunction

  task automatic send(byte unsigned p[$], input bit last = 1);
    foreach (p[i]) begin
      while ($urandom_range(3) == 0) @(posedge clk);
      s_valid <= 1;
      s_data  <= p[i];
      s_last  <= last && i == p.size() - 1;
      @(posedge clk iff s_ready);
      s_valid <= 0;
      s_last  <= 0;
    end
  endtask

  // Compares the parser with the C model on the oldest packet, field by field where the field exists.
  always @(posedge clk) begin
    if (m_valid) begin
      byte unsigned p[];
      byte unsigned f, pr;
      longint unsigned dm, sm;
      shortint unsigned vid, et, sp, dp;
      int unsigned si, di;
      bit bad;
      p = new[lens.pop_front()];
      foreach (p[i]) p[i] = stream.pop_front();
      ref_parse(p, p.size(), f, dm, sm, vid, et, pr, si, di, sp, dp);
      bad = {truncated, vlan, ipv4, fragment, l4} != {f[TRUNC], f[VLAN], f[IPV4], f[FRAGMENT], f[L4]};
      if (f[ETH]) bad |= dst_mac != dm[47:0] || src_mac != sm[47:0] || ethertype != et;
      if (f[ETH] && f[VLAN]) bad |= vlan_id != vid[11:0];
      if (f[IPV4]) bad |= csum_ok != f[CSUM] || proto != pr || src_ip != si || dst_ip != di;
      if (f[L4]) bad |= src_port != sp || dst_port != dp;
      if (bad) mismatches++;
      if (bad && mismatches <= 5) begin
        $display("MISMATCH packet %0d (%0d bytes), model flags %b", checked, p.size(), f);
        $display("  rtl: trunc %b vlan %b ipv4 %b csum %b l4 %b proto %0d ports %h %h", truncated, vlan, ipv4,
                 csum_ok, l4, proto, src_port, dst_port);
        foreach (p[i]) $write("%h%s", p[i], i % 16 == 15 ? "\n" : " ");
        $display("");
      end
      checked++;
      if (f[TRUNC]) hits["truncated"]++;
      if (f[VLAN]) hits["vlan"]++;
      if (f[ETH] && !f[TRUNC] && et != 16'h0800) hits["not ipv4"]++;
      if (et == 16'h0800 && !f[IPV4] && !f[TRUNC]) hits["malformed ipv4"]++;
      if (f[IPV4] && p.size() > 0 && (p[f[VLAN] ? 18 : 14] & 8'hf) > 5) hits["ipv4 options"]++;
      if (f[IPV4] && !f[CSUM]) hits["bad checksum"]++;
      if (f[IPV4] && !f[L4]) hits["ipv4, no ports"]++;
      if (f[FRAGMENT] && f[L4]) hits["first fragment"]++;
      if (f[L4] && pr == 6) hits["tcp"]++;
      if (f[L4] && pr == 17) hits["udp"]++;
    end
  end

  // An Ethernet + IPv4 + UDP packet whose header checksum (0xb861) is known to be correct.
  byte unsigned kat[$] = '{8'h00, 8'h11, 8'h22, 8'h33, 8'h44, 8'h55, 8'h66, 8'h77, 8'h88, 8'h99, 8'haa,
                           8'hbb, 8'h08, 8'h00, 8'h45, 8'h00, 8'h00, 8'h73, 8'h00, 8'h00, 8'h40, 8'h00,
                           8'h40, 8'h11, 8'hb8, 8'h61, 8'hc0, 8'ha8, 8'h00, 8'h01, 8'hc0, 8'ha8, 8'h00,
                           8'hc7, 8'h00, 8'h35, 8'he1, 8'h2a};

  initial begin
    byte unsigned p[$];
    repeat (2) @(posedge clk);
    rst <= 0;

    // A reset in the middle of a packet: the next one must parse as if nothing came before it.
    p = kat[0:22];
    send(p, .last(0));
    rst <= 1;
    @(posedge clk);
    rst <= 0;

    stream = kat;
    lens.push_back(kat.size());
    send(kat);
    @(posedge clk iff m_valid);
    if (!(ipv4 && csum_ok && l4 && !fragment && !vlan && !truncated && dst_mac == 48'h0011_2233_4455 &&
          src_mac == 48'h6677_8899_aabb && proto == 17 && src_ip == 32'hc0a8_0001 &&
          dst_ip == 32'hc0a8_00c7 && src_port == 53 && dst_port == 16'he12a))
      $fatal(1, "known-answer packet parsed wrong");

    repeat (N) begin
      make_packet(p);
      if (p.size() == 0) continue;
      foreach (p[i]) stream.push_back(p[i]);
      lens.push_back(p.size());
      send(p);
    end
    // Longer than the 16-bit length counter: it must saturate, not wrap and lose the headers.
    p = kat;
    repeat (70000) p.push_back(8'($urandom));
    foreach (p[i]) stream.push_back(p[i]);
    lens.push_back(p.size());
    send(p);
    @(posedge clk iff m_valid);
    if (!(l4 && src_port == 53 && !truncated)) $fatal(1, "64 KB+ packet parsed wrong");

    wait (lens.size() == 0);
    @(posedge clk);

    foreach (hits[bin]) $display("  %-16s %0d", bin, hits[bin]);
    if (hits.size() != 10) $fatal(1, "a coverage bin was never hit");
    if (mismatches != 0) $fatal(1, "%0d of %0d packets disagree with the C model", mismatches, checked);
    $display("PASS: %0d packets match the C model, 0 mismatches", checked);
    $finish;
  end

  initial #1s $fatal(1, "timeout");
endmodule
