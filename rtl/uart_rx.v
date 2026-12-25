// 8N1 serial receiver, CLKS_PER_BIT clock cycles per bit.
module uart_rx #(
    parameter CLKS_PER_BIT = 234
) (
    input            clk,
    input            rst,
    input            rx,
    output reg [7:0] data,
    output reg       valid      // high for one cycle when data holds a new byte
);
    localparam W = $clog2(CLKS_PER_BIT);
    localparam integer LAST_N = CLKS_PER_BIT - 1, HALF_N = CLKS_PER_BIT / 2 - 1;
    localparam [W-1:0] LAST = LAST_N[W-1:0], HALF = HALF_N[W-1:0];

    reg         rx1, rx2;       // synchronizer
    reg [3:0]   bit_n;          // 0 idle, 1 start bit, 2-9 data bits, 10 stop bit
    reg [W-1:0] count;
    reg [7:0]   shift;

    always @(posedge clk) begin
        rx1   <= rx;
        rx2   <= rx1;
        valid <= 1'b0;
        if (rst) begin
            rx1   <= 1'b1;
            rx2   <= 1'b1;
            bit_n <= 4'd0;
        end else if (bit_n == 4'd0) begin
            if (!rx2) begin
                bit_n <= 4'd1;
                count <= {W{1'b0}};
            end
        end else if (count != (bit_n == 4'd1 ? HALF : LAST)) begin
            count <= count + 1'b1;
        end else begin
            count <= {W{1'b0}};
            if (bit_n == 4'd1) begin
                bit_n <= rx2 ? 4'd0 : 4'd2;     // still low mid-bit: a real start bit
            end else if (bit_n != 4'd10) begin
                shift <= {rx2, shift[7:1]};
                bit_n <= bit_n + 4'd1;
            end else begin
                bit_n <= 4'd0;
                if (rx2) begin                  // stop bit
                    data  <= shift;
                    valid <= 1'b1;
                end
            end
        end
    end
endmodule
