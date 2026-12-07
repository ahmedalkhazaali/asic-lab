// Synchronous FIFO, first-word fall-through.
module fifo #(
    parameter int W  = 8,
    parameter int AW = 4  // depth = 2**AW
) (
    input  logic          clk,
    input  logic          rst,
    input  logic          wr_en,
    input  logic          rd_en,
    input  logic [W-1:0]  din,
    output logic [W-1:0]  dout,
    output logic [AW:0]   count,
    output logic          full,
    output logic          empty
);
  logic [W-1:0] mem[2**AW];
  logic [AW:0] wp, rp;  // extra MSB tells full from empty

  wire wr = wr_en && !full;
  wire rd = rd_en && !empty;

  assign count = wp - rp;
  assign full  = count[AW];
  assign empty = count == 0;
  assign dout  = mem[rp[AW-1:0]];

  always_ff @(posedge clk) begin
    if (wr) mem[wp[AW-1:0]] <= din;
    if (rst) {wp, rp} <= '0;
    else begin
      wp <= wp + wr;
      rp <= rp + rd;
    end
  end

`ifdef FORMAL
  logic init = 1;
  always_ff @(posedge clk) init <= 0;

  always_comb begin
    if (init) assume (rst);
    else assert (count <= 2**AW);
  end

  always_ff @(posedge clk) if (!init) cover (full);
`endif
endmodule
