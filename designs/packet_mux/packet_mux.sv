// Merges N packet streams into one, a whole packet at a time, round-robin.
module packet_mux #(
    parameter int N = 2,
    parameter int W = 8
) (
    input  logic                clk,
    input  logic                rst,
    input  logic [N-1:0]        s_valid,
    output logic [N-1:0]        s_ready,
    input  logic [N-1:0]        s_last,
    input  logic [N-1:0][W-1:0] s_data,
    output logic                m_valid,
    input  logic                m_ready,
    output logic                m_last,
    output logic [W-1:0]        m_data
);
  logic [N-1:0] sel;  // the input whose packet is passing, one-hot; 0 between packets
  logic [N-1:0] grant;
  logic out_ready, last;
  logic [W-1:0] data;

  rr_arbiter #(N) arbiter (.clk, .rst, .req(sel == 0 ? s_valid : '0), .grant);

  always_comb begin
    data = '0;
    for (int i = 0; i < N; i++) data |= s_data[i] & {W{sel[i]}};
  end
  wire valid = (s_valid & sel) != 0;
  assign last = (s_last & sel) != 0;
  assign s_ready = sel & {N{out_ready}};

  always_ff @(posedge clk)
    if (rst) sel <= '0;
    else if (sel == 0) sel <= grant;
    else if (valid && out_ready && last) sel <= '0;

  skid_buffer #(W + 1) out (
      .clk, .rst,
      .s_valid(valid), .s_ready(out_ready), .s_data({last, data}),
      .m_valid, .m_ready, .m_data({m_last, m_data})
  );

`ifdef FORMAL
  logic init = 1;
  always_ff @(posedge clk) init <= 0;
  always_comb if (init) assume (rst);

  // Whole packets: once a packet has started, only its input is read until its last beat.
  wire [N-1:0] f_in = s_valid & s_ready;
  logic [N-1:0] f_open;  // the input in the middle of a packet
  always_ff @(posedge clk)
    if (rst) f_open <= '0;
    else if (f_in != 0) f_open <= (f_in & s_last) != 0 ? '0 : f_in;
  always_comb if (!init) begin
    assert ($onehot0(f_in) && (f_open == 0 || f_in == 0 || f_in == f_open));
    assert (f_open == 0 || sel == f_open);
    assert ($onehot0(sel));
  end

  // Beats leave in the order they were taken: follow one, any one.
  (* anyconst *) logic [2:0] f_n;
  logic [2:0] f_taken, f_sent;
  logic [W:0] f_beat;
  wire [2:0] f_level = f_taken - f_sent;
  always_ff @(posedge clk) begin
    f_taken <= rst ? 0 : f_taken + (f_in != 0);
    f_sent  <= rst ? 0 : f_sent + (m_valid && m_ready);
    if (f_in != 0 && f_taken == f_n)
      for (int i = 0; i < N; i++) if (f_in[i]) f_beat <= {s_last[i], s_data[i]};
  end
  always_comb if (!init) begin
    assert (f_level <= 2 && m_valid == (f_level != 0));
    if (m_valid && f_sent == f_n) assert ({m_last, m_data} == f_beat);
  end

  // Fairness: while a packet waits, fewer than N others finish.
  for (genvar i = 0; i < N; i++) begin : g_fair
    logic [$clog2(N+1):0] others;
    always_ff @(posedge clk)
      if (rst || !s_valid[i] || sel[i]) others <= 0;
      else if ((f_in & s_last) != 0) others <= others + 1;
    always_comb if (!init) assert (others < N);
    always_ff @(posedge clk) if (!init) cover (others == N - 1);
  end

  // Never stuck: with a packet waiting and the output ready, a beat moves within two cycles.
  always_ff @(posedge clk)
    if (!init && !$past(init) && !rst && !$past(rst) && $past(sel == 0 && s_valid != 0)) assert (sel != 0);
  always_comb if (!init && valid && out_ready) assert (f_in != 0);

  always_ff @(posedge clk) if (!init) begin
    cover ($past(m_valid && m_last) && m_valid && !m_last);
    cover (m_valid && !out_ready);
  end
`endif
endmodule
