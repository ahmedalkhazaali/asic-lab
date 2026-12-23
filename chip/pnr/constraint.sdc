# One byte per clock at 1 Gb/s, with a fifth of each cycle left to the logic outside the chip's pins.
create_clock -name clk -period 8 [get_ports clk]
set_input_delay 1.6 -clock clk [all_inputs -no_clocks]
set_output_delay 1.6 -clock clk [all_outputs]
