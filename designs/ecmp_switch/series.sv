// Two switches in series: the second gets what the first sends to output 0. For test_series.py.
module series #(
    parameter int NE = 4,
    parameter int TIER = 1  // of the second switch; the first is 0
) (
    input  logic               clk,
    input  logic               rst,
    input  logic               s_valid,
    output logic               s_ready,
    input  logic               s_last,
    input  logic [7:0]         s_data,
    output logic [NE-1:0]      a_valid,
    output logic [NE-1:0]      a_last,
    output logic [NE-1:0]      b_valid,
    output logic [NE-1:0]      b_last
);
  logic [NE-1:0][7:0] a_data, b_data;
  logic link_ready;
  logic [NE-1:0] a_ready;
  always_comb begin
    a_ready = '1;
    a_ready[0] = link_ready;
  end
  logic [31:0] a_sent, a_bad, a_full, b_sent, b_bad, b_full;

  ecmp_switch #(.NI(1), .NE(NE), .AW(9), .TIER(0)) first (
      .clk, .rst, .s_valid, .s_ready, .s_last, .s_data,
      .m_valid(a_valid), .m_ready(a_ready), .m_last(a_last), .m_data(a_data),
      .n_sent(a_sent), .n_bad(a_bad), .n_full(a_full)
  );
  ecmp_switch #(.NI(1), .NE(NE), .AW(9), .TIER(TIER)) second (
      .clk, .rst, .s_valid(a_valid[0]), .s_ready(link_ready), .s_last(a_last[0]), .s_data(a_data[0]),
      .m_valid(b_valid), .m_ready('1), .m_last(b_last), .m_data(b_data),
      .n_sent(b_sent), .n_bad(b_bad), .n_full(b_full)
  );
endmodule
