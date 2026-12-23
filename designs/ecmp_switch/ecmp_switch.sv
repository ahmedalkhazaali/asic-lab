// ECMP packet switch: NI ports in, NE equal-cost uplinks out, one uplink per flow. See SPEC.md.
module ecmp_switch #(
    parameter int NI = 2,
    parameter int NE = 4,
    parameter int AW = 11,  // each queue holds 2**AW bytes
    parameter int TIER = 0  // 0 to 3, different for switches in series
) (
    input  logic                clk,
    input  logic                rst,
    input  logic [NI-1:0]       s_valid,
    output logic [NI-1:0]       s_ready,
    input  logic [NI-1:0]       s_last,
    input  logic [NI-1:0][ 7:0] s_data,
    output logic [NE-1:0]       m_valid,
    input  logic [NE-1:0]       m_ready,
    output logic [NE-1:0]       m_last,
    output logic [NE-1:0][ 7:0] m_data,
    output logic [NI-1:0][31:0] n_sent,
    output logic [NI-1:0][31:0] n_bad,
    output logic [NI-1:0][31:0] n_full
);
  localparam int PW = NE > 1 ? $clog2(NE) : 1;

  // Queue heads, by output and then input.
  logic [NE-1:0][NI-1:0] q_valid, q_ready, q_last;
  logic [NE-1:0][NI-1:0][7:0] q_data;

  // verilator coverage_off
  // (these two functions only run at elaboration)
  // CRC-32 (IEEE 802.3) of the key, first byte on the left.
  function automatic logic [31:0] crc32(input logic [103:0] key);
    crc32 = '1;
    for (int i = 12; i >= 0; i--) begin
      crc32[7:0] ^= key[8*i+:8];
      for (int b = 0; b < 8; b++) crc32 = (crc32 >> 1) ^ (crc32[0] ? 32'hedb8_8320 : 32'h0);
    end
    crc32 = ~crc32;
  endfunction

  // As hardware that loop is a chain of XORs, too slow for one cycle. But CRC is linear: each output bit
  // is the parity of a fixed set of key bits. Work the sets out here, and synthesis builds balanced trees.
  function automatic logic [32*104-1:0] crc32_sets();
    logic [31:0] flips;
    for (int k = 0; k < 104; k++) begin
      flips = crc32(104'b1 << k) ^ crc32('0);
      for (int b = 0; b < 32; b++) crc32_sets[104*b+k] = flips[b];
    end
  endfunction
  // verilator coverage_on
  localparam logic [32*104-1:0] CRC_SETS = crc32_sets();
  localparam logic [31:0] CRC_ZERO = crc32('0);

  for (genvar i = 0; i < NI; i++) begin : g_in
    logic parsed, truncated, ipv4, csum_ok, fragment, l4;
    logic [47:0] dst_mac, src_mac;
    logic [15:0] ethertype, src_port, dst_port;
    logic [ 7:0] proto;
    logic [31:0] src_ip, dst_ip;
    logic vlan, parser_ready;
    logic [11:0] vlan_id;
    wire take = s_valid[i] && s_ready[i];

    pkt_parser parser (
        .clk, .rst, .s_valid(take), .s_last(s_last[i]), .s_data(s_data[i]), .s_ready(parser_ready),
        .m_valid(parsed), .truncated, .vlan, .ipv4, .csum_ok, .fragment, .l4, .dst_mac, .src_mac,
        .vlan_id, .ethertype, .proto, .src_ip, .dst_ip, .src_port, .dst_port
    );
    wire unused = &{vlan, vlan_id, parser_ready};

    // After the last byte: parse result, then hash, then commit. The input waits for all three.
    logic keyed, hashed, bad;
    logic [103:0] key;
    logic [PW-1:0] port;
    logic [31:0] crc;
    always_comb for (int b = 0; b < 32; b++) crc[b] = CRC_ZERO[b] ^ (^(key & CRC_SETS[104*b+:104]));
    wire [15:0] hash = 16'({crc, crc} >> (48 - 8 * TIER));  // 16 bits of the CRC, other ones in each tier
    wire [31:0] scaled = hash * 32'(NE);
    wire unused_crc = &{crc, scaled[31:16+PW], scaled[15:0]};

    assign s_ready[i] = !parsed && !keyed && !hashed;

    always_ff @(posedge clk) begin
      keyed  <= !rst && parsed;
      hashed <= !rst && keyed;
      if (parsed) begin
        bad <= truncated || ethertype == 16'h0800 && !(ipv4 && csum_ok);
        key <= !ipv4 ? {src_mac, dst_mac, 8'b0}
                     : {src_ip, dst_ip, proto, l4 && !fragment ? {src_port, dst_port} : 32'b0};
      end
      if (keyed) port <= scaled[16+:PW];
    end

    // Every queue of this input takes the packet as it arrives; at most one keeps it.
    logic [NE-1:0] lost;
    for (genvar e = 0; e < NE; e++) begin : g_queue
      wire keep = hashed && !bad && port == PW'(e);
      packet_fifo #(.W(9), .AW(AW)) queue (
          .clk, .rst, .wr_en(take), .din({s_last[i], s_data[i]}),
          .commit(keep), .discard(hashed && !keep), .lost(lost[e]),
          .valid(q_valid[e][i]), .ready(q_ready[e][i]), .dout({q_last[e][i], q_data[e][i]})
      );
    end

    always_ff @(posedge clk)
      if (rst) {n_sent[i], n_bad[i], n_full[i]} <= '0;
      else if (hashed) begin
        if (bad) n_bad[i] <= n_bad[i] + 1;
        else if (lost[port]) n_full[i] <= n_full[i] + 1;
        else n_sent[i] <= n_sent[i] + 1;
      end
  end

  for (genvar e = 0; e < NE; e++) begin : g_out
    packet_mux #(.N(NI), .W(8)) mux (
        .clk, .rst,
        .s_valid(q_valid[e]), .s_ready(q_ready[e]), .s_last(q_last[e]), .s_data(q_data[e]),
        .m_valid(m_valid[e]), .m_ready(m_ready[e]), .m_last(m_last[e]), .m_data(m_data[e])
    );
  end

`ifdef FORMAL
  // The queues and the output merge have their own proofs; this one covers the control around them.
  logic init = 1;
  always_ff @(posedge clk) init <= 0;
  always_comb if (init) assume (rst);

  for (genvar i = 0; i < NI; i++) begin : g_check
    wire f_take = s_valid[i] && s_ready[i];
    logic [2:0] f_end;  // a packet ended one, two or three cycles ago
    always_ff @(posedge clk) f_end <= rst ? '0 : {f_end[1:0], f_take && s_last[i]};

    always_comb if (!init) begin
      assert (s_ready[i] == (f_end == 0));
      assert (!(f_take && g_in[i].hashed));  // what packet_fifo assumes
      // For induction.
      assert ({g_in[i].hashed, g_in[i].keyed, g_in[i].parsed} == f_end && $onehot0(f_end));
    end

    // Each packet adds one to exactly one counter, three cycles after its last byte.
    logic [31:0] f_sent, f_bad, f_full;  // the counters one cycle ago
    logic f_count;
    always_ff @(posedge clk) begin
      {f_sent, f_bad, f_full} <= rst ? '0 : {n_sent[i], n_bad[i], n_full[i]};
      f_count <= !rst && f_end[2];
    end
    wire [2:0] f_changed = {n_sent[i] != f_sent, n_bad[i] != f_bad, n_full[i] != f_full};
    always_comb if (!init) begin
      assert (f_count ? $onehot(f_changed) : f_changed == 0);
      assert (n_sent[i] == f_sent + 32'(f_changed[2]));
      assert (n_bad[i] == f_bad + 32'(f_changed[1]));
      assert (n_full[i] == f_full + 32'(f_changed[0]));
    end

    always_ff @(posedge clk) if (!init) begin
      cover (n_sent[i] == 1);
      cover (n_bad[i] == 1);
      cover (n_full[i] == 1);
    end
  end
`endif
endmodule
