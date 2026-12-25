// cpu_pipe with 64 KB of block RAM and a serial console. After reset, and after
// each program, it waits on rx for a program, all little-endian:
//   'L', word count (2 bytes), the words (4 bytes each),
//   console input length (2 bytes), the console input
// It clears the rest of RAM and runs the program. Console output goes to tx as
// emu prints it; IN and loads from 0xE008 read decimal numbers from the console
// input the way emu's scanf("%lu") does, and 0 once it runs out. At the halt it
// prints emu's register dump, then 0x00. Like emu, it prints nothing for a NUL
// character, so 0x00 only ever ends a run. PREDICTOR picks the core's branch
// predictor, as in cpu_pipe; the default is pipe's tournament3. RAM_HOLE 1 leaves
// out 0x8000-0xBFFF, for 48 KB of RAM; programs that use it halt there.
module soc #(
    parameter CLKS_PER_BIT = 234,
    parameter IN_BITS      = 10,      // console input: up to 2**IN_BITS bytes
    parameter PREDICTOR    = 6,
    parameter RAM_HOLE     = 0
) (
    input  clk,
    input  rst,
    input  rx,
    output tx,
    output running
);
    localparam [1:0] LOAD = 2'd0, CLEAR = 2'd1, RUN = 2'd2, DUMP = 2'd3;
    localparam [2:0] L_MAGIC = 3'd0, L_NW0 = 3'd1, L_NW1 = 3'd2, L_PROG = 3'd3,
                     L_NI0 = 3'd4, L_NI1 = 3'd5, L_IN = 3'd6;
    localparam [2:0] E_IDLE = 3'd0, E_DIGIT = 3'd1, E_NEXT = 3'd2, E_SEND = 3'd3;
    localparam [2:0] P_IDLE = 3'd0, P_WAIT = 3'd1, P_LOOK = 3'd2, P_NEXT = 3'd3,
                     P_NUM = 3'd4, P_DONE = 3'd5;

    reg  [1:0]  mode;
    reg  [2:0]  ld_state, e_state, p_state;

    assign running = mode == RUN;

    // Serial port. The printer below feeds the transmitter.
    wire [7:0]  rx_data;
    wire        rx_valid, tx_ready;
    reg  [7:0]  e_byte;

    uart_rx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_rx (
        .clk(clk), .rst(rst), .rx(rx), .data(rx_data), .valid(rx_valid)
    );
    uart_tx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_tx (
        .clk(clk), .rst(rst), .data(e_byte), .valid(e_state == E_SEND), .ready(tx_ready), .tx(tx)
    );

    // Core. It is held in reset while a program loads.
    wire [15:2]  imem_addr, dmem_addr;
    wire [31:0]  dmem_wdata, con_wdata, arch_pc, arch_sp;
    wire [255:0] arch_regs;
    wire [3:0]   arch_flags;
    wire         dmem_we, con_dec, con_chr, con_rd, halted;
    reg  [31:0]  imem_rdata, dmem_rdata, p_result;
    wire         con_ready = con_rd ? p_state == P_DONE : e_state == E_IDLE;

    /* verilator lint_off PINCONNECTEMPTY */
    cpu_pipe #(.PREDICTOR(PREDICTOR), .RAM_HOLE(RAM_HOLE)) core (
        .clk(clk), .rst(rst || mode == LOAD || mode == CLEAR),
        .imem_addr(imem_addr), .imem_rdata(imem_rdata),
        .dmem_addr(dmem_addr), .dmem_wdata(dmem_wdata), .dmem_we(dmem_we),
        .dmem_rdata(dmem_rdata),
        .con_dec(con_dec), .con_chr(con_chr), .con_rd(con_rd), .con_wdata(con_wdata),
        .con_rdata(p_result), .con_ready(con_ready),
        .retire(), .retire_pc(), .retire_insn(), .retire_we(), .retire_waddr(),
        .retire_wdata(), .retire_dec(), .retire_chr(), .retire_pred(), .retire_miss(),
        .arch_pc(arch_pc), .arch_regs(arch_regs), .arch_sp(arch_sp), .arch_flags(arch_flags),
        .halted(halted), .halt_cause()
    );
    /* verilator lint_on PINCONNECTEMPTY */

    // RAM: port A fetches; port B serves the core's data accesses, or the loader.
    // Port B's output does not change in a cycle that writes. A fetch of the word
    // port B writes in the same cycle is undefined (no_rw_check), which the
    // pipeline never depends on; otherwise Yosys builds two copies of the RAM.
    (* no_rw_check *)
    reg  [31:0] ram [0:(RAM_HOLE != 0 ? 12288 : 16384) - 1];
    reg  [14:0] ld_next;            // next word the loader writes; 16384 when RAM is full
    reg  [23:0] ld_word;            // the first three bytes of the word being received
    reg  [1:0]  ld_byte;
    reg  [15:0] ld_left;            // words or input bytes still to receive

    wire        ld_we    = mode == CLEAR ? !ld_next[14] :
                           mode == LOAD && ld_state == L_PROG && rx_valid && ld_byte == 2'd3 &&
                           !ld_next[14];
    wire        b_we     = mode == RUN ? dmem_we : ld_we;
    wire [13:0] b_addr   = mode == RUN ? dmem_addr : ld_next[13:0];
    wire [31:0] b_wdata  = mode == RUN ? dmem_wdata : mode == CLEAR ? 32'd0 : {rx_data, ld_word};

    // With RAM_HOLE, the 16 KB from 0xC000 sit right after the 32 KB from 0.
    function [13:0] ram_word(input [13:0] a);
        ram_word = RAM_HOLE != 0 && a[13] ? {2'b10, a[11:0]} : a;
    endfunction

    wire        b_hole   = RAM_HOLE != 0 && b_addr[13:12] == 2'b10;
    wire [13:0] b_word   = ram_word(b_addr);

    always @(posedge clk) imem_rdata <= ram[ram_word(imem_addr)];

    always @(posedge clk)
        if (b_we && !b_hole) ram[b_word] <= b_wdata;
        else dmem_rdata <= ram[b_word];

    // Console input, filled by the loader and read by the parser; up to 256
    // bytes go in LUT RAM, to leave the block RAMs for the rest.
    (* ram_style = IN_BITS > 8 ? "auto" : "distributed" *)
    reg  [7:0]       ibuf [0:(1 << IN_BITS) - 1];
    reg  [IN_BITS:0] in_len, p_pos;
    reg  [7:0]       ib_q;          // the byte at p_pos, one cycle after p_pos settles

    always @(posedge clk) begin
        if (mode == LOAD && ld_state == L_IN && rx_valid && !in_len[IN_BITS])
            ibuf[in_len[IN_BITS-1:0]] <= rx_data;
        ib_q <= ibuf[p_pos[IN_BITS-1:0]];
    end

    // Loader and mode
    reg  [3:0]  d_line;             // dump: 0-7 registers, 8 PC/SP/flags, 9 the closing 0x00
    reg         d_last;

    always @(posedge clk)
        if (rst) begin
            mode     <= LOAD;
            ld_state <= L_MAGIC;
        end else case (mode)
            LOAD: if (rx_valid) case (ld_state)
                L_MAGIC: if (rx_data == "L") ld_state <= L_NW0;
                L_NW0: begin
                    ld_left[7:0] <= rx_data;
                    ld_state     <= L_NW1;
                end
                L_NW1: begin
                    ld_left[15:8] <= rx_data;
                    ld_next       <= 15'd0;
                    ld_byte       <= 2'd0;
                    ld_state      <= {rx_data, ld_left[7:0]} == 16'd0 ? L_NI0 : L_PROG;
                end
                L_PROG: begin
                    ld_word <= {rx_data, ld_word[23:8]};
                    ld_byte <= ld_byte + 2'd1;
                    if (ld_byte == 2'd3) begin
                        if (!ld_next[14]) ld_next <= ld_next + 15'd1;
                        ld_left <= ld_left - 16'd1;
                        if (ld_left == 16'd1) ld_state <= L_NI0;
                    end
                end
                L_NI0: begin
                    ld_left[7:0] <= rx_data;
                    ld_state     <= L_NI1;
                end
                L_NI1: begin
                    ld_left[15:8] <= rx_data;
                    in_len        <= {(IN_BITS + 1){1'b0}};
                    if ({rx_data, ld_left[7:0]} == 16'd0) begin
                        ld_state <= L_MAGIC;
                        mode     <= CLEAR;
                    end else begin
                        ld_state <= L_IN;
                    end
                end
                L_IN: begin
                    if (!in_len[IN_BITS]) in_len <= in_len + 1'b1;
                    ld_left <= ld_left - 16'd1;
                    if (ld_left == 16'd1) begin
                        ld_state <= L_MAGIC;
                        mode     <= CLEAR;
                    end
                end
                default: ld_state <= L_MAGIC;
            endcase
            CLEAR: if (ld_next[14]) mode <= RUN; else ld_next <= ld_next + 15'd1;
            RUN:   if (halted) mode <= DUMP;
            DUMP:  if (e_state == E_IDLE && d_line == 4'd9) mode <= LOAD;
        endcase

    // Input parser: skip white space, an optional sign, then decimal digits.
    // A byte that is not part of a number stays unread, as with scanf.
    reg  [31:0] p_val;
    reg         p_neg, p_any;
    wire        p_end   = p_pos == in_len;
    wire        p_space = ib_q == 8'h20 || (ib_q >= 8'h09 && ib_q <= 8'h0D);
    wire        p_digit = ib_q >= "0" && ib_q <= "9";

    always @(posedge clk)
        if (rst || mode != RUN) begin
            p_state <= P_IDLE;
            p_pos   <= {(IN_BITS + 1){1'b0}};
        end else case (p_state)
            P_IDLE: if (con_rd) begin
                p_val   <= 32'd0;
                p_neg   <= 1'b0;
                p_any   <= 1'b0;
                p_state <= P_LOOK;
            end
            P_WAIT: p_state <= P_LOOK;      // ib_q catches up with p_pos
            P_LOOK:
                if (p_end) begin
                    p_result <= 32'd0;
                    p_state  <= P_DONE;
                end else if (p_space) begin
                    p_pos   <= p_pos + 1'b1;
                    p_state <= P_WAIT;
                end else if (ib_q == "-" || ib_q == "+") begin
                    p_neg   <= ib_q == "-";
                    p_pos   <= p_pos + 1'b1;
                    p_state <= P_NEXT;
                end else begin
                    p_state <= P_NUM;
                end
            P_NEXT: p_state <= P_NUM;
            P_NUM:
                if (!p_end && p_digit) begin
                    p_val   <= {p_val[28:0], 3'd0} + {p_val[30:0], 1'b0} + {28'd0, ib_q[3:0]};
                    p_any   <= 1'b1;
                    p_pos   <= p_pos + 1'b1;
                    p_state <= P_NEXT;
                end else begin
                    p_result <= !p_any ? 32'd0 : p_neg ? 32'd0 - p_val : p_val;
                    p_state  <= P_DONE;
                end
            P_DONE: p_state <= P_IDLE;      // the core takes p_result this cycle
            default: p_state <= P_IDLE;
        endcase

    // Register dump items, in emu's format: "R0 = 7\n" ... "PC = 8  SP = 65536  Z1 C0 O0 N0\n".
    reg  [4:0]  d_pos;
    reg         d_num;
    reg  [7:0]  d_chr;
    reg  [31:0] d_value;

    always @(*) begin
        d_num   = 1'b0;
        d_last  = 1'b0;
        d_chr   = " ";
        d_value = 32'd0;
        if (d_line < 4'd8) begin
            case (d_pos)
                5'd0: d_chr = "R";
                5'd1: d_chr = {4'h3, d_line};                   // "0" + d_line
                5'd3: d_chr = "=";
                5'd5: begin
                    d_num   = 1'b1;
                    d_value = arch_regs[{d_line[2:0], 5'd0} +: 32];
                end
                5'd6: begin
                    d_chr  = "\n";
                    d_last = 1'b1;
                end
                default: ;
            endcase
        end else if (d_line == 4'd8) begin
            case (d_pos)
                5'd0:  d_chr = "P";
                5'd1:  d_chr = "C";
                5'd3:  d_chr = "=";
                5'd5:  begin
                    d_num   = 1'b1;
                    d_value = arch_pc;
                end
                5'd8:  d_chr = "S";
                5'd9:  d_chr = "P";
                5'd11: d_chr = "=";
                5'd13: begin
                    d_num   = 1'b1;
                    d_value = arch_sp;
                end
                5'd16: d_chr = "Z";
                5'd17: d_chr = {7'h18, arch_flags[3]};          // "0" + flag
                5'd19: d_chr = "C";
                5'd20: d_chr = {7'h18, arch_flags[2]};
                5'd22: d_chr = "O";
                5'd23: d_chr = {7'h18, arch_flags[1]};
                5'd25: d_chr = "N";
                5'd26: d_chr = {7'h18, arch_flags[0]};
                5'd27: begin
                    d_chr  = "\n";
                    d_last = 1'b1;
                end
                default: ;
            endcase
        end else begin
            d_chr  = 8'h00;
            d_last = 1'b1;
        end
    end

    always @(posedge clk)
        if (mode != DUMP) begin
            d_line <= 4'd0;
            d_pos  <= 5'd0;
        end else if (e_state == E_IDLE) begin   // the printer takes the current item
            d_pos  <= d_last ? 5'd0 : d_pos + 5'd1;
            if (d_last) d_line <= d_line + 4'd1;
        end

    // Printer: one character, or a number in decimal (with a newline for the
    // core's decimal output), by subtracting powers of ten.
    wire        job     = mode == RUN ? con_dec || con_chr : mode == DUMP;
    wire        job_num = mode == RUN ? con_dec : d_num;
    wire [31:0] job_val = mode == RUN ? con_wdata : d_num ? d_value : {24'd0, d_chr};
    reg  [31:0] e_val;
    reg  [3:0]  e_pow, e_digit;
    reg         e_started, e_nl;
    reg  [2:0]  e_ret;

    function [31:0] pow10(input [3:0] k);
        case (k)
            4'd0:    pow10 = 32'd1;
            4'd1:    pow10 = 32'd10;
            4'd2:    pow10 = 32'd100;
            4'd3:    pow10 = 32'd1000;
            4'd4:    pow10 = 32'd10000;
            4'd5:    pow10 = 32'd100000;
            4'd6:    pow10 = 32'd1000000;
            4'd7:    pow10 = 32'd10000000;
            4'd8:    pow10 = 32'd100000000;
            default: pow10 = 32'd1000000000;
        endcase
    endfunction

    always @(posedge clk)
        if (rst) begin
            e_state <= E_IDLE;
        end else case (e_state)
            E_IDLE: if (job) begin
                e_val <= job_val;
                e_nl  <= mode == RUN && con_dec;
                if (job_num) begin
                    e_pow     <= 4'd9;
                    e_digit   <= 4'd0;
                    e_started <= 1'b0;
                    e_state   <= E_DIGIT;
                end else if (mode == DUMP || job_val[7:0] != 8'h00) begin
                    e_byte  <= job_val[7:0];
                    e_ret   <= E_IDLE;
                    e_state <= E_SEND;
                end
            end
            E_DIGIT:
                if (e_val >= pow10(e_pow)) begin
                    e_val   <= e_val - pow10(e_pow);
                    e_digit <= e_digit + 4'd1;
                end else if (e_digit != 4'd0 || e_started || e_pow == 4'd0) begin
                    e_byte    <= {4'h3, e_digit};                   // "0" + e_digit
                    e_started <= 1'b1;
                    e_ret     <= E_NEXT;
                    e_state   <= E_SEND;
                end else begin
                    e_state <= E_NEXT;
                end
            E_NEXT: begin
                e_digit <= 4'd0;
                if (e_pow != 4'd0) begin
                    e_pow   <= e_pow - 4'd1;
                    e_state <= E_DIGIT;
                end else if (e_nl) begin
                    e_nl    <= 1'b0;
                    e_byte  <= "\n";
                    e_ret   <= E_IDLE;
                    e_state <= E_SEND;
                end else begin
                    e_state <= E_IDLE;
                end
            end
            E_SEND: if (tx_ready) e_state <= e_ret;
            default: e_state <= E_IDLE;
        endcase
endmodule
