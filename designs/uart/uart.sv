// UART, 8N1. A bit lasts CLKS_PER_BIT clocks.
module uart #(
    parameter int CLKS_PER_BIT = 16  // at least 2
) (
    input  logic       clk,
    input  logic       rst,
    input  logic       tx_valid,
    output logic       tx_ready,
    input  logic [7:0] tx_data,
    output logic       tx,
    input  logic       rx,
    output logic       rx_valid,  // one-cycle pulse
    output logic [7:0] rx_data,
    output logic       rx_err     // stop bit was low
);
  localparam int CW = $clog2(CLKS_PER_BIT);
  localparam logic [CW-1:0] LAST = CW'(CLKS_PER_BIT - 1);

  // Transmit: shift out {stop, data, start}, LSB first.
  logic [9:0] tx_shift;
  logic [3:0] tx_bits;  // bits left to send
  logic [CW-1:0] tx_clk;

  assign tx_ready = tx_bits == 0;
  assign tx = tx_shift[0];

  always_ff @(posedge clk)
    if (rst) begin
      tx_shift <= '1;
      tx_bits  <= 0;
    end else if (tx_ready) begin
      if (tx_valid) begin
        tx_shift <= {1'b1, tx_data, 1'b0};
        tx_bits  <= 4'd10;
        tx_clk   <= 0;
      end
    end else if (tx_clk == LAST) begin
      tx_shift <= {1'b1, tx_shift[9:1]};
      tx_bits  <= tx_bits - 1'b1;
      tx_clk   <= 0;
    end else tx_clk <= tx_clk + 1'b1;

  // Receive: sample mid-bit, counting from the start bit's falling edge.
  logic [1:0] rx_sync;  // 2-flop synchronizer
  wire rx_s = rx_sync[1];
  logic [7:0] rx_shift;  // the start bit falls off the end
  logic [3:0] rx_bits;  // bits left to sample
  logic [CW-1:0] rx_clk;

  always_ff @(posedge clk) begin
    rx_sync  <= {rx_sync[0], rx};
    rx_valid <= 0;
    if (rst) begin
      rx_sync <= '1;
      rx_bits <= 0;
    end else if (rx_bits == 0) begin
      if (!rx_s) begin
        rx_bits <= 4'd10;
        rx_clk  <= CW'(CLKS_PER_BIT / 2);
      end
    end else if (rx_clk == LAST) begin
      rx_shift <= {rx_s, rx_shift[7:1]};
      rx_bits  <= rx_bits - 1'b1;
      rx_clk   <= 0;
      if (rx_bits == 10 && rx_s) rx_bits <= 0;  // glitch, not a start bit
      if (rx_bits == 1) begin
        rx_valid <= 1;
        rx_data  <= rx_shift;
        rx_err   <= !rx_s;
      end
    end else rx_clk <= rx_clk + 1'b1;
  end
endmodule
