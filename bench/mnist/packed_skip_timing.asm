; Timing model only, its scores are wrong: each ADD into R0 or R2 stands in for a
; one-cycle packed multiply-accumulate of pixel word R5 with weight word R1 or R6.
; All-zero pixel words are skipped.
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
        ADD   R2, R1
        LOAD  R0, [R7+0x200]
        STORE [R7+0x1FC], R2
        ADD   R0, R6
        STORE [R7+0x200], R0

        LOAD  R1, [R4+0x560]
        LOAD  R2, [R7+0x204]
        LOAD  R6, [R4+0x564]
        ADD   R2, R1
        LOAD  R0, [R7+0x208]
        STORE [R7+0x204], R2
        ADD   R0, R6
        STORE [R7+0x208], R0

        LOAD  R1, [R4+0x568]
        LOAD  R2, [R7+0x20C]
        LOAD  R6, [R4+0x56C]
        ADD   R2, R1
        LOAD  R0, [R7+0x210]
        STORE [R7+0x20C], R2
        ADD   R0, R6
        STORE [R7+0x210], R0

        LOAD  R1, [R4+0x570]
        LOAD  R2, [R7+0x214]
        LOAD  R6, [R4+0x574]
        ADD   R2, R1
        LOAD  R0, [R7+0x218]
        STORE [R7+0x214], R2
        ADD   R0, R6
        STORE [R7+0x218], R0

        LOAD  R1, [R4+0x578]
        LOAD  R2, [R7+0x21C]
        LOAD  R6, [R4+0x57C]
        ADD   R2, R1
        LOAD  R0, [R7+0x220]
        STORE [R7+0x21C], R2
        ADD   R0, R6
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
