; packed_skip.asm without the skipping: two classes per pass over every pixel word.
; R0 pixel word  R1, R2 weights  R3 image offset  R4 weight offset  R5, R6 scores
; R7 8 * pass
        LOADI R7, 0
pair:   LOAD  R5, [R7+0x200]
        LOAD  R6, [R7+0x204]
        LOADI R3, -784
        MOV   R4, R7
word:
        LOAD  R0, [R3+0x560]
        LOAD  R1, [R4+0x580]
        LOAD  R2, [R4+0x584]
        MAC4  R5, R0, R1
        MAC4  R6, R0, R2

        LOAD  R0, [R3+0x564]
        LOAD  R1, [R4+0x5A8]
        LOAD  R2, [R4+0x5AC]
        MAC4  R5, R0, R1
        MAC4  R6, R0, R2

        LOAD  R0, [R3+0x568]
        LOAD  R1, [R4+0x5D0]
        LOAD  R2, [R4+0x5D4]
        MAC4  R5, R0, R1
        MAC4  R6, R0, R2

        LOAD  R0, [R3+0x56C]
        LOAD  R1, [R4+0x5F8]
        LOAD  R2, [R4+0x5FC]
        MAC4  R5, R0, R1
        MAC4  R6, R0, R2

        LOADI R0, 160
        ADD   R4, R0
        LOADI R0, 16
        ADD   R3, R0
        JZ    next
        JMP   word
next:   STORE [R7+0x200], R5
        STORE [R7+0x204], R6
        LOADI R0, 8
        ADD   R7, R0
        LOADI R0, 40
        SUB   R0, R7
        JZ    done
        JMP   pair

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
