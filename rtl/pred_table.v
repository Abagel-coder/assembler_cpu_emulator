// A 1024-entry branch predictor table in block RAM. rdata is the entry at the
// raddr presented before the last clock edge, including a write made at that
// edge. While rst is high the table fills itself with INIT, one entry a cycle.
module pred_table #(
    parameter             WIDTH = 2,
    parameter [WIDTH-1:0] INIT  = {WIDTH{1'b0}}
) (
    input              clk,
    input              rst,
    input  [9:0]       raddr,
    output [WIDTH-1:0] rdata,
    input              we,
    input  [9:0]       waddr,
    input  [WIDTH-1:0] wdata
);
    (* no_rw_check *)
    reg  [WIDTH-1:0] mem [0:1023];
    reg  [WIDTH-1:0] q, fwd_data;
    reg              fwd;
    reg  [9:0]       sweep;

    wire             w  = rst || we;
    wire [9:0]       wa = rst ? sweep : waddr;
    wire [WIDTH-1:0] wd = rst ? INIT : wdata;

    initial sweep = 10'd0;

    always @(posedge clk) begin
        if (rst) sweep <= sweep + 10'd1;
        if (w) mem[wa] <= wd;
        q        <= mem[raddr];
        fwd      <= w && wa == raddr;
        fwd_data <= wd;
    end

    assign rdata = fwd ? fwd_data : q;
endmodule
