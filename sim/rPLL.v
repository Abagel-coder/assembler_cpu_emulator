// Stands in for Gowin's PLL when a board's top level runs in simulation
// (sim/soc_pty.cpp): the core runs straight from the clock pin.
module rPLL #(
    parameter FCLKIN = "27.0", IDIV_SEL = 0, FBDIV_SEL = 0, ODIV_SEL = 8
) (
    input        CLKIN, CLKFB, RESET, RESET_P,
    input  [5:0] FBDSEL, IDSEL, ODSEL,
    input  [3:0] PSDA, DUTYDA, FDLY,
    output       CLKOUT, CLKOUTP, CLKOUTD, CLKOUTD3, LOCK
);
    assign CLKOUT   = CLKIN;
    assign CLKOUTP  = CLKIN;
    assign CLKOUTD  = CLKIN;
    assign CLKOUTD3 = CLKIN;
    assign LOCK     = 1'b1;
endmodule
