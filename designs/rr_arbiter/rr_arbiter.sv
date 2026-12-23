// Round-robin arbiter. Priority starts just past the last winner.
module rr_arbiter #(
    parameter int N = 4
) (
    input  logic         clk,
    input  logic         rst,
    input  logic [N-1:0] req,
    output logic [N-1:0] grant
);
  logic [N-1:0] mask;  // requesters after the last winner
  wire  [N-1:0] pick = (req & mask) != 0 ? req & mask : req;

  assign grant = pick & -pick;  // lowest set bit

  always_ff @(posedge clk)
    if (rst) mask <= '1;
    else if (grant != 0) mask <= ~((grant << 1) - 1'b1);

`ifdef FORMAL
  logic init = 1;
  always_ff @(posedge clk) init <= 0;

  always_comb begin
    if (init) assume (rst);
    assert ($onehot0(grant) && (grant & ~req) == 0 && (req == 0 || grant != 0));
  end

  // Fairness: a held request waits fewer than N cycles.
  for (genvar i = 0; i < N; i++) begin : g_fair
    logic [$clog2(N):0] waited;
    always_ff @(posedge clk) waited <= rst || !req[i] || grant[i] ? 0 : waited + 1;
    always_comb if (!init) assert (waited < N);
    always_ff @(posedge clk) if (!init) cover (waited == N - 1);  // the bound is tight
  end
`endif
endmodule
