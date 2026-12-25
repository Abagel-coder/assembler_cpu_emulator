; Dividing by zero halts at the DIV without writing R0 or the flags.
        LOADI R0, 10
        LOADI R1, 0
        LOADI R2, -20
        ADD   R2, R0          ; -10: N=1
        DIV   R0, R1
        LOADI R0, 99          ; must not run
        HALT
