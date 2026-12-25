; Jumping to an address that is not a multiple of 4 halts there before fetching.
        LOADI R0, 5
        JMP   6
        LOADI R0, 99
        HALT
