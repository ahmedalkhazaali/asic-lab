// AXI4-Lite register file: 2**AW 32-bit registers with byte strobes.
module axil_regs #(
    parameter int AW = 2
) (
    input  logic          clk,
    input  logic          rst,
    input  logic          s_axil_awvalid,
    output logic          s_axil_awready,
    input  logic [AW+1:0] s_axil_awaddr,
    input  logic          s_axil_wvalid,
    output logic          s_axil_wready,
    input  logic [31:0]   s_axil_wdata,
    input  logic [3:0]    s_axil_wstrb,
    output logic          s_axil_bvalid,
    input  logic          s_axil_bready,
    output logic [1:0]    s_axil_bresp,
    input  logic          s_axil_arvalid,
    output logic          s_axil_arready,
    input  logic [AW+1:0] s_axil_araddr,
    output logic          s_axil_rvalid,
    input  logic          s_axil_rready,
    output logic [31:0]   s_axil_rdata,
    output logic [1:0]    s_axil_rresp
);
  logic [31:0] regs[2**AW];

  // Take address and data together, once the last response is gone. The readys are registered
  // because AXI allows no combinational path from an input to an output.
  logic wready;
  wire wr = wready && s_axil_awvalid && s_axil_wvalid;
  wire rd = s_axil_arvalid && !s_axil_rvalid;

  assign s_axil_awready = wready;
  assign s_axil_wready  = wready;
  assign s_axil_arready = !s_axil_rvalid;
  assign s_axil_bresp   = 0;
  assign s_axil_rresp   = 0;

  wire unused = &{s_axil_awaddr[1:0], s_axil_araddr[1:0]};  // word-aligned access

  always_ff @(posedge clk) begin
    for (int i = 0; i < 4; i++)
      if (wr && s_axil_wstrb[i]) regs[s_axil_awaddr[AW+1:2]][8*i+:8] <= s_axil_wdata[8*i+:8];
    if (rd) s_axil_rdata <= regs[s_axil_araddr[AW+1:2]];
    if (rst) {wready, s_axil_bvalid, s_axil_rvalid} <= '0;
    else begin
      wready <= s_axil_awvalid && s_axil_wvalid && !wready && (!s_axil_bvalid || s_axil_bready);
      s_axil_bvalid <= wr || (s_axil_bvalid && !s_axil_bready);
      s_axil_rvalid <= rd || (s_axil_rvalid && !s_axil_rready);
    end
  end

`ifdef FORMAL
  logic init = 1;
  always_ff @(posedge clk) init <= 0;
  always_comb if (init) assume (rst);

  // AXI: a valid stays up, with stable payload, until ready.
  always_ff @(posedge clk) if (!init && !rst && !$past(rst)) begin
    if ($past(s_axil_awvalid && !s_axil_awready)) assume (s_axil_awvalid && $stable(s_axil_awaddr));
    if ($past(s_axil_wvalid && !s_axil_wready)) assume (s_axil_wvalid && $stable({s_axil_wdata, s_axil_wstrb}));
    if ($past(s_axil_arvalid && !s_axil_arready)) assume (s_axil_arvalid && $stable(s_axil_araddr));
    if ($past(s_axil_bvalid && !s_axil_bready)) assert (s_axil_bvalid);
    if ($past(s_axil_rvalid && !s_axil_rready)) assert (s_axil_rvalid && $stable(s_axil_rdata));
  end

  wire f_aw = s_axil_awvalid && s_axil_awready;
  wire f_w = s_axil_wvalid && s_axil_wready;
  wire f_ar = s_axil_arvalid && s_axil_arready;

  // One response per request, and none without a request.
  logic f_b, f_r;  // a write or read response is owed
  always_ff @(posedge clk) begin
    f_b <= !rst && (f_aw || f_b && !s_axil_bready);
    f_r <= !rst && (f_ar || f_r && !s_axil_rready);
  end
  always_comb if (!init) begin
    assert ((rst || f_aw == f_w) && !(f_aw && f_b) && !(f_ar && f_r));
    assert (s_axil_bvalid == f_b && s_axil_rvalid == f_r);
  end

  // Follow one register, any one: a read returns the bytes last written to it.
  (* anyconst *) logic [AW-1:0] f_addr;
  logic [31:0] f_reg, f_rdata;
  logic f_hit;  // the read response owed is for f_addr
  always_ff @(posedge clk) begin
    if (f_aw && f_w && s_axil_awaddr[AW+1:2] == f_addr)
      for (int i = 0; i < 4; i++) if (s_axil_wstrb[i]) f_reg[8*i+:8] <= s_axil_wdata[8*i+:8];
    if (f_ar) f_hit <= s_axil_araddr[AW+1:2] == f_addr;
    if (f_ar) f_rdata <= f_reg;
  end
  always_comb if (init) assume (f_reg == regs[f_addr]);  // whatever it powered up with
  always_comb if (!init) begin
    assert (regs[f_addr] == f_reg);
    if (s_axil_rvalid && f_hit) assert (s_axil_rdata == f_rdata);
  end

  // Reachable: address first, data first, both responses stalled, a register written in two halves.
  logic [2:0] f_run = 0;  // the last three cycles were out of reset
  logic [1:0] f_half;
  always_ff @(posedge clk) begin
    f_run <= {f_run[1:0], !rst};
    if (rst) f_half <= 0;
    else if (f_aw && s_axil_awaddr[AW+1:2] == f_addr)
      f_half <= f_half | {s_axil_wstrb == 4'b1100, s_axil_wstrb == 4'b0011};
    if (&f_run) begin
      cover (f_aw && $past(s_axil_awvalid && !s_axil_wvalid, 2));
      cover (f_aw && $past(s_axil_wvalid && !s_axil_awvalid, 2));
      cover ($past(s_axil_bvalid && !s_axil_bready && s_axil_rvalid && !s_axil_rready));
      cover (s_axil_rvalid && f_hit && &f_half);
    end
  end
`endif
endmodule
