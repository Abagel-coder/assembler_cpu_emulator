; Shift counts use the low 5 bits of the source register.
        LOADI R1, 33
        LOADI R0, 1
        SHL   R0, R1          ; 1 << 1
        OUT   R0
        LOADI R1, 32
        LOADI R0, 1
        SHL   R0, R1          ; 1 << 0
        OUT   R0
        LOADI R1, -31         ; 0xFFFFFFE1: low 5 bits are 1
        LOADI R0, 3
        SHL   R0, R1
        OUT   R0
        LOADI R1, 63
        LOADI R0, -1
        SHR   R0, R1          ; logical: 0xFFFFFFFF >> 31
        OUT   R0
        LOADI R1, 0
        LOADI R0, 5
        SHR   R0, R1
        OUT   R0
        LOADI R1, 31
        LOADI R0, 1
        SHL   R0, R1          ; 0x80000000 leaves N set
        HALT
