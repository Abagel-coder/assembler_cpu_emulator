// Mirrors include/isa.h and include/device.h. Included inside module bodies.
/* verilator lint_off UNUSEDPARAM */
localparam [5:0] OP_NOP   = 6'h00, OP_HALT  = 6'h01,
                 OP_ADD   = 6'h02, OP_SUB   = 6'h03, OP_MUL   = 6'h04, OP_DIV   = 6'h05,
                 OP_AND   = 6'h06, OP_OR    = 6'h07, OP_XOR   = 6'h08, OP_NOT   = 6'h09,
                 OP_SHL   = 6'h0A, OP_SHR   = 6'h0B,
                 OP_MOV   = 6'h0C, OP_LOAD  = 6'h0D, OP_STORE = 6'h0E, OP_LOADI = 6'h0F,
                 OP_PUSH  = 6'h10, OP_POP   = 6'h11,
                 OP_JMP   = 6'h12, OP_JZ    = 6'h13, OP_JNZ   = 6'h14, OP_JG    = 6'h15,
                 OP_JL    = 6'h16, OP_CALL  = 6'h17, OP_RET   = 6'h18,
                 OP_IN    = 6'h19, OP_OUT   = 6'h1A, OP_MAC4  = 6'h1B;

// Device registers, reached only by LOAD/STORE: MMIO_PAGE is addr[31:4].
localparam [27:0] MMIO_PAGE = 28'h0000E00;
localparam [3:0]  MMIO_OUT  = 4'h0, MMIO_OUTC = 4'h4, MMIO_IN = 4'h8, MMIO_HALT = 4'hC;

localparam [1:0]  CAUSE_HALT = 2'd0, CAUSE_DIV0 = 2'd1, CAUSE_ILLEGAL = 2'd2,
                  CAUSE_BADADDR = 2'd3;
/* verilator lint_on UNUSEDPARAM */
