// Single-cycle implementation of the ISA: one instruction per clock. Memory
// reads must complete in the same cycle, so the RAM lives in the testbench.
module cpu_single (
    input              clk,
    input              rst,

    output     [15:2]  imem_addr,
    input      [31:0]  imem_rdata,
    output     [15:2]  dmem_addr,
    output     [31:0]  dmem_wdata,
    output             dmem_we,
    input      [31:0]  dmem_rdata,

    output             con_dec,      // print con_wdata as a decimal line
    output             con_chr,      // print con_wdata[7:0] as a character
    output             con_rd,       // read an integer into con_rdata
    output     [31:0]  con_wdata,
    input      [31:0]  con_rdata,
    input              con_ready,    // low: the console access waits

    // After a clock edge: retire means one instruction completed at that edge,
    // and arch_* hold the state it left behind.
    output reg         retire,
    output reg [31:0]  retire_pc,
    output reg [31:0]  retire_insn,
    output reg         retire_we,    // it wrote retire_wdata to RAM word retire_waddr,
    output reg [15:2]  retire_waddr,
    output reg [31:0]  retire_wdata,
    output reg         retire_dec,   // or printed retire_wdata as a decimal line,
    output reg         retire_chr,   // or printed its low byte
    output     [31:0]  arch_pc,
    output     [255:0] arch_regs,    // R7..R0
    output     [31:0]  arch_sp,
    output     [3:0]   arch_flags,   // Z C O N
    output reg         halted,
    output reg [1:0]   halt_cause
);
    `include "isa.vh"

    reg  [31:0] pc, sp;
    reg         fz, fc, fo, fn;

    wire [31:0] insn = imem_rdata;
    wire [5:0]  op   = insn[31:26];
    wire [2:0]  rd   = insn[25:23];
    wire [2:0]  rs   = insn[22:20];
    wire [2:0]  rt   = insn[19:17];     // MAC4 only
    wire [31:0] imm  = {{12{insn[19]}}, insn[19:0]};
    wire [31:0] pc4  = pc + 32'd4;

    wire [31:0] a, b, t, alu_y, mac_y;
    wire        alu_z, alu_n, alu_c, alu_o;

    wire        mem_op   = op == OP_LOAD || op == OP_STORE || op == OP_PUSH ||
                           op == OP_POP  || op == OP_CALL  || op == OP_RET;
    wire [31:0] addr     = op == OP_LOAD                  ? b + imm :
                           op == OP_STORE                 ? a + imm :
                           op == OP_PUSH || op == OP_CALL ? sp - 32'd4 : sp;
    wire        addr_ok  = addr[1:0] == 2'd0 && addr[31:16] == 16'd0;
    wire        fetch_ok = pc[1:0] == 2'd0 && pc[31:16] == 16'd0;
    wire        mmio     = addr[31:4] == MMIO_PAGE;
    wire        run      = !rst && !halted && fetch_ok;
    wire        hold     = (con_dec || con_chr || con_rd) && !con_ready;

    reg         rd_we, zn_we, co_we, sp_we, ram_we, dec, chr, rdc, stop;
    reg  [1:0]  cause;
    reg  [31:0] rd_val, sp_val, next_pc;

    regfile u_rf (
        .clk(clk), .rst(rst), .we(run && !hold && rd_we), .waddr(rd), .wdata(rd_val),
        .raddr_a(rd), .raddr_b(rs), .raddr_c(rt), .rdata_a(a), .rdata_b(b), .rdata_c(t),
        .regs(arch_regs)
    );

    alu u_alu (
        .op(op), .a(a), .b(b), .y(alu_y), .z(alu_z), .n(alu_n), .c(alu_c), .o(alu_o)
    );

    mac4 u_mac4 (.acc(a), .a(b), .b(t), .y(mac_y));

    always @(*) begin
        rd_we   = 1'b0;
        rd_val  = alu_y;
        zn_we   = 1'b0;
        co_we   = 1'b0;
        sp_we   = 1'b0;
        sp_val  = addr;
        ram_we  = 1'b0;
        dec     = 1'b0;
        chr     = 1'b0;
        rdc     = 1'b0;
        next_pc = pc4;
        stop    = 1'b0;
        cause   = CAUSE_HALT;

        case (op)
            OP_NOP: ;
            OP_HALT: stop = 1'b1;
            OP_ADD, OP_SUB: begin
                rd_we = 1'b1;
                zn_we = 1'b1;
                co_we = 1'b1;
            end
            OP_MUL, OP_AND, OP_OR, OP_XOR, OP_NOT, OP_SHL, OP_SHR: begin
                rd_we = 1'b1;
                zn_we = 1'b1;
            end
            OP_DIV:
                if (b == 32'd0) begin
                    stop  = 1'b1;
                    cause = CAUSE_DIV0;
                end else begin
                    rd_we = 1'b1;
                    zn_we = 1'b1;
                end
            OP_MAC4: begin          // the flags stay as they were
                rd_we  = 1'b1;
                rd_val = mac_y;
            end
            OP_MOV: begin
                rd_we  = 1'b1;
                rd_val = b;
            end
            OP_LOADI: begin
                rd_we  = 1'b1;
                rd_val = imm;
            end
            OP_LOAD: begin
                rd_we  = 1'b1;
                rd_val = !mmio ? dmem_rdata : addr[3:0] == MMIO_IN ? con_rdata : 32'd0;
                rdc    = mmio && addr[3:0] == MMIO_IN;
            end
            OP_STORE:
                if (!mmio) ram_we = 1'b1;
                else case (addr[3:0])
                    MMIO_OUT:  dec  = 1'b1;
                    MMIO_OUTC: chr  = 1'b1;
                    MMIO_HALT: stop = 1'b1;
                    default: ;
                endcase
            OP_PUSH: begin
                ram_we = 1'b1;
                sp_we  = 1'b1;
            end
            OP_POP: begin
                rd_we  = 1'b1;
                rd_val = dmem_rdata;
                sp_we  = 1'b1;
                sp_val = sp + 32'd4;
            end
            OP_JMP: next_pc = imm;
            OP_JZ:  if (fz) next_pc = imm;
            OP_JNZ: if (!fz) next_pc = imm;
            OP_JG:  if (!fz && fn == fo) next_pc = imm;
            OP_JL:  if (fn != fo) next_pc = imm;
            OP_CALL: begin
                ram_we  = 1'b1;
                sp_we   = 1'b1;
                next_pc = imm;
            end
            OP_RET: begin
                next_pc = dmem_rdata;
                sp_we   = 1'b1;
                sp_val  = sp + 32'd4;
            end
            OP_IN: begin
                rd_we  = 1'b1;
                rd_val = con_rdata;
                rdc    = 1'b1;
            end
            OP_OUT: dec = 1'b1;
            default: begin
                stop  = 1'b1;
                cause = CAUSE_ILLEGAL;
            end
        endcase

        // A bad address cancels the instruction's effects and halts.
        if (mem_op && !addr_ok) begin
            rd_we   = 1'b0;
            sp_we   = 1'b0;
            ram_we  = 1'b0;
            dec     = 1'b0;
            chr     = 1'b0;
            rdc     = 1'b0;
            next_pc = pc4;
            stop    = 1'b1;
            cause   = CAUSE_BADADDR;
        end
    end

    assign imem_addr  = pc[15:2];
    assign dmem_addr  = addr[15:2];
    assign dmem_wdata = op == OP_CALL ? pc4 : op == OP_STORE ? b : a;
    assign dmem_we    = run && ram_we;
    assign con_wdata  = op == OP_STORE ? b : a;
    assign con_dec    = run && dec;
    assign con_chr    = run && chr;
    assign con_rd     = run && rdc;
    assign arch_pc    = pc;
    assign arch_sp    = sp;
    assign arch_flags = {fz, fc, fo, fn};

    always @(posedge clk) begin
        retire <= 1'b0;
        if (rst) begin
            pc               <= 32'd0;
            sp               <= 32'h0001_0000;
            {fz, fc, fo, fn} <= 4'd0;
            halted           <= 1'b0;
            halt_cause       <= CAUSE_HALT;
            retire_pc        <= 32'd0;
            retire_insn      <= 32'd0;
        end else if (!halted && !hold) begin
            if (!fetch_ok) begin
                halted     <= 1'b1;
                halt_cause <= CAUSE_BADADDR;
            end else begin
                retire       <= 1'b1;
                retire_pc    <= pc;
                retire_insn  <= insn;
                retire_we    <= ram_we;
                retire_waddr <= dmem_addr;
                retire_wdata <= dmem_wdata;
                retire_dec   <= dec;
                retire_chr   <= chr;
                pc           <= next_pc;
                if (sp_we) sp <= sp_val;
                if (zn_we) {fz, fn} <= {alu_z, alu_n};
                if (co_we) {fc, fo} <= {alu_c, alu_o};
                if (stop) begin
                    halted     <= 1'b1;
                    halt_cause <= cause;
                end
            end
        end
    end
endmodule
