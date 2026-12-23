// Packet queue: words are written first and kept or thrown away when the packet ends.
// Only committed packets can be read. The memory has a registered read, so it can be an SRAM.
module packet_fifo #(
    parameter int W  = 9,
    parameter int AW = 4  // depth = 2**AW
) (
    input  logic         clk,
    input  logic         rst,
    input  logic         wr_en,
    input  logic [W-1:0] din,
    input  logic         commit,   // after the last word: keep the packet if it fitted
    input  logic         discard,  // after the last word: drop it
    output logic         lost,     // the packet being written found the queue full
    output logic         valid,
    input  logic         ready,
    output logic [W-1:0] dout
);
  logic [W-1:0] mem[2**AW];
  logic [AW:0] wp, cp, rp;  // written, committed, read; extra MSB tells full from empty

  wire full = wp == {~rp[AW], rp[AW-1:0]};
  wire wr = wr_en && !full && !lost;
  wire [AW:0] rp_n = rp + (AW + 1)'(valid && ready);

  always_ff @(posedge clk) begin
    if (wr) mem[wp[AW-1:0]] <= din;
    dout <= mem[rp_n[AW-1:0]];
    if (rst) {wp, cp, rp, lost, valid} <= '0;
    else begin
      rp <= rp_n;
      valid <= rp_n != cp;
      if (commit && !lost) cp <= wp;
      if (discard || commit && lost) wp <= cp;
      else wp <= wp + (AW + 1)'(wr);
      lost <= !commit && !discard && (lost || wr_en && full);
    end
  end

`ifdef FORMAL
  logic init = 1;
  always_ff @(posedge clk) init <= 0;
  always_comb begin
    if (init) assume (rst);
    assume (!(wr_en && (commit || discard)) && !(commit && discard));
  end

  // Follow one word, any one: the f_n-th word of the kept packets must be the f_n-th word read.
  (* anyconst *) logic [AW:0] f_n;
  logic [AW:0] f_wr, f_kept, f_rd;  // words written, kept and read so far
  logic [W-1:0] f_word;
  wire [AW:0] f_level = f_wr - f_rd, f_ready = f_kept - f_rd;
  always_ff @(posedge clk) begin
    if (rst) {f_wr, f_kept, f_rd} <= '0;
    else begin
      if (wr) f_wr <= f_wr + 1;
      if (commit && !lost) f_kept <= f_wr;
      if (discard || commit && lost) f_wr <= f_kept;
      if (valid && ready) f_rd <= f_rd + 1;
    end
    if (wr && f_wr == f_n) f_word <= din;
  end

  // Every word offered since the last packet ended was written, or the packet is marked lost.
  logic [15:0] f_len;
  logic f_full;  // the queue was full for one of them
  always_ff @(posedge clk) begin
    if (rst || commit || discard) {f_len, f_full} <= '0;
    else if (wr_en) begin
      if (f_len != '1) f_len <= f_len + 1;
      if (f_level == 2**AW) f_full <= 1;
    end
  end

  logic [AW:0] f_kept_q;
  always_ff @(posedge clk) f_kept_q <= rst ? 0 : f_kept;

  always_comb if (!init) begin
    assert (f_level <= 2**AW && f_ready <= f_level);
    if (valid) assert (f_ready != 0);
    if (valid && f_rd == f_n) assert (dout == f_word);
    if (!valid) assert (f_rd == f_kept_q);  // a kept packet is readable one cycle later
    assert (lost == f_full);
    if (!lost) assert (f_len == 16'(f_level - f_ready));
    // For induction.
    assert (wp == f_wr && cp == f_kept && rp == f_rd);
    assert (f_kept_q - f_rd <= f_ready);
    if (f_n - f_rd < f_level) assert (mem[f_n[AW-1:0]] == f_word);
  end

  logic f_dropped = 0, f_lapped = 0;
  always_ff @(posedge clk) begin
    f_dropped <= !rst && (commit && lost || f_dropped);
    f_lapped  <= !rst && (valid && ready && &f_rd || f_lapped);
    if (!init) begin
      cover (f_level == 2**AW && f_ready == 2**AW && valid);
      cover (f_dropped && valid);
      cover (f_lapped && !valid);
    end
  end
`endif
endmodule
