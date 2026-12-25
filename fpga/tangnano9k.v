// Tang Nano 9K: the SoC at 3.375 MHz, made from the 27 MHz oscillator by the PLL,
// with its serial port on the board's USB serial port at 115200 baud. The chip
// has 26 block RAMs, so the SoC has 48 KB of RAM (none at 0x8000-0xBFFF), the
// static predictor and 256 bytes of console input. The button on pin 4 resets
// it; LED0 is lit while a program runs.
module tangnano9k (
    input  clk,         // 27 MHz
    input  btn,         // pin 4, low while pressed
    input  uart_rx,
    output uart_tx,
    output led0         // low lights the LED
);
    wire       core_clk, locked, running;
    reg  [1:0] sync;            // {!btn, !locked}, two flops deep
    reg  [1:0] hold;
    reg  [3:0] por;             // reset until 8 cycles after lock, and while btn is held
    wire       rst = !por[3];

    initial begin
        sync = 2'b00;
        hold = 2'b11;
        por  = 4'd0;
    end

    rPLL #(
        .FCLKIN("27.0"),
        .IDIV_SEL(7),           // 27 MHz / 8 at the phase detector
        .FBDIV_SEL(0),          // output = phase detector frequency: 3.375 MHz
        .ODIV_SEL(128)          // VCO = 432 MHz
    ) pll (
        .CLKIN(clk), .CLKOUT(core_clk), .LOCK(locked),
        .CLKOUTP(), .CLKOUTD(), .CLKOUTD3(), .RESET(1'b0), .RESET_P(1'b0), .CLKFB(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0), .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0)
    );

    always @(posedge core_clk) begin
        sync <= {!btn, !locked};
        hold <= sync;
        por  <= hold != 2'b00 ? 4'd0 : rst ? por + 4'd1 : por;
    end

    soc #(.CLKS_PER_BIT(29), .IN_BITS(8), .PREDICTOR(1), .RAM_HOLE(1)) u_soc (
        .clk(core_clk), .rst(rst), .rx(uart_rx), .tx(uart_tx), .running(running)
    );

    assign led0 = !running;
endmodule
