; IN and loads from 0xE008 read decimal integers from the console; at the end
; of input they read 0.
        IN    R0
        OUT   R0
        LOADI R1, 0xE008
        LOAD  R2, [R1+0]
        OUT   R2
        IN    R3
        OUT   R3
        HALT
