// Constrained-random testbench: random gaps upstream, random stalls downstream.
class Beat;
  rand bit [7:0] data;
  rand int unsigned gap;  // idle cycles before this beat
  constraint c_gap {gap dist {0 := 6, [1 : 3] := 3, [4 : 8] := 1};}
endclass

module tb;
  localparam int N = 5000;
  logic clk = 0, rst = 1, s_valid = 0, s_ready, m_valid, m_ready = 0;
  logic [7:0] s_data = 0, m_data;
  logic [7:0] expected[$];
  int got = 0, parks = 0;
  int unsigned pct = 50;  // downstream ready rate, changes over time

  skid_buffer dut (.*);
  always #5 clk = ~clk;

  initial begin
    automatic Beat b = new;
    repeat (2) @(posedge clk);
    rst <= 0;
    repeat (N) begin
      if (b.randomize() == 0) $fatal(1, "randomize failed");
      repeat (b.gap) @(posedge clk);
      s_valid <= 1;
      s_data  <= b.data;
      @(posedge clk iff s_ready);
      s_valid <= 0;
    end
    wait (got == N);
    if (parks == 0) $fatal(1, "skid path never used");
    $display("PASS: %0d beats, %0d parked", N, parks);
    $finish;
  end

  initial #1ms $fatal(1, "timeout");

  // Scoreboard: beats leave in the order they came in.
  always @(posedge clk) begin
    if (m_valid && m_ready) begin
      if (expected.size() == 0 || m_data != expected.pop_front()) $fatal(1, "bad beat %0d", got);
      got++;
    end
    if (s_valid && s_ready) expected.push_back(s_data);
    if (dut.parked && m_ready) parks++;
    if ($urandom_range(499) == 0) pct = $urandom_range(100);
    m_ready <= $urandom_range(99) < pct;
  end
endmodule
