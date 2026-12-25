// Tang Nano 20K: the SoC at 6.75 MHz, made from the 27 MHz oscillator by the
// PLL (the core's one-cycle divide keeps the clock under 8 MHz), with its serial
// port on the board's USB serial port at 115200 baud. The button on pin 88
// resets it; LED0 is lit while a program runs.
module tangnano20k (
    input  clk,         // 27 MHz
    input  btn,         // pin 88, high while pressed
    input  uart_rx,
    output uart_tx,
    output led0         // low lights the LED
);
    wire       core_clk, locked, running;
    reg  [1:0] sync;            // {btn, !locked}, two flops deep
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
        .IDIV_SEL(3),           // 27 MHz / 4 at the phase detector
        .FBDIV_SEL(0),          // output = phase detector frequency: 6.75 MHz
        .ODIV_SEL(80)           // VCO = 540 MHz
    ) pll (
        .CLKIN(clk), .CLKOUT(core_clk), .LOCK(locked),
        .CLKOUTP(), .CLKOUTD(), .CLKOUTD3(), .RESET(1'b0), .RESET_P(1'b0), .CLKFB(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0), .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0)
    );

    always @(posedge core_clk) begin
        sync <= {btn, !locked};
        hold <= sync;
        por  <= hold != 2'b00 ? 4'd0 : rst ? por + 4'd1 : por;
    end

    soc #(.CLKS_PER_BIT(59)) u_soc (
        .clk(core_clk), .rst(rst), .rx(uart_rx), .tx(uart_tx), .running(running)
    );

    assign led0 = !running;
endmodule
