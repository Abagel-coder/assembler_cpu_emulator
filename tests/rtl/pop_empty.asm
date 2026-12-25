; POP on an empty stack would read past the end of memory, so it halts.
        LOADI R0, 5
        POP   R0
        LOADI R0, 99          ; must not run
        HALT
