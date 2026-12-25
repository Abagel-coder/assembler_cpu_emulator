// pipe's cache model: tags and replacement order, no data. SIZE bytes in sets
// of WAYS lines of BLOCK bytes (powers of two, BLOCK at least 4) over the 64 KB
// address space; an address with any of bits 31-16 set never hits. A miss
// fills the set's oldest line: with LRU the one used longest ago, with FIFO the
// one filled longest ago. Empty lines count as the oldest, lowest way first, as
// in cache.c.
module cache_tags #(
    parameter SIZE  = 1024,
    parameter WAYS  = 4,
    parameter BLOCK = 32,
    parameter FIFO  = 0,
    parameter WB    = WAYS > 1 ? $clog2(WAYS) : 1
) (
    input           clk,
    input           rst,
    input  [31:0]   addr,       // lookup
    output          hit,
    output [WB-1:0] hit_way,
    input           upd,        // at the clock edge, an access to u_addr: a miss
    input           upd_miss,   // fills its block, a hit was in way u_way
    input  [31:0]   u_addr,
    input  [WB-1:0] u_way
);
    localparam SETS = SIZE / (BLOCK * WAYS);
    localparam OB   = $clog2(BLOCK);
    localparam SB   = $clog2(SETS);
    localparam SBW  = SB > 0 ? SB : 1;
    localparam TB   = 16 - OB - SB;
    localparam [WB-1:0] OLDEST = {WB{WAYS > 1}};

    reg           valid [0:SETS-1][0:WAYS-1];
    reg  [TB-1:0] tag   [0:SETS-1][0:WAYS-1];
    reg  [WB-1:0] age   [0:SETS-1][0:WAYS-1];   // LRU: 0 for the newest way of the set
    reg  [WB-1:0] next  [0:SETS-1];             // FIFO: the way filled next

    wire [SBW-1:0] ls     = SB > 0 ? addr[OB +: SBW] : {SBW{1'b0}};
    wire [SBW-1:0] us     = SB > 0 ? u_addr[OB +: SBW] : {SBW{1'b0}};
    wire           unused = |{addr[OB-1:0], u_addr[31:16], u_addr[OB-1:0]};

    function [WB-1:0] index_of(input [WAYS-1:0] v);   // the set bit's position
        integer i;
        begin
            index_of = {WB{1'b0}};
            for (i = 0; i < WAYS; i = i + 1)
                if (v[i]) index_of = i[WB-1:0];
        end
    endfunction

    wire [WAYS-1:0] match, oldest;
    genvar g;
    generate
        for (g = 0; g < WAYS; g = g + 1) begin : g_way
            assign match[g]  = valid[ls][g] && tag[ls][g] == addr[15 -: TB];
            assign oldest[g] = age[us][g] == OLDEST;
        end
    endgenerate

    wire [WB-1:0] victim = FIFO != 0 ? next[us] : index_of(oldest);
    wire [WB-1:0] used   = upd_miss ? victim : u_way;   // the way that becomes the newest
    integer       w, s;

    assign hit     = |match && addr[31:16] == 16'd0;
    assign hit_way = index_of(match);

    always @(posedge clk) begin
        if (rst) begin
            for (s = 0; s < SETS; s = s + 1) begin
                next[s] <= {WB{1'b0}};
                for (w = 0; w < WAYS; w = w + 1) begin
                    valid[s][w] <= 1'b0;
                    age[s][w]   <= OLDEST - w[WB-1:0];
                end
            end
        end else if (upd) begin
            if (upd_miss) begin
                valid[us][victim] <= 1'b1;
                tag[us][victim]   <= u_addr[15 -: TB];
                next[us]          <= victim == OLDEST ? {WB{1'b0}} : victim + 1'b1;
            end
            if (FIFO == 0)
                for (w = 0; w < WAYS; w = w + 1)
                    if (w[WB-1:0] == used)
                        age[us][w] <= {WB{1'b0}};
                    else if (age[us][w] < age[us][used])
                        age[us][w] <= age[us][w] + 1'b1;
        end
    end
endmodule
