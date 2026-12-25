; PUSH, POP, CALL and RET use RAM even at the device addresses 0xE000-0xE00F;
; only LOAD and STORE reach the devices.
        LOADI R1, 1
        LOADI R2, 2045        ; after 2045 pushes SP = 0xE00C
        LOADI R3, 0
fill:
        PUSH  R3
        ADD   R3, R1
        MOV   R4, R3
        SUB   R4, R2
        JNZ   fill
        CALL  sub             ; return address goes to RAM at 0xE008
        PUSH  R2              ; 0xE008, 0xE004, 0xE000
        PUSH  R2
        PUSH  R2
        POP   R5
        POP   R5
        POP   R5
        LOADI R0, 0
drain:
        POP   R4
        ADD   R0, R4
        SUB   R3, R1
        JNZ   drain
        OUT   R0              ; 0 + 1 + ... + 2044 = 2089990
        OUT   R5              ; 2045
        LOADI R7, 0xE000
        LOAD  R6, [R7+0]      ; the device, not the 2045 in RAM: reads 0
        OUT   R6
        HALT
sub:
        RET
