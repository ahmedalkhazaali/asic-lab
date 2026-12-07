// AXI-Stream register slice. Full throughput, with ready and data both registered.
module skid_buffer #(
    parameter int W = 8
) (
    input  logic         clk,
    input  logic         rst,
    input  logic         s_valid,
    output logic         s_ready,
    input  logic [W-1:0] s_data,
    output logic         m_valid,
    input  logic         m_ready,
    output logic [W-1:0] m_data
);
  logic parked;  // a beat is waiting in skid because the output stalled
  logic [W-1:0] skid;

  assign s_ready = !parked;

  always_ff @(posedge clk) begin
    if (!m_valid || m_ready) begin
      m_valid <= parked || s_valid;
      m_data  <= parked ? skid : s_data;
      parked  <= 0;
    end else if (s_valid && s_ready) begin
      parked <= 1;
      skid   <= s_data;
    end
    if (rst) {m_valid, parked} <= '0;
  end

`ifdef FORMAL
  logic init = 1;
  logic [1:0] n;  // beats inside: accepted minus delivered
  always_ff @(posedge clk) begin
    init <= 0;
    n <= rst ? 0 : n + (s_valid && s_ready) - (m_valid && m_ready);
  end

  always_comb begin
    if (init) assume (rst);
    else assert (n == m_valid + parked && (!parked || m_valid));
  end

  // AXI: once valid, hold valid and data until ready.
  always_ff @(posedge clk) begin
    if (!init && !$past(rst) && $past(s_valid && !s_ready)) assume (s_valid && $stable(s_data));
    if (!init && !$past(rst) && $past(m_valid && !m_ready)) assert (m_valid && $stable(m_data));
    if (!init) cover (parked && m_ready);
  end
`endif
endmodule
