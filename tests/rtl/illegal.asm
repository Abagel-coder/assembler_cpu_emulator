; Opcode 0x1C, one past MAC4, halts as an illegal instruction.
        LOADI R0, 1
        .word 0x70000000
        LOADI R0, 99          ; must not run
        HALT
