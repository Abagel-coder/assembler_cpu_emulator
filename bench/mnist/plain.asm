; MNIST linear classifier, every pixel. A weight word holds one class's weights,
; plus 128, for four pixels; each class's score is off by the same 128 * sum(pixels).
; Data from tools/mnist_bench.py: scores 0x200 (start as the biases), image 0x250
; (four pixels a word, then -1), weights 0x580.
; R0 pixel  R1 weight  R2 score  R3 image offset  R4 weight row  R5 pixel word
; R6 shift  R7 255, also the base for the scores
        LOADI R7, 255
        LOADI R3, 0
        LOADI R4, 0
scan:   LOAD  R5, [R3+0x250]
        LOADI R1, 4
        ADD   R3, R1
        OR    R5, R5
        JL    done
        LOADI R6, 0
byte:   MOV   R0, R5
        AND   R0, R7

        LOAD  R1, [R4+0x580]
        LOAD  R2, [R7+0x101]
        SHR   R1, R6
        AND   R1, R7
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x101], R2

        LOAD  R1, [R4+0x584]
        LOAD  R2, [R7+0x105]
        SHR   R1, R6
        AND   R1, R7
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x105], R2

        LOAD  R1, [R4+0x588]
        LOAD  R2, [R7+0x109]
        SHR   R1, R6
        AND   R1, R7
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x109], R2

        LOAD  R1, [R4+0x58C]
        LOAD  R2, [R7+0x10D]
        SHR   R1, R6
        AND   R1, R7
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x10D], R2

        LOAD  R1, [R4+0x590]
        LOAD  R2, [R7+0x111]
        SHR   R1, R6
        AND   R1, R7
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x111], R2

        LOAD  R1, [R4+0x594]
        LOAD  R2, [R7+0x115]
        SHR   R1, R6
        AND   R1, R7
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x115], R2

        LOAD  R1, [R4+0x598]
        LOAD  R2, [R7+0x119]
        SHR   R1, R6
        AND   R1, R7
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x119], R2

        LOAD  R1, [R4+0x59C]
        LOAD  R2, [R7+0x11D]
        SHR   R1, R6
        AND   R1, R7
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x11D], R2

        LOAD  R1, [R4+0x5A0]
        LOAD  R2, [R7+0x121]
        SHR   R1, R6
        AND   R1, R7
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x121], R2

        LOAD  R1, [R4+0x5A4]
        LOAD  R2, [R7+0x125]
        SHR   R1, R6
        AND   R1, R7
        MUL   R1, R0
        ADD   R2, R1
        STORE [R7+0x125], R2

        LOADI R1, 8
        ADD   R6, R1
        SHR   R5, R1
        LOADI R1, 32
        SUB   R1, R6
        JZ    next
        JMP   byte
next:   LOADI R1, 40
        ADD   R4, R1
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
