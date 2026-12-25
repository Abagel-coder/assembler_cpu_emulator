; A character store whose low byte is 0 prints nothing.
        LOADI R1, 0xE004
        LOADI R0, 65
        STORE [R1+0], R0      ; A
        LOADI R0, 0
        STORE [R1+0], R0
        LOADI R0, 0x100
        STORE [R1+0], R0
        LOADI R0, 0x142
        STORE [R1+0], R0      ; B
        LOADI R0, 10
        STORE [R1+0], R0
        HALT
