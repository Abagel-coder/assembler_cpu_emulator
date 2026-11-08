; Opcode 0x1B, one past OUT, halts as an illegal instruction.
        LOADI R0, 1
        .word 0x6C000000
        LOADI R0, 99          ; must not run
        HALT
