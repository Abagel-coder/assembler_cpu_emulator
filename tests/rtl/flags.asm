; ADD and SUB set Z C O N; MUL, DIV, logic ops and shifts set only Z and N.
        LOADI R0, -1
        LOADI R1, 1
        ADD   R0, R1          ; 0: Z=1 C=1 O=0 N=0
        JZ    z_ok
        OUT   R1
z_ok:
        LOADI R2, 31
        MOV   R3, R1
        SHL   R3, R2          ; 0x80000000: N=1, C=1 kept
        JL    n_ok            ; N != O
        OUT   R1
n_ok:
        SUB   R3, R1          ; 0x7FFFFFFF: C=0 O=1 N=0
        JL    o_ok            ; N != O: INT_MIN < 1
        OUT   R1
o_ok:
        JG    bad
        OUT   R3
        LOADI R4, 7
        LOADI R5, 6
        MUL   R4, R5          ; 42: O=1 kept
        DIV   R4, R5          ; 7: O=1 kept
        JL    kept
        OUT   R1
kept:
        LOADI R6, 3
        SUB   R6, R4          ; 3 - 7: C=1 (borrow) N=1 O=0
        JG    bad
        OUT   R6
        HALT
bad:
        OUT   R1
        OUT   R1
        HALT
