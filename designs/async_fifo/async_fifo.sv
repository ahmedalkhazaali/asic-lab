// Dual-clock FIFO. Pointers cross domains in Gray code through 2-flop synchronizers.
// Reset both sides together: hold wrst and rrst until each clock has ticked.
module async_fifo #(
    parameter int W  = 8,
    parameter int AW = 4  // depth = 2**AW
) (
    input  logic         wclk,
    input  logic         wrst,
    input  logic         wr_en,
    input  logic [W-1:0] din,
    output logic         full,
    input  logic         rclk,
    input  logic         rrst,
    input  logic         rd_en,
    output logic [W-1:0] dout,
    output logic         empty
);
  logic [W-1:0] mem[2**AW];
  logic [AW:0] wbin, wgray, rgray_w1, rgray_w2;  // write domain
  logic [AW:0] rbin, rgray, wgray_r1, wgray_r2;  // read domain

  wire [AW:0] wbin_n = wbin + (wr_en && !full);
  wire [AW:0] rbin_n = rbin + (rd_en && !empty);

  // Full: Gray pointers match except the top two bits.
  assign full  = wgray == (rgray_w2 ^ {2'b11, {AW - 1{1'b0}}});
  assign empty = rgray == wgray_r2;
  assign dout  = mem[rbin[AW-1:0]];

  always_ff @(posedge wclk) begin
    if (wr_en && !full) mem[wbin[AW-1:0]] <= din;
    if (wrst) {wbin, wgray, rgray_w1, rgray_w2} <= '0;
    else {wbin, wgray, rgray_w1, rgray_w2} <= {wbin_n, wbin_n ^ (wbin_n >> 1), rgray, rgray_w1};
  end

  always_ff @(posedge rclk) begin
    if (rrst) {rbin, rgray, wgray_r1, wgray_r2} <= '0;
    else {rbin, rgray, wgray_r1, wgray_r2} <= {rbin_n, rbin_n ^ (rbin_n >> 1), wgray, wgray_r1};
  end

`ifdef FORMAL
  // Both clocks are free inputs, so this covers every ratio and phase.
  (* gclk *) logic gclk;

  // The reset rule above, at power-up.
  logic f_wup = 0, f_rup = 0;
  wire f_up = f_wup && f_rup;
  always_ff @(posedge wclk) f_wup <= 1;
  always_ff @(posedge rclk) f_rup <= 1;
  always_comb if (!f_up) assume (wrst && rrst);
  always_ff @(posedge gclk) if (f_up) assume (!$rose(wrst) && !$rose(rrst));

  // Follow one word, any one: the f_n-th word written must be the f_n-th word read.
  (* anyconst *) logic [AW:0] f_n;
  logic [AW:0] f_wr, f_rd;  // words written and read so far
  logic [W-1:0] f_word;
  wire [AW:0] f_level = f_wr - f_rd;
  always_ff @(posedge wclk) begin
    if (wr_en && !full && f_wr == f_n) f_word <= din;
    f_wr <= wrst ? 0 : f_wr + (wr_en && !full);
  end
  always_ff @(posedge rclk) f_rd <= rrst ? 0 : f_rd + (rd_en && !empty);

  always_comb if (f_up) begin
    assert (f_level <= 2**AW);
    if (!empty && f_rd == f_n) assert (dout == f_word);
    // full and empty may lag, but are exact once the pointers have crossed.
    if (rgray_w2 == rgray) assert (full == (f_level == 2**AW));
    if (wgray_r2 == wgray) assert (empty == (f_level == 0));
  end

  // A pointer sampled mid-change is only ever the old or the new value.
  always_ff @(posedge gclk)
    if (f_up && $past(f_up)) assert ($onehot0(wgray ^ $past(wgray)) && $onehot0(rgray ^ $past(rgray)));

  // For induction: pointers seen across the crossing are old, but never out of order.
  function automatic logic [AW:0] bin(input logic [AW:0] gray);
    for (int i = 0; i <= AW; i++) bin[i] = ^(gray >> i);
  endfunction
  wire [AW:0] f_r2 = wbin - bin(rgray_w2), f_r1 = wbin - bin(rgray_w1);
  wire [AW:0] f_w2 = wbin - bin(wgray_r2), f_w1 = wbin - bin(wgray_r1);
  always_comb if (f_up) begin
    assert (wbin == f_wr && wbin == bin(wgray) && rbin == f_rd && rbin == bin(rgray));
    assert (f_w1 <= f_w2 && f_w2 <= f_level && f_level <= f_r1 && f_r1 <= f_r2 && f_r2 <= 2**AW);
    if (f_n - f_rd < f_level) assert (mem[f_n[AW-1:0]] == f_word);
  end
  always_comb begin
    if (f_wup && wrst) assert ({f_wr, wbin, wgray, rgray_w1, rgray_w2} == 0);
    if (f_rup && rrst) assert ({f_rd, rbin, rgray, wgray_r1, wgray_r2} == 0);
  end

  logic f_was_full = 0, f_lapped = 0;
  always_ff @(posedge gclk) begin
    f_was_full <= f_up && (full && f_level == 2**AW || f_was_full);
    f_lapped   <= f_up && (f_was_full && $past(&f_rd) && f_rd == 0 || f_lapped);
    cover (f_was_full && empty && f_level == 0);
    cover (f_lapped);
  end
`endif
endmodule
