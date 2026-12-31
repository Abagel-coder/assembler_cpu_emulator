// Five-stage pipeline (IF ID EX MEM WB) with the same ports as cpu_single. It
// stalls and drops instructions exactly where pipe's timing model does, so it
// takes as many cycles as `pipe --predictor P --ghist-bits GHIST_BITS`, P being
// the predictor PREDICTOR names (with --no-forward when FORWARD is 0):
// - With FORWARD, EX takes operands and flags from the instructions in MEM and
//   WB, and only an instruction right after a LOAD, POP or IN whose result it
//   reads waits, for one cycle. Without it, an instruction waits in ID while
//   one whose result it reads is in EX or MEM.
// - Fetch goes to PC+4, or where the branch predictor sends it. A branch, JMP
//   or CALL is resolved in EX and a RET in MEM; when fetch went the wrong way,
//   the instructions fetched behind it are dropped.
// - SP is kept in EX, so stack instructions never wait for each other.
// - EX detects halts and faults, which take effect in WB; the instructions
//   behind them are dropped.
// Memory has block-RAM timing: the core presents imem_addr, dmem_addr and any
// write before a clock edge and reads imem_rdata and dmem_rdata after it. Loads
// and RET present their address in EX and get the data in MEM; stores write
// from EX. The three instructions after a store do not see it if it changes
// them. While con_ready is low, a console access in MEM holds the pipeline.
// The predictor's tables are cleared while rst is high, which takes 1024 cycles.
// With ICACHE_SIZE or DCACHE_SIZE set, the cycles are also pipe's with --l1i or
// --l1d SIZE:ASSOC:BLOCK, --repl lru or fifo and --miss-penalty MISS_PENALTY.
// The caches are pipe's: tags and replacement order only, while instructions
// and data still come from memory. An instruction that misses in the I-cache
// waits in IF for MISS_PENALTY cycles in which the pipeline does not stall; a
// LOAD, STORE, PUSH, POP, CALL or RET that misses in the D-cache holds the
// pipeline in MEM for MISS_PENALTY cycles. As in pipe, device addresses and
// faulting accesses look up the D-cache too, and fetches behind a mispredicted
// branch never touch the I-cache.
// With RAM_HOLE 1 there is no RAM at 0x8000-0xBFFF: a fetch or an access there
// faults like one past 64 KB.
module cpu_pipe #(
    parameter FORWARD      = 1,
    parameter PREDICTOR    = 0,     // 0 none, 1 static, 2 1bit, 3 2bit, 4 gshare, 5 tournament, 6 tournament3
    parameter GHIST_BITS   = 8,     // 1 to 10
    parameter ICACHE_SIZE  = 0,     // bytes; 0: no I-cache
    parameter ICACHE_ASSOC = 1,
    parameter ICACHE_BLOCK = 16,    // bytes
    parameter DCACHE_SIZE  = 0,     // bytes; 0: no D-cache
    parameter DCACHE_ASSOC = 1,
    parameter DCACHE_BLOCK = 16,    // bytes
    parameter CACHE_FIFO   = 0,     // 1: FIFO replacement, 0: LRU
    parameter MISS_PENALTY = 10,    // 2 or more
    parameter RAM_HOLE     = 0      // 1: no RAM at 0x8000-0xBFFF
) (
    input              clk,
    input              rst,

    output     [15:2]  imem_addr,
    input      [31:0]  imem_rdata,
    output     [15:2]  dmem_addr,
    output     [31:0]  dmem_wdata,
    output             dmem_we,
    input      [31:0]  dmem_rdata,

    output             con_dec,
    output             con_chr,
    output             con_rd,
    output     [31:0]  con_wdata,
    input      [31:0]  con_rdata,
    input              con_ready,

    output reg         retire,
    output reg [31:0]  retire_pc,
    output reg [31:0]  retire_insn,
    output reg         retire_we,
    output reg [15:2]  retire_waddr,
    output reg [31:0]  retire_wdata,
    output reg         retire_dec,
    output reg         retire_chr,
    output reg [37:0]  retire_pred,   // taken, hit, target[15:2], hist, bim, gsh, ch, ch3
    output reg [1:0]   retire_miss,   // the I-cache and the D-cache missed
    output reg [31:0]  arch_pc,
    output     [255:0] arch_regs,
    output reg [31:0]  arch_sp,
    output     [3:0]   arch_flags,
    output reg         halted,
    output reg [1:0]   halt_cause
);
    `include "isa.vh"

    localparam [1:0] SRC_EX = 2'd0, SRC_RAM = 2'd1, SRC_CON = 2'd2;   // source of WB's value
    localparam       P_NONE = 0, P_1BIT = 2, P_2BIT = 3, P_GSHARE = 4, P_TOUR = 5, P_TOUR3 = 6;
    localparam [9:0] HIST_MASK = (10'd1 << GHIST_BITS) - 10'd1;
    localparam       IWB = ICACHE_ASSOC > 1 ? $clog2(ICACHE_ASSOC) : 1;
    localparam       DWB = DCACHE_ASSOC > 1 ? $clog2(DCACHE_ASSOC) : 1;
    localparam       PW  = $clog2(MISS_PENALTY + 1);

    // pipe's view of an opcode: what it reads and writes, and whether its
    // result only exists after MEM.
    function reads_rd(input [5:0] op);
        case (op)
            OP_ADD, OP_SUB, OP_MUL, OP_DIV, OP_AND, OP_OR, OP_XOR, OP_NOT, OP_SHL, OP_SHR,
            OP_MAC4, OP_STORE, OP_PUSH, OP_OUT: reads_rd = 1'b1;
            default:                            reads_rd = 1'b0;
        endcase
    endfunction

    function reads_rs(input [5:0] op);
        case (op)
            OP_ADD, OP_SUB, OP_MUL, OP_DIV, OP_AND, OP_OR, OP_XOR, OP_SHL, OP_SHR,
            OP_MAC4, OP_MOV, OP_LOAD, OP_STORE: reads_rs = 1'b1;
            default:                            reads_rs = 1'b0;
        endcase
    endfunction

    function writes_rd(input [5:0] op);
        case (op)
            OP_ADD, OP_SUB, OP_MUL, OP_DIV, OP_AND, OP_OR, OP_XOR, OP_NOT, OP_SHL, OP_SHR,
            OP_MAC4, OP_MOV, OP_LOAD, OP_LOADI, OP_POP, OP_IN: writes_rd = 1'b1;
            default:                                           writes_rd = 1'b0;
        endcase
    endfunction

    function sets_flags(input [5:0] op);
        case (op)
            OP_ADD, OP_SUB, OP_MUL, OP_DIV, OP_AND, OP_OR, OP_XOR, OP_NOT, OP_SHL, OP_SHR:
                     sets_flags = 1'b1;
            default: sets_flags = 1'b0;
        endcase
    endfunction

    function reads_flags(input [5:0] op);
        reads_flags = op == OP_JZ || op == OP_JNZ || op == OP_JG || op == OP_JL;
    endfunction

    function is_load(input [5:0] op);
        is_load = op == OP_LOAD || op == OP_POP || op == OP_IN;
    endfunction

    // Does instruction c read a register or flag that instruction p writes?
    function depends(input [5:0] c_op, input [2:0] c_rd, input [2:0] c_rs,
                     input [2:0] c_rt, input [5:0] p_op, input [2:0] p_rd);
        depends = (writes_rd(p_op) && ((reads_rd(c_op) && p_rd == c_rd) ||
                                       (reads_rs(c_op) && p_rd == c_rs) ||
                                       (c_op == OP_MAC4 && p_rd == c_rt))) ||
                  (sets_flags(p_op) && reads_flags(c_op));
    endfunction

    // pipe's predictor tables, updated for a conditional branch that went the
    // way t says, from the entries it was predicted with: bim (bimodal, or 1-bit),
    // gsh (gshare), ch (2-way chooser, 2 or more picks gshare) and ch3 (3-way
    // scores for static, bimodal and gshare). bt and gt: the bimodal and gshare
    // entries said taken; ct: the 2-way chooser picks gshare.
    function [1:0] sat(input [1:0] c, input up);
        if (up) sat = c == 2'd3 ? c : c + 2'd1;
        else    sat = c == 2'd0 ? c : c - 2'd1;
    endfunction

    function [1:0] next_bim(input [1:0] bim, input t);
        next_bim = PREDICTOR == P_1BIT ? {1'b0, t} : sat(bim, t);
    endfunction

    function [1:0] next_ch(input [1:0] ch, input bt, input gt, input t);
        next_ch = (bt == t) != (gt == t) ? sat(ch, gt == t) : ch;
    endfunction

    function [5:0] next_ch3(input [5:0] ch3, input bt, input gt, input t);
        next_ch3 = {sat(ch3[5:4], !t), sat(ch3[3:2], bt == t), sat(ch3[1:0], gt == t)};
    endfunction

    function predict(input [1:0] bim, input gt, input ct, input [5:0] ch3);
        case (PREDICTOR)
            P_1BIT:   predict = bim[0];
            P_2BIT:   predict = bim[1];
            P_GSHARE: predict = gt;
            P_TOUR:   predict = ct ? gt : bim[1];
            P_TOUR3:  predict = ch3[1:0] >= ch3[3:2] && ch3[1:0] >= ch3[5:4] ? gt :
                                ch3[3:2] >= ch3[5:4] ? bim[1] : 1'b0;
            default:  predict = 1'b0;
        endcase
    endfunction

    reg  [31:0] pc;             // next fetch
    reg  [31:0] sp;             // after the instructions that have left EX
    reg         fetch_off;      // a halt or fault has passed EX
    reg         fz, fc, fo, fn; // after the last retired instruction
    reg  [9:0]  hist;           // conditional branch outcomes as fetch predicted them, newest in bit 0
    reg         ic_wait;        // the instruction in IF missed in the I-cache
    reg  [PW-1:0] ic_left;      // cycles without a stall it still waits
    reg  [PW-1:0] dm_left;      // cycles the instruction in MEM still waits for the D-cache

    // Pipeline registers, named for the stage that uses them: d_ ID, e_ EX,
    // m_ MEM, w_ WB. *_bad marks an instruction fetched from a bad address.
    // *_taken: the predictor said taken, so fetch went to *_target if *_hit
    // (the BTB had an entry) and to PC+4 if not. *_hist and the entries
    // *_bim, *_gsh, *_ch and *_ch3 are what the prediction was made from.
    // *_ict: the I-cache hit in way *_icw, which becomes the newest in EX;
    // *_icm and *_dcm: the I-cache and the D-cache missed.
    reg         d_valid, d_bad, d_taken, d_hit, d_ict, d_icm;
    reg  [31:0] d_pc, d_insn;
    reg  [13:0] d_target;
    reg  [9:0]  d_hist;
    reg  [1:0]  d_bim, d_gsh, d_ch;
    reg  [5:0]  d_ch3;
    reg  [IWB-1:0] d_icw;

    reg         e_valid, e_bad, e_taken, e_hit, e_ict, e_icm;
    reg  [31:0] e_pc, e_insn, e_a, e_b, e_t;
    reg  [2:0]  e_zon;          // Z O N as read in ID
    reg  [13:0] e_target;
    reg  [9:0]  e_hist;
    reg  [1:0]  e_bim, e_gsh, e_ch;
    reg  [5:0]  e_ch3;
    reg  [IWB-1:0] e_icw;

    reg         m_valid, m_bad, m_rd_we, m_zn_we, m_co_we, m_ram_we,
                m_dec, m_chr, m_rdc, m_ret, m_stop, m_taken, m_hit, m_icm, m_dcm;
    reg  [1:0]  m_src, m_cause;
    reg  [3:0]  m_flags;        // Z C O N
    reg  [15:2] m_addr;
    reg  [31:0] m_pc, m_insn, m_val, m_wdata, m_next_pc, m_sp;
    reg  [13:0] m_target;
    reg  [9:0]  m_hist;
    reg  [1:0]  m_bim, m_gsh, m_ch;
    reg  [5:0]  m_ch3;

    reg         w_valid, w_bad, w_rd_we, w_zn_we, w_co_we, w_ram_we,
                w_dec, w_chr, w_stop, w_icm, w_dcm;
    reg  [1:0]  w_cause;
    reg  [3:0]  w_flags;
    reg  [15:2] w_addr;
    reg  [31:0] w_pc, w_insn, w_val, w_wdata, w_next_pc, w_sp;
    reg  [37:0] w_pred;

    wire        dhold = dm_left != {PW{1'b0}};
    wire        hold  = dhold || ((m_dec || m_chr || m_rdc) && !con_ready);   // MEM waits

    // ID
    wire [5:0]  d_op = d_insn[31:26];
    wire [2:0]  d_rd = d_insn[25:23];
    wire [2:0]  d_rs = d_insn[22:20];
    wire [2:0]  d_rt = d_insn[19:17];      // MAC4 only
    wire [2:0]  w_rd = w_insn[25:23];
    wire [31:0] rf_a, rf_b, rf_t;

    // Written in WB and read in ID; reading the register being written gives
    // the new value.
    regfile u_rf (
        .clk(clk), .rst(rst), .we(!halted && !hold && w_rd_we), .waddr(w_rd), .wdata(w_val),
        .raddr_a(d_rd), .raddr_b(d_rs), .raddr_c(d_rt),
        .rdata_a(rf_a), .rdata_b(rf_b), .rdata_c(rf_t), .regs(arch_regs)
    );

    wire [31:0] d_a   = w_rd_we && w_rd == d_rd ? w_val : rf_a;
    wire [31:0] d_b   = w_rd_we && w_rd == d_rs ? w_val : rf_b;
    wire [31:0] d_t   = w_rd_we && w_rd == d_rt ? w_val : rf_t;
    wire [2:0]  d_zon = {w_zn_we ? w_flags[3] : fz, w_co_we ? w_flags[1] : fo,
                         w_zn_we ? w_flags[0] : fn};

    wire [5:0]  e_op  = e_insn[31:26];
    wire [2:0]  e_rd  = e_insn[25:23];
    wire [2:0]  e_rs  = e_insn[22:20];
    wire [2:0]  e_rt  = e_insn[19:17];
    wire [5:0]  m_op  = m_insn[31:26];
    wire [2:0]  m_rd  = m_insn[25:23];
    wire        dep_e = e_valid && depends(d_op, d_rd, d_rs, d_rt, e_op, e_rd);
    wire        dep_m = m_valid && depends(d_op, d_rd, d_rs, d_rt, m_op, m_rd);
    wire        stall = d_valid && (FORWARD != 0 ? dep_e && is_load(e_op) : dep_e || dep_m);

    // EX
    wire        fwd   = FORWARD != 0;
    wire [31:0] e_imm = {{12{e_insn[19]}}, e_insn[19:0]};
    wire [31:0] e_pc4 = e_pc + 32'd4;
    wire [31:0] a     = fwd && m_rd_we && m_rd == e_rd ? m_val :
                        fwd && w_rd_we && w_rd == e_rd ? w_val : e_a;
    wire [31:0] b     = fwd && m_rd_we && m_rd == e_rs ? m_val :
                        fwd && w_rd_we && w_rd == e_rs ? w_val : e_b;
    wire [31:0] t     = fwd && m_rd_we && m_rd == e_rt ? m_val :
                        fwd && w_rd_we && w_rd == e_rt ? w_val : e_t;
    wire        xz    = fwd && m_zn_we ? m_flags[3] : fwd && w_zn_we ? w_flags[3] : e_zon[2];
    wire        xo    = fwd && m_co_we ? m_flags[1] : fwd && w_co_we ? w_flags[1] : e_zon[1];
    wire        xn    = fwd && m_zn_we ? m_flags[0] : fwd && w_zn_we ? w_flags[0] : e_zon[0];

    wire [31:0] y, mac_y;
    wire        alu_z, alu_n, alu_c, alu_o;

    alu u_alu (
        .op(e_op), .a(a), .b(b), .y(y), .z(alu_z), .n(alu_n), .c(alu_c), .o(alu_o)
    );

    mac4 u_mac4 (.acc(a), .a(b), .b(t), .y(mac_y));

    wire        mem_op  = e_op == OP_LOAD || e_op == OP_STORE || e_op == OP_PUSH ||
                          e_op == OP_POP  || e_op == OP_CALL  || e_op == OP_RET;
    wire [31:0] addr    = e_op == OP_LOAD                    ? b + e_imm :
                          e_op == OP_STORE                   ? a + e_imm :
                          e_op == OP_PUSH || e_op == OP_CALL ? sp - 32'd4 : sp;
    wire        addr_ok = addr[1:0] == 2'd0 && addr[31:16] == 16'd0 &&
                          (RAM_HOLE == 0 || addr[15:14] != 2'b10);
    wire        mmio    = addr[31:4] == MMIO_PAGE;
    wire [31:0] wdata   = e_op == OP_CALL ? e_pc4 : e_op == OP_STORE ? b : a;

    reg         rd_we, zn_we, co_we, sp_we, ram_we, dec, chr, rdc, ret, stop;
    reg  [1:0]  src, cause;
    reg  [31:0] val, sp_val, next_pc;

    always @(*) begin
        rd_we   = 1'b0;
        val     = y;
        src     = SRC_EX;
        zn_we   = 1'b0;
        co_we   = 1'b0;
        sp_we   = 1'b0;
        sp_val  = addr;
        ram_we  = 1'b0;
        dec     = 1'b0;
        chr     = 1'b0;
        rdc     = 1'b0;
        ret     = 1'b0;
        next_pc = e_pc4;
        stop    = 1'b0;
        cause   = CAUSE_HALT;

        case (e_op)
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
                rd_we = 1'b1;
                val   = mac_y;
            end
            OP_MOV: begin
                rd_we = 1'b1;
                val   = b;
            end
            OP_LOADI: begin
                rd_we = 1'b1;
                val   = e_imm;
            end
            OP_LOAD: begin
                rd_we = 1'b1;
                if (!mmio) begin
                    src = SRC_RAM;
                end else if (addr[3:0] == MMIO_IN) begin
                    src = SRC_CON;
                    rdc = 1'b1;
                end else begin
                    val = 32'd0;
                end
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
                src    = SRC_RAM;
                sp_we  = 1'b1;
                sp_val = sp + 32'd4;
            end
            OP_JMP: next_pc = e_imm;
            OP_JZ:  if (xz) next_pc = e_imm;
            OP_JNZ: if (!xz) next_pc = e_imm;
            OP_JG:  if (!xz && xn == xo) next_pc = e_imm;
            OP_JL:  if (xn != xo) next_pc = e_imm;
            OP_CALL: begin
                ram_we  = 1'b1;
                sp_we   = 1'b1;
                next_pc = e_imm;
            end
            OP_RET: begin
                ret    = 1'b1;
                sp_we  = 1'b1;
                sp_val = sp + 32'd4;
            end
            OP_IN: begin
                rd_we = 1'b1;
                src   = SRC_CON;
                rdc   = 1'b1;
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
            ret     = 1'b0;
            next_pc = e_pc4;
            stop    = 1'b1;
            cause   = CAUSE_BADADDR;
        end
        if (e_bad) begin
            stop  = 1'b1;
            cause = CAUSE_BADADDR;
        end
    end

    // Fetch went the wrong way if the next PC is not where it went, and also,
    // as pipe counts it, when it was told taken but the BTB had no target.
    wire [31:0] e_went     = e_taken && e_hit ? {16'd0, e_target, 2'd0} : e_pc4;
    wire [31:0] m_went     = m_taken && m_hit ? {16'd0, m_target, 2'd0} : m_pc + 32'd4;
    wire        m_redirect = m_ret && (dmem_rdata != m_went || (m_taken && !m_hit));
    wire        e_live     = e_valid && !m_redirect;
    wire        e_stop     = e_live && stop;
    wire        e_jump     = e_live && !stop && e_op != OP_RET &&
                             (next_pc != e_went || (e_taken && !e_hit));
    wire        flush      = m_redirect || e_jump || e_stop;   // drops what is in IF and ID

    // Branch prediction, as in pipe: PREDICTOR picks how JZ, JNZ, JG and JL are
    // predicted, JMP, CALL and RET are predicted taken, and a 1024-entry BTB
    // gives the target. pipe updates its tables at fetch with the real outcome;
    // here a branch writes them in EX, so fetch counts the branches in ID and
    // EX at their predicted direction, which is their outcome whenever the
    // instruction in IF is on the right path.
    wire        fetch_ok = pc[1:0] == 2'd0 && pc[31:16] == 16'd0 && (RAM_HOLE == 0 || pc[15:14] != 2'b10);
    wire        live     = !rst && !halted;

    // An instruction that misses in the I-cache waits in IF and fills its line
    // as it leaves; one that hits makes its way the newest from EX, where it can
    // no longer be dropped.
    wire           ic_hit;
    wire [IWB-1:0] ic_way;
    wire           ic_look  = ICACHE_SIZE != 0 && fetch_ok && !fetch_off;
    wire           ic_ready = !ic_look || (ic_wait ? ic_left == {PW{1'b0}} : ic_hit);
    wire [5:0]  f_op     = imem_rdata[31:26];
    wire        f_br     = fetch_ok && reads_flags(f_op);
    wire        f_jmp    = fetch_ok && (f_op == OP_JMP || f_op == OP_CALL || f_op == OP_RET);
    wire        d_br     = d_valid && reads_flags(d_op);
    wire        e_br     = e_valid && reads_flags(e_op);
    wire [9:0]  f_bi     = pc[11:2];
    wire [9:0]  f_hm     = hist & HIST_MASK;
    wire [9:0]  d_hm     = d_hist & HIST_MASK;
    wire [9:0]  e_hm     = e_hist & HIST_MASK;
    wire [9:0]  f_gi     = f_bi ^ f_hm;
    wire [9:0]  d_gi     = d_pc[11:2] ^ d_hm;
    wire [9:0]  e_gi     = e_pc[11:2] ^ e_hm;
    wire [1:0]  rd_bim, rd_gsh, rd_ch;
    wire [5:0]  rd_ch3;
    wire [18:0] rd_btb;         // valid, PC[15:12], target[15:2]

    wire [1:0]  f_bim = d_br && d_pc[11:2] == f_bi ? next_bim(d_bim, d_taken) :
                        e_br && e_pc[11:2] == f_bi ? next_bim(e_bim, e_taken) : rd_bim;
    wire [1:0]  f_gsh = d_br && d_gi == f_gi ? sat(d_gsh, d_taken) :
                        e_br && e_gi == f_gi ? sat(e_gsh, e_taken) : rd_gsh;
    wire [1:0]  f_ch  = d_br && d_hm == f_hm ? next_ch(d_ch, d_bim[1], d_gsh[1], d_taken) :
                        e_br && e_hm == f_hm ? next_ch(e_ch, e_bim[1], e_gsh[1], e_taken) : rd_ch;
    wire [5:0]  f_ch3 = d_br && d_pc[11:2] == f_bi ? next_ch3(d_ch3, d_bim[1], d_gsh[1], d_taken) :
                        e_br && e_pc[11:2] == f_bi ? next_ch3(e_ch3, e_bim[1], e_gsh[1], e_taken) : rd_ch3;
    wire        f_hit   = rd_btb[18] && rd_btb[17:14] == pc[15:12];
    wire        f_taken = PREDICTOR != P_NONE && (f_br ? predict(f_bim, f_gsh[1], f_ch[1], f_ch3) : f_jmp);
    wire [31:0] f_next  = f_taken && f_hit ? {16'd0, rd_btb[13:0], 2'd0} : pc + 32'd4;
    wire [31:0] pc_next = m_redirect ? dmem_rdata : e_jump ? next_pc : stall || !ic_ready ? pc : f_next;

    wire        taken     = next_pc != e_pc4;   // what the branch in EX did, as pipe sees it
    wire [9:0]  hist_next = m_redirect ? m_hist :
                            e_jump ? (reads_flags(e_op) ? {e_hist[8:0], taken} : e_hist) :
                            !flush && !stall && ic_ready && !fetch_off && f_br ? {hist[8:0], f_taken} : hist;

    // Table addresses for the instruction in IF next cycle.
    wire [15:2] pc_after   = rst ? 14'd0 : halted || hold ? pc[15:2] : pc_next[15:2];
    wire [9:0]  hm_after   = rst ? 10'd0 : (halted || hold ? hist : hist_next) & HIST_MASK;
    wire        bp_we      = live && !hold && e_live && reads_flags(e_op);
    wire        btb_we     = live && !hold && (m_redirect ? dmem_rdata != m_pc + 32'd4 : e_jump && taken);

    pred_table #(.WIDTH(2), .INIT(PREDICTOR == P_1BIT ? 2'd0 : 2'd2)) u_bim (
        .clk(clk), .rst(rst), .raddr(pc_after[11:2]), .rdata(rd_bim),
        .we(bp_we), .waddr(e_pc[11:2]), .wdata(next_bim(e_bim, taken))
    );

    pred_table #(.WIDTH(2), .INIT(2'd2)) u_gsh (
        .clk(clk), .rst(rst), .raddr(pc_after[11:2] ^ hm_after), .rdata(rd_gsh),
        .we(bp_we), .waddr(e_gi), .wdata(sat(e_gsh, taken))
    );

    pred_table #(.WIDTH(2), .INIT(2'd1)) u_ch (
        .clk(clk), .rst(rst), .raddr(hm_after), .rdata(rd_ch),
        .we(bp_we), .waddr(e_hm), .wdata(next_ch(e_ch, e_bim[1], e_gsh[1], taken))
    );

    pred_table #(.WIDTH(6), .INIT(6'b10_01_01)) u_ch3 (
        .clk(clk), .rst(rst), .raddr(pc_after[11:2]), .rdata(rd_ch3),
        .we(bp_we), .waddr(e_pc[11:2]), .wdata(next_ch3(e_ch3, e_bim[1], e_gsh[1], taken))
    );

    pred_table #(.WIDTH(19)) u_btb (
        .clk(clk), .rst(rst), .raddr(pc_after[11:2]), .rdata(rd_btb),
        .we(btb_we), .waddr(m_redirect ? m_pc[11:2] : e_pc[11:2]),
        .wdata(m_redirect ? {1'b1, m_pc[15:12], dmem_rdata[15:2]} : {1'b1, e_pc[15:12], next_pc[15:2]})
    );

    assign imem_addr  = pc_after;
    // The D-cache is looked up as an access leaves EX; on a miss the access
    // keeps its address on the data port while it waits in MEM.
    wire           dc_hit;
    wire [DWB-1:0] dc_way;
    wire           dc_acc   = DCACHE_SIZE != 0 && live && !hold && e_live && mem_op;
    wire           ic_fill  = live && !hold && ic_wait && !flush && !stall && ic_ready;
    wire           ic_touch = live && !hold && e_live && e_ict;

    generate
        if (ICACHE_SIZE != 0) begin : g_icache
            cache_tags #(.SIZE(ICACHE_SIZE), .WAYS(ICACHE_ASSOC), .BLOCK(ICACHE_BLOCK),
                         .FIFO(CACHE_FIFO)) u_icache (
                .clk(clk), .rst(rst), .addr(pc), .hit(ic_hit), .hit_way(ic_way),
                .upd(ic_fill || ic_touch), .upd_miss(ic_fill), .u_addr(ic_fill ? pc : e_pc),
                .u_way(e_icw)
            );
        end else begin : g_no_icache
            wire unused = ic_fill | ic_touch | |e_icw;
            assign ic_hit = 1'b0;
            assign ic_way = {IWB{1'b0}};
        end
        if (DCACHE_SIZE != 0) begin : g_dcache
            cache_tags #(.SIZE(DCACHE_SIZE), .WAYS(DCACHE_ASSOC), .BLOCK(DCACHE_BLOCK),
                         .FIFO(CACHE_FIFO)) u_dcache (
                .clk(clk), .rst(rst), .addr(addr), .hit(dc_hit), .hit_way(dc_way),
                .upd(dc_acc), .upd_miss(!dc_hit), .u_addr(addr), .u_way(dc_way)
            );
        end else begin : g_no_dcache
            wire unused = |dc_way;
            assign dc_hit = 1'b0;
            assign dc_way = {DWB{1'b0}};
        end
    endgenerate

    always @(posedge clk)
        if (rst)                    dm_left <= {PW{1'b0}};
        else if (dhold)             dm_left <= dm_left - 1'b1;
        else if (!halted && !hold)  dm_left <= dc_acc && !dc_hit ? MISS_PENALTY[PW-1:0] : {PW{1'b0}};

    assign dmem_addr  = dhold ? m_addr : addr[15:2];
    assign dmem_wdata = wdata;
    assign dmem_we    = live && !hold && e_live && ram_we;
    assign con_wdata  = m_wdata;
    assign con_dec    = live && m_dec && !dhold;
    assign con_chr    = live && m_chr && !dhold;
    assign con_rd     = live && m_rdc && !dhold;
    assign arch_flags = {fz, fc, fo, fn};

    always @(posedge clk) begin
        retire <= 1'b0;
        if (rst) begin
            pc               <= 32'd0;
            sp               <= 32'h0001_0000;
            fetch_off        <= 1'b0;
            {fz, fc, fo, fn} <= 4'd0;
            hist             <= 10'd0;
            ic_wait          <= 1'b0;
            d_valid          <= 1'b0;
            e_valid          <= 1'b0;
            {m_valid, m_rd_we, m_zn_we, m_co_we, m_ram_we, m_dec, m_chr, m_rdc, m_ret,
             m_stop}         <= 10'd0;
            {w_valid, w_rd_we, w_zn_we, w_co_we} <= 4'd0;
            arch_pc          <= 32'd0;
            arch_sp          <= 32'h0001_0000;
            halted           <= 1'b0;
            halt_cause       <= CAUSE_HALT;
            retire_pc        <= 32'd0;
            retire_insn      <= 32'd0;
        end else if (!halted && !hold) begin
            // IF
            pc   <= pc_next;
            hist <= hist_next;
            if (e_stop) fetch_off <= 1'b1;

            if (flush || !ic_look) begin
                ic_wait <= 1'b0;
            end else if (!ic_wait) begin
                if (!ic_hit) begin
                    ic_wait <= 1'b1;
                    ic_left <= stall ? MISS_PENALTY[PW-1:0] : MISS_PENALTY[PW-1:0] - 1'b1;
                end
            end else if (ic_left == {PW{1'b0}}) begin
                if (!stall) ic_wait <= 1'b0;
            end else if (!stall) begin
                ic_left <= ic_left - 1'b1;
            end

            if (flush) begin
                d_valid <= 1'b0;
            end else if (!stall) begin
                d_valid  <= !fetch_off && ic_ready;
                d_ict    <= ic_look && !ic_wait;
                d_icm    <= ic_look && ic_wait;
                d_icw    <= ic_way;
                d_pc     <= pc;
                d_insn   <= fetch_ok ? imem_rdata : 32'd0;
                d_bad    <= !fetch_ok;
                d_taken  <= f_taken;
                d_hit    <= f_hit;
                d_target <= rd_btb[13:0];
                d_hist   <= hist;
                d_bim    <= f_bim;
                d_gsh    <= f_gsh;
                d_ch     <= f_ch;
                d_ch3    <= f_ch3;
            end

            // ID
            e_valid  <= d_valid && !flush && !stall;
            e_pc     <= d_pc;
            e_insn   <= d_insn;
            e_bad    <= d_bad;
            e_a      <= d_a;
            e_b      <= d_b;
            e_t      <= d_t;
            e_zon    <= d_zon;
            e_taken  <= d_taken;
            e_hit    <= d_hit;
            e_target <= d_target;
            e_hist   <= d_hist;
            e_bim    <= d_bim;
            e_gsh    <= d_gsh;
            e_ch     <= d_ch;
            e_ch3    <= d_ch3;
            e_ict    <= d_ict;
            e_icm    <= d_icm;
            e_icw    <= d_icw;

            // EX
            if (e_live && sp_we) sp <= sp_val;
            m_valid   <= e_live;
            m_bad     <= e_bad;
            m_rd_we   <= e_live && rd_we;
            m_zn_we   <= e_live && zn_we;
            m_co_we   <= e_live && co_we;
            m_ram_we  <= e_live && ram_we;
            m_dec     <= e_live && dec;
            m_chr     <= e_live && chr;
            m_rdc     <= e_live && rdc;
            m_ret     <= e_live && ret;
            m_stop    <= e_live && stop;
            m_src     <= src;
            m_cause   <= cause;
            m_flags   <= {alu_z, alu_c, alu_o, alu_n};
            m_addr    <= addr[15:2];
            m_pc      <= e_pc;
            m_insn    <= e_insn;
            m_val     <= val;
            m_wdata   <= wdata;
            m_next_pc <= next_pc;
            m_sp      <= sp_we ? sp_val : sp;
            m_taken   <= e_taken;
            m_hit     <= e_hit;
            m_target  <= e_target;
            m_hist    <= e_hist;
            m_bim     <= e_bim;
            m_gsh     <= e_gsh;
            m_ch      <= e_ch;
            m_ch3     <= e_ch3;
            m_icm     <= e_icm;
            m_dcm     <= DCACHE_SIZE != 0 && mem_op && !dc_hit;

            // MEM
            w_valid   <= m_valid;
            w_bad     <= m_bad;
            w_rd_we   <= m_rd_we;
            w_zn_we   <= m_zn_we;
            w_co_we   <= m_co_we;
            w_ram_we  <= m_ram_we;
            w_dec     <= m_dec;
            w_chr     <= m_chr;
            w_stop    <= m_stop;
            w_cause   <= m_cause;
            w_flags   <= m_flags;
            w_addr    <= m_addr;
            w_pc      <= m_pc;
            w_insn    <= m_insn;
            w_val     <= m_src == SRC_RAM ? dmem_rdata : m_src == SRC_CON ? con_rdata : m_val;
            w_wdata   <= m_wdata;
            w_next_pc <= m_ret ? dmem_rdata : m_next_pc;
            w_sp      <= m_sp;
            w_pred    <= {m_taken, m_hit, m_target, m_hist, m_bim, m_gsh, m_ch, m_ch3};
            w_icm     <= m_icm;
            w_dcm     <= m_dcm;

            // WB
            if (w_zn_we) {fz, fn} <= {w_flags[3], w_flags[0]};
            if (w_co_we) {fc, fo} <= w_flags[2:1];
            if (w_valid) begin
                if (!w_bad) begin
                    retire       <= 1'b1;
                    retire_pc    <= w_pc;
                    retire_insn  <= w_insn;
                    retire_we    <= w_ram_we;
                    retire_waddr <= w_addr;
                    retire_wdata <= w_wdata;
                    retire_dec   <= w_dec;
                    retire_chr   <= w_chr;
                    retire_pred  <= w_pred;
                    retire_miss  <= {w_icm, w_dcm};
                end
                arch_pc <= w_bad ? w_pc : w_next_pc;
                arch_sp <= w_sp;
                if (w_stop) begin
                    halted     <= 1'b1;
                    halt_cause <= w_cause;
                end
            end
        end
    end
endmodule
