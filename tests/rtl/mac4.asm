; MAC4: signed bytes, wrap-around, unchanged flags, repeated registers, and an
; operand from each place the pipeline can forward it from.
        LOADI R7, 0x7F81         ; bytes 0x81 (-127), 0x7F (127)
        LOADI R6, -128           ; 0xFFFFFF80: bytes -128, -1, -1, -1
        LOADI R0, 0
        MAC4  R0, R7, R6
        OUT   R0                 ; 16256 - 127 = 16129
        MAC4  R0, R6, R6
        MAC4  R0, R6, R7
        OUT   R0
        MAC4  R6, R6, R6
        MAC4  R6, R6, R6
        OUT   R6

        LOADI R1, 4096           ; a load right before each operand
        STORE [R1+0], R7
        LOADI R2, 5
        LOADI R3, -3
        LOAD  R2, [R1+0]
        MAC4  R2, R3, R7
        OUT   R2
        LOAD  R3, [R1+0]
        MAC4  R2, R3, R7
        OUT   R2
        LOAD  R4, [R1+0]
        MAC4  R2, R3, R4
        OUT   R2
        LOAD  R4, [R1+0]         ; and one instruction earlier
        NOP
        MAC4  R4, R4, R4
        STORE [R1+4], R4
        LOAD  R5, [R1+4]
        OUT   R5

        LOADI R0, 1              ; 2^31 - 1, plus 1
        LOADI R1, 31
        SHL   R0, R1
        NOT   R0
        LOADI R1, 1
        MAC4  R0, R1, R1
        OUT   R0

        LOADI R2, 0              ; the branches read SUB's flags, not MAC4's
        LOADI R3, 1
        SUB   R3, R1
        MAC4  R2, R1, R1
        JZ    zero
        LOADI R2, 99
zero:   OUT   R2
        LOADI R3, 1
        LOADI R4, 0
        SUB   R4, R3
        MAC4  R5, R4, R4
        MAC4  R2, R0, R3
        JL    less
        LOADI R2, 99
less:   OUT   R2
        .word 0x6D5FFFFF         ; MAC4 R2, R5, R7 with bits 16-0 set
        OUT   R2
        HALT
