module alu (
    input      [5:0]  op,
    input      [31:0] a,
    input      [31:0] b,
    output reg [31:0] y,
    output            z,
    output            n,
    output reg        c,
    output reg        o
);
    `include "isa.vh"

    wire [32:0] sum  = {1'b0, a} + {1'b0, b};
    wire [31:0] diff = a - b;

    assign z = y == 32'd0;
    assign n = y[31];

    always @(*) begin
        y = 32'd0;
        c = 1'b0;
        o = 1'b0;
        case (op)
            OP_ADD: begin
                y = sum[31:0];
                c = sum[32];
                o = ~(a[31] ^ b[31]) & (a[31] ^ y[31]);
            end
            OP_SUB: begin
                y = diff;
                c = a < b;
                o = (a[31] ^ b[31]) & (a[31] ^ y[31]);
            end
            OP_MUL: y = a * b;
            OP_DIV: y = b == 32'd0 ? 32'd0 : a / b;
            OP_AND: y = a & b;
            OP_OR:  y = a | b;
            OP_XOR: y = a ^ b;
            OP_NOT: y = ~a;
            OP_SHL: y = a << b[4:0];
            OP_SHR: y = a >> b[4:0];
            default: ;
        endcase
    end
endmodule
