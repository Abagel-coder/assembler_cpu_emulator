; skip_words.asm with two weights per word, w1 * 65536 + w0, so one MUL makes two
; products. The final scores have to fit in 16 bits: pixels are 0-4, weights -31..31.
; Pair sums are at 0x200; the split scores go to 0x214.
; R0 pixel  R1 weight  R2 score  R3 image offset  R4 weight row  R5 pixel word
; R6 20, bytes per weight row  R7 255, also the base for the scores
        LOADI R7, 255
        LOADI R6, 20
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

        LOAD  R1, [R4+0x530]
        LOAD  R2, [R7+0x101]
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x101], R2

        LOAD  R1, [R4+0x534]
        LOAD  R2, [R7+0x105]
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x105], R2

        LOAD  R1, [R4+0x538]
        LOAD  R2, [R7+0x109]
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x109], R2

        LOAD  R1, [R4+0x53C]
        LOAD  R2, [R7+0x10D]
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x10D], R2

        LOAD  R1, [R4+0x540]
        LOAD  R2, [R7+0x111]
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x111], R2

zero:   ADD   R4, R6
        LOADI R1, 8
        SHR   R5, R1
        JZ    scan
        JMP   byte

done:   LOADI R6, 16
        LOAD  R0, [R7+0x101]
        LOADI R1, 0x8000
        ADD   R1, R0
        SHL   R0, R6
        SHR   R1, R6
        SHL   R1, R6
        STORE [R7+0x115], R0
        STORE [R7+0x119], R1
        LOAD  R0, [R7+0x105]
        LOADI R1, 0x8000
        ADD   R1, R0
        SHL   R0, R6
        SHR   R1, R6
        SHL   R1, R6
        STORE [R7+0x11D], R0
        STORE [R7+0x121], R1
        LOAD  R0, [R7+0x109]
        LOADI R1, 0x8000
        ADD   R1, R0
        SHL   R0, R6
        SHR   R1, R6
        SHL   R1, R6
        STORE [R7+0x125], R0
        STORE [R7+0x129], R1
        LOAD  R0, [R7+0x10D]
        LOADI R1, 0x8000
        ADD   R1, R0
        SHL   R0, R6
        SHR   R1, R6
        SHL   R1, R6
        STORE [R7+0x12D], R0
        STORE [R7+0x131], R1
        LOAD  R0, [R7+0x111]
        LOADI R1, 0x8000
        ADD   R1, R0
        SHL   R0, R6
        SHR   R1, R6
        SHL   R1, R6
        STORE [R7+0x135], R0
        STORE [R7+0x139], R1
        LOADI R5, 4
        LOADI R4, 0
        LOADI R2, 0
        LOAD  R1, [R4+0x214]
best:   ADD   R4, R5
        LOADI R6, 40
        SUB   R6, R4
        JZ    print
        LOAD  R0, [R4+0x214]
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
