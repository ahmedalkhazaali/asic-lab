// Connects ecmp_switch to the UVM testbench in uvm_tb_pkg.sv.
module uvm_tb;
  import uvm_pkg::*;
  import uvm_tb_pkg::*;

  logic clk = 0;
  always #5 clk = ~clk;
  control_if ctl (clk);

  logic [`NI-1:0] s_valid, s_ready, s_last;
  logic [`NI-1:0][7:0] s_data;
  logic [`NE-1:0] m_valid, m_ready, m_last;
  logic [`NE-1:0][7:0] m_data;
  logic [`NI-1:0][31:0] n_sent, n_bad, n_full;
  ecmp_switch #(.NI(`NI), .NE(`NE), .AW(`AW)) dut (.rst(ctl.rst), .*);

  for (genvar i = 0; i < `NI; i++) begin : g_in
    stream_if s (clk, ctl.rst);
    assign {s_valid[i], s_last[i], s_data[i]} = {s.valid, s.last, s.data};
    assign s.ready = s_ready[i];
    assign {s.sent, s.bad, s.full} = {n_sent[i], n_bad[i], n_full[i]};
    initial uvm_config_db#(virtual stream_if)::set(null, "uvm_test_top.*", $sformatf("in%0d", i), s);
  end
  for (genvar e = 0; e < `NE; e++) begin : g_out
    stream_if m (clk, ctl.rst);
    assign {m.valid, m.last, m.data} = {m_valid[e], m_last[e], m_data[e]};
    assign m_ready[e] = m.ready;
    initial uvm_config_db#(virtual stream_if)::set(null, "uvm_test_top.*", $sformatf("out%0d", e), m);
  end

  initial begin
    uvm_config_db#(virtual control_if)::set(null, "uvm_test_top", "ctl", ctl);
    run_test();
  end

  // UVM only counts errors; make them fail the run.
  final begin
    uvm_report_server server = uvm_report_server::get_server();
    if (server.get_severity_count(UVM_ERROR) + server.get_severity_count(UVM_FATAL) != 0) $fatal(1, "test failed");
  end
endmodule
