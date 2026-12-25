; skip.asm with one weight per word: nothing to unpack, four times the memory.
; The weights end at 0x8000, the start of the Tang Nano 9K's RAM gap.
; R0 pixel  R1 weight  R2 score  R3 image offset  R4 weight row  R5 pixel word
; R6 40, bytes per weight row  R7 255, also the base for the scores
        LOADI R7, 255
        LOADI R6, 40
        LOADI R3, 0
scan:   LOAD  R5, [R3+0x250]
        LOADI R1, 4
        ADD   R3, R1
        OR    R5, R5
        JNZ   work
        JMP   scan

work:   JL    done
        MOV   R4, R3
        MUL   R4, R6
byte:   MOV   R0, R5
        AND   R0, R7
        JZ    zero

        LOAD  R1, [R4+0x4E0]
        LOAD  R2, [R7+0x101]
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x101], R2

        LOAD  R1, [R4+0x4E4]
        LOAD  R2, [R7+0x105]
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x105], R2

        LOAD  R1, [R4+0x4E8]
        LOAD  R2, [R7+0x109]
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x109], R2

        LOAD  R1, [R4+0x4EC]
        LOAD  R2, [R7+0x10D]
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x10D], R2

        LOAD  R1, [R4+0x4F0]
        LOAD  R2, [R7+0x111]
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x111], R2

        LOAD  R1, [R4+0x4F4]
        LOAD  R2, [R7+0x115]
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x115], R2

        LOAD  R1, [R4+0x4F8]
        LOAD  R2, [R7+0x119]
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x119], R2

        LOAD  R1, [R4+0x4FC]
        LOAD  R2, [R7+0x11D]
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x11D], R2

        LOAD  R1, [R4+0x500]
        LOAD  R2, [R7+0x121]
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x121], R2

        LOAD  R1, [R4+0x504]
        LOAD  R2, [R7+0x125]
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x125], R2

zero:   ADD   R4, R6
        LOADI R1, 8
        SHR   R5, R1
        JZ    scan
        JMP   byte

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
