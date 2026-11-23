; Branch prediction cases that random programs rarely reach. The pipeline's
; predictor tables and BTB are indexed by PC bits 11-2, so code 4 KB apart
; shares entries, and the BTB's tag tells the PCs apart.
; A: a branch taken to its alias, a branch that never is. The second is fetched
;    while the first is in ID, so it must be predicted from entries that count
;    the first one's update.
; B: the same with one instruction between the two, the first in EX.
; C: two JMPs 4 KB apart to the same target; each misses on the other's entry.
        LOADI R6, 1
        LOADI R5, 0
        LOADI R7, 6
        JMP   a_loop

        .org 0x03FC
a_loop: SUB   R0, R0            ; Z = 1
a_b1:   JZ    a_b2              ; 0x0400, taken to 0x1400
a_back: ADD   R5, R6
        SUB   R7, R6
        JNZ   a_loop
        LOADI R7, 6
        JMP   b_loop

        .org 0x07FC
b_loop: SUB   R0, R0
b_b1:   JZ    b_hop             ; 0x0800, taken to 0x17FC
b_back: ADD   R5, R6
        SUB   R7, R6
        JNZ   b_loop
        LOADI R7, 6
        JMP   c_j1

        .org 0x0C00
c_j1:   JMP   c_t               ; 0x0C00
c_t:    ADD   R5, R6
        SUB   R7, R6
        JZ    c_done
        JMP   c_j2
c_done: OUT   R5
        HALT

        .org 0x1400
a_b2:   JNZ   a_back            ; 0x1400, never taken
        JMP   a_back

        .org 0x17FC
b_hop:  NOP
b_b2:   JNZ   b_back            ; 0x1800, never taken
        JMP   b_back

        .org 0x1C00
c_j2:   JMP   c_t               ; 0x1C00, same target as c_j1
