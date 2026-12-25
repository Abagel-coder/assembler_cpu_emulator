; MNIST linear classifier with MAC4, all-zero pixel words skipped. A weight word
; holds one class's weights for four pixels, as signed bytes. Data as in plain.asm.
; R0, R2 scores  R1, R6 weights  R3 image offset  R4 weight row  R5 pixel word
; R7 4, also the base for the scores
        LOADI R7, 4
        LOADI R3, 0
scan:   LOAD  R5, [R3+0x250]
        ADD   R3, R7
        OR    R5, R5
        JNZ   work
        JMP   scan

work:   JL    done
        MOV   R4, R3
        LOADI R1, 10
        MUL   R4, R1

        LOAD  R1, [R4+0x558]
        LOAD  R2, [R7+0x1FC]
        LOAD  R6, [R4+0x55C]
        MAC4  R2, R5, R1
        LOAD  R0, [R7+0x200]
        STORE [R7+0x1FC], R2
        MAC4  R0, R5, R6
        STORE [R7+0x200], R0

        LOAD  R1, [R4+0x560]
        LOAD  R2, [R7+0x204]
        LOAD  R6, [R4+0x564]
        MAC4  R2, R5, R1
        LOAD  R0, [R7+0x208]
        STORE [R7+0x204], R2
        MAC4  R0, R5, R6
        STORE [R7+0x208], R0

        LOAD  R1, [R4+0x568]
        LOAD  R2, [R7+0x20C]
        LOAD  R6, [R4+0x56C]
        MAC4  R2, R5, R1
        LOAD  R0, [R7+0x210]
        STORE [R7+0x20C], R2
        MAC4  R0, R5, R6
        STORE [R7+0x210], R0

        LOAD  R1, [R4+0x570]
        LOAD  R2, [R7+0x214]
        LOAD  R6, [R4+0x574]
        MAC4  R2, R5, R1
        LOAD  R0, [R7+0x218]
        STORE [R7+0x214], R2
        MAC4  R0, R5, R6
        STORE [R7+0x218], R0

        LOAD  R1, [R4+0x578]
        LOAD  R2, [R7+0x21C]
        LOAD  R6, [R4+0x57C]
        MAC4  R2, R5, R1
        LOAD  R0, [R7+0x220]
        STORE [R7+0x21C], R2
        MAC4  R0, R5, R6
        STORE [R7+0x220], R0

        JMP   scan

done:   LOADI R5, 4
        LOADI R4, 0
        LOADI R2, 0
        LOAD  R1, [R4+0x200]
best:   ADD   R4, R5
        LOADI R6, 40
        SUB   R6, R4
        JZ    print
        LOAD  R0, [R4+0x200]
        MOV   R6, R1
        SUB   R6, R0
        JL    better
        JMP   best
better: MOV   R1, R0
        MOV   R2, R4
        JMP   best
print:  LOADI R0, 2
        SHR   R2, R0
        OUT   R2
        HALT
