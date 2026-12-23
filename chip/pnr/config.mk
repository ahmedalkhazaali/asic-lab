# OpenROAD-flow-scripts design: ecmp_switch with 2 inputs, 2 outputs and 64-byte queues.
# The queues become flip-flops, so they are as small as a minimum Ethernet frame allows.
export DESIGN_NAME = ecmp_switch
export PLATFORM = sky130hd
export VERILOG_FILES = $(foreach b,ecmp_switch packet_fifo packet_mux pkt_parser rr_arbiter skid_buffer,/repo/designs/$(b)/$(b).sv)
export VERILOG_TOP_PARAMS = NI 2 NE 2 AW 6
export SDC_FILE = /repo/chip/pnr/constraint.sdc
export CORE_UTILIZATION = 40
