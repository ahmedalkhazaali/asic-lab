// Dual-clock FIFO. Pointers cross domains in Gray code through 2-flop synchronizers.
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
endmodule
