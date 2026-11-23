; Pipeline edge cases: results used one to three instructions later, values
; used right after LOAD, POP and IN, branches that need Z and N from one
; instruction and O from an earlier one, jumps to the next instruction, and
; instructions right behind a RET, which must have no effect.
        LOADI R0, 5
        LOADI R1, 7
        ADD   R0, R1          ; 12, used by the next instruction
        ADD   R1, R0          ; 19
        MOV   R2, R0          ; R0 from two back
        NOP
        ADD   R2, R1          ; R1 from three back: 31
        OUT   R2
        LOADI R3, 0x4000
        STORE [R3+0], R2
        LOAD  R4, [R3+0]
        ADD   R4, R4          ; 62, right after the load
        PUSH  R4
        POP   R5
        ADD   R5, R2          ; 93, right after the pop
        OUT   R5
        IN    R6              ; 21
        ADD   R6, R6          ; 42, right after IN
        OUT   R6
        LOADI R7, 0xE008
        LOAD  R6, [R7+0]      ; 8
        SUB   R6, R5          ; 8 - 93, right after the device load
        OUT   R6

; R4 - R1 overflows (N1 O1); MUL then sets N0 and leaves O, so JL (N != O) is
; taken only when N comes from MUL and O from SUB.
        LOADI R0, -1
        LOADI R1, 1
        SHR   R0, R1          ; 0x7FFFFFFF
        LOADI R1, -1
        LOADI R2, 2
        LOADI R3, 3
        MOV   R4, R0
        SUB   R4, R1
        JG    jg1             ; N1 O1 Z0: taken
        OUT   R4
jg1:
        MOV   R4, R0
        SUB   R4, R1
        MUL   R2, R3          ; 6
        JL    jl1             ; SUB in WB, MUL in MEM
        OUT   R2
jl1:
        MOV   R4, R0
        SUB   R4, R1
        MUL   R2, R3          ; 18
        NOP
        JL    jl2             ; SUB retired, MUL in WB
        OUT   R2
jl2:
        MOV   R4, R0
        SUB   R4, R1
        MUL   R2, R3          ; 54
        NOP
        NOP
        JG    jg2             ; N0 O1: not taken
        OUT   R2
jg2:

; Jumps, calls and returns to the next instruction.
        JMP   n1
n1:
        CALL  n2
n2:
        POP   R0              ; CALL pushed n2
        LOADI R1, n2
        SUB   R0, R1
        OUT   R0              ; 0
        LOADI R1, n3
        PUSH  R1
        RET
n3:

; Stores right behind console accesses: while the console holds the pipeline,
; each store writes once.
        LOADI R3, 0x4000
        OUT   R0
        STORE [R3+8], R0
        IN    R1              ; 5
        PUSH  R1
        POP   R2
        LOAD  R4, [R3+8]
        ADD   R4, R2
        OUT   R4              ; 5

; The instruction right behind each RET reaches EX as RET reaches MEM.
        LOADI R5, 0
        LOADI R6, 2
        LOADI R7, 0xE00C
        CALL  r_push
        CALL  r_halt
        CALL  r_div
        CALL  r_load
        CALL  r_jmp
        CALL  r_dev
        CALL  r_out
        OUT   R6              ; 2
        HALT
r_push:
        RET
        PUSH  R6
r_halt:
        RET
        HALT
r_div:
        RET
        DIV   R6, R5          ; divide by zero
r_load:
        RET
        LOAD  R0, [R6+0]      ; unaligned
r_jmp:
        RET
        JMP   wrong
r_dev:
        RET
        STORE [R7+0], R7      ; device halt
r_out:
        RET
        OUT   R7
wrong:
        OUT   R7
        HALT
