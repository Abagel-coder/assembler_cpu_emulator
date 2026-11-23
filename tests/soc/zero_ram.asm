; Adds up the words from 0xC000 to 0xFFFC, which no program image covers. On
; a freshly loaded machine the sum is 0.
        LOADI R0, 0
        LOADI R1, 0xC000
        LOADI R2, 4096
        LOADI R3, 4
        LOADI R4, 1
loop:
        LOAD  R5, [R1+0]
        ADD   R0, R5
        ADD   R1, R3
        SUB   R2, R4
        JNZ   loop
        OUT   R0
        HALT
