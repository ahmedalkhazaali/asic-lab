// verilator --binary +incdir+$UVM_HOME/src $UVM_HOME/src/uvm_pkg.sv -f sim.f
// UVM_HOME: a copy of github.com/accellera-official/uvm-core, tag 2020.3.1
--timing --top uvm_tb
--timescale 1ns/1ps
-Wno-lint -Wno-style -Wno-fatal
+define+UVM_NO_DPI
-y ../packet_fifo -y ../packet_mux -y ../pkt_parser -y ../rr_arbiter -y ../skid_buffer
uvm_tb_pkg.sv
uvm_tb.sv
ecmp_switch.sv
route_model.c
