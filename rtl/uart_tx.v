// 8N1 serial transmitter, CLKS_PER_BIT clock cycles per bit.
module uart_tx #(
    parameter CLKS_PER_BIT = 234
) (
    input        clk,
    input        rst,
    input  [7:0] data,
    input        valid,     // data is taken at the edge where valid and ready are high
    output       ready,
    output       tx
);
    localparam W = $clog2(CLKS_PER_BIT);
    localparam integer LAST_N = CLKS_PER_BIT - 1;
    localparam [W-1:0] LAST = LAST_N[W-1:0];

    reg [9:0]   frame;      // bits still to send, LSB first; all ones when idle
    reg [3:0]   left;
    reg [W-1:0] count;

    assign ready = left == 4'd0;
    assign tx    = frame[0];

    always @(posedge clk)
        if (rst) begin
            frame <= 10'h3FF;
            left  <= 4'd0;
            count <= {W{1'b0}};
        end else if (left == 4'd0) begin
            if (valid) begin
                frame <= {1'b1, data, 1'b0};
                left  <= 4'd10;
            end
        end else if (count == LAST) begin
            frame <= {1'b1, frame[9:1]};
            left  <= left - 4'd1;
            count <= {W{1'b0}};
        end else begin
            count <= count + 1'b1;
        end
endmodule
