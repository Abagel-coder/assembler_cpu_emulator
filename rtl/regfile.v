module regfile (
    input          clk,
    input          rst,
    input          we,
    input  [2:0]   waddr,
    input  [31:0]  wdata,
    input  [2:0]   raddr_a,
    input  [2:0]   raddr_b,
    input  [2:0]   raddr_c,
    output [31:0]  rdata_a,
    output [31:0]  rdata_b,
    output [31:0]  rdata_c,
    output [255:0] regs        // R7..R0
);
    wire [7:0] wsel = 8'd1 << waddr;

    genvar i;
    generate
        for (i = 0; i < 8; i = i + 1) begin : r
            reg [31:0] q;
            always @(posedge clk)
                if (rst) q <= 32'd0;
                else if (we && wsel[i]) q <= wdata;
            assign regs[32*i +: 32] = q;
        end
    endgenerate

    assign rdata_a = regs[{raddr_a, 5'd0} +: 32];
    assign rdata_b = regs[{raddr_b, 5'd0} +: 32];
    assign rdata_c = regs[{raddr_c, 5'd0} +: 32];
endmodule
