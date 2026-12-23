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
  always_comb if (init) assume (rst);

  // Follow one word, any one: the f_n-th word written must be the f_n-th word read.
  (* anyconst *) logic [AW:0] f_n;
  logic [AW:0] f_wr, f_rd;  // words written and read so far
  logic [W-1:0] f_word;
  wire [AW:0] f_level = f_wr - f_rd;
  always_ff @(posedge clk) begin
    if (wr_en && !full && f_wr == f_n) f_word <= din;
    f_wr <= rst ? 0 : f_wr + (wr_en && !full);
    f_rd <= rst ? 0 : f_rd + (rd_en && !empty);
  end

  always_comb if (!init) begin
    assert (f_level <= 2**AW);
    assert (count == f_level && full == (f_level == 2**AW) && empty == (f_level == 0));
    if (!empty && f_rd == f_n) assert (dout == f_word);
    // For induction: where the followed word is while it waits.
    assert (wp == f_wr && rp == f_rd);
    if (f_n - f_rd < f_level) assert (mem[f_n[AW-1:0]] == f_word);
  end

  logic f_was_full = 0, f_lapped = 0;
  always_ff @(posedge clk) begin
    f_was_full <= !rst && (full || f_was_full);
    f_lapped   <= !rst && (f_was_full && rd_en && !empty && &f_rd || f_lapped);
    if (!init) cover (f_was_full && empty);
    if (!init) cover (f_lapped);
  end
`endif
endmodule
