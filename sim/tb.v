// Runs a program image on cpu_single, or on cpu_pipe when compiled with -DPIPE,
// with 64 KB of RAM (same-cycle reads for cpu_single, block-RAM timing for
// cpu_pipe) and a stdin/stdout console, then prints the register dump in emu's
// format.
//   vvp build/cpu_single.vvp +hex=<program.hex> [+max_cycles=N]
module tb;
    `include "isa.vh"

    parameter FORWARD      = 1;    // cpu_pipe only
    parameter PREDICTOR    = 0;
    parameter ICACHE_SIZE  = 0;
    parameter ICACHE_ASSOC = 1;
    parameter ICACHE_BLOCK = 16;
    parameter DCACHE_SIZE  = 0;
    parameter DCACHE_ASSOC = 1;
    parameter DCACHE_BLOCK = 16;
    parameter CACHE_FIFO   = 0;
    parameter MISS_PENALTY = 10;

    localparam [31:0] STDIN = 32'h8000_0000, STDERR = 32'h8000_0002;

    reg            clk = 1'b0;
    reg            rst = 1'b1;
    reg  [31:0]    ram [0:16383];
    reg  [31:0]    con_rdata = 32'd0;
    reg  [8*256:1] hexfile;
    integer        max_cycles, cycles = 0, i;

    wire [15:2]  imem_addr, dmem_addr;
    wire [31:0]  dmem_wdata, con_wdata;
    wire         dmem_we, con_dec, con_chr, con_rd;
    wire         retire, halted;
    wire [31:0]  retire_pc, retire_insn, arch_pc, arch_sp;
    wire [255:0] arch_regs;
    wire [3:0]   arch_flags;
    wire [1:0]   halt_cause;

`ifdef PIPE
    reg  [31:0]  imem_rdata, dmem_rdata;
    always @(posedge clk) begin
        imem_rdata <= ram[imem_addr];
        if (!dmem_we) dmem_rdata <= ram[dmem_addr];   // as rtl/soc.v's RAM
    end

    cpu_pipe #(
        .FORWARD(FORWARD), .PREDICTOR(PREDICTOR),
        .ICACHE_SIZE(ICACHE_SIZE), .ICACHE_ASSOC(ICACHE_ASSOC), .ICACHE_BLOCK(ICACHE_BLOCK),
        .DCACHE_SIZE(DCACHE_SIZE), .DCACHE_ASSOC(DCACHE_ASSOC), .DCACHE_BLOCK(DCACHE_BLOCK),
        .CACHE_FIFO(CACHE_FIFO), .MISS_PENALTY(MISS_PENALTY)
    ) dut (
`else
    wire [31:0]  imem_rdata = ram[imem_addr];
    wire [31:0]  dmem_rdata = ram[dmem_addr];

    cpu_single dut (
`endif
        .clk(clk), .rst(rst),
        .imem_addr(imem_addr), .imem_rdata(imem_rdata),
        .dmem_addr(dmem_addr), .dmem_wdata(dmem_wdata), .dmem_we(dmem_we),
        .dmem_rdata(dmem_rdata),
        .con_dec(con_dec), .con_chr(con_chr), .con_rd(con_rd),
        .con_wdata(con_wdata), .con_rdata(con_rdata), .con_ready(1'b1),
        .retire(retire), .retire_pc(retire_pc), .retire_insn(retire_insn),
        .arch_pc(arch_pc), .arch_regs(arch_regs), .arch_sp(arch_sp),
        .arch_flags(arch_flags), .halted(halted), .halt_cause(halt_cause)
    );

    always #5 clk = ~clk;

    always @(posedge clk) begin
        if (dmem_we) ram[dmem_addr] <= dmem_wdata;
        if (con_dec) $write("%0d\n", con_wdata);
        if (con_chr && con_wdata[7:0] != 8'h00) $write("%c", con_wdata[7:0]);
    end

    // Read IN mid-cycle so the value is ready at the edge that commits it.
    always @(negedge clk)
        if (con_rd) begin
            if ($fscanf(STDIN, "%d", con_rdata) != 1) con_rdata = 32'd0;
        end

    always @(negedge clk) begin
        if (halted) begin
            case (halt_cause)
                CAUSE_DIV0:
                    $fdisplay(STDERR, "division by zero at PC=0x%0h", retire_pc);
                CAUSE_ILLEGAL:
                    $fdisplay(STDERR, "illegal opcode 0x%0h at PC=0x%0h",
                              retire_insn[31:26], retire_pc);
                CAUSE_BADADDR:
                    $fdisplay(STDERR, "bad memory access at PC=0x%0h",
                              retire ? retire_pc : arch_pc);
                default: ;
            endcase
            for (i = 0; i < 8; i = i + 1)
                $display("R%0d = %0d", i, arch_regs[32*i +: 32]);
            $display("PC = %0d  SP = %0d  Z%0d C%0d O%0d N%0d", arch_pc, arch_sp,
                     arch_flags[3], arch_flags[2], arch_flags[1], arch_flags[0]);
            $finish(0);
        end
        cycles = cycles + 1;
        if (cycles > max_cycles) begin
            $fdisplay(STDERR, "no halt after %0d cycles", max_cycles);
            $finish(0);
        end
    end

    initial begin
        if (!$value$plusargs("hex=%s", hexfile)) begin
            $fdisplay(STDERR, "usage: vvp <core>.vvp +hex=<program.hex> [+max_cycles=N]");
            $finish(0);
        end
        if (!$value$plusargs("max_cycles=%d", max_cycles)) max_cycles = 10000000;
        $readmemh(hexfile, ram);
        repeat (1024) @(posedge clk);   // cpu_pipe clears its predictor tables
        rst <= 1'b0;
    end
endmodule
