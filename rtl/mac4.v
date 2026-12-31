// The MAC4 datapath: acc plus four products of signed bytes, byte i of a times
// byte i of b. The sum wraps at 32 bits.
module mac4 (
    input  [31:0] acc,
    input  [31:0] a,
    input  [31:0] b,
    output [31:0] y
);
    wire signed [15:0] p0 = $signed(a[7:0])   * $signed(b[7:0]);
    wire signed [15:0] p1 = $signed(a[15:8])  * $signed(b[15:8]);
    wire signed [15:0] p2 = $signed(a[23:16]) * $signed(b[23:16]);
    wire signed [15:0] p3 = $signed(a[31:24]) * $signed(b[31:24]);

    // Four products reach at most 4 * 2^14 = 2^16, so their sum needs 18 bits.
    wire signed [17:0] sum = {{2{p0[15]}}, p0} + {{2{p1[15]}}, p1}
                           + {{2{p2[15]}}, p2} + {{2{p3[15]}}, p3};

    assign y = acc + {{14{sum[17]}}, sum};
endmodule
