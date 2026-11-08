; A word access at an address that is not a multiple of 4 halts.
        LOADI R1, 4096
        LOADI R0, 5
        LOAD  R0, [R1+2]
        LOADI R0, 99          ; must not run
        HALT
