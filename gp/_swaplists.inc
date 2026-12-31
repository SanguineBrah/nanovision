; (snippet, the stand-ins: r1 = P30) end the lists the old program left in force: a list whose one entry lies past
; the line
        LDI r3, 4095
        LDI r2, 256
        AND r2, r1, r2
        LDI r0, 0
        BEQ r2, r0, noc
        OUT CL, r3
noc:    LDI r2, 512
        AND r2, r1, r2
        BEQ r2, r0, nof
        OUT FL, r3
nof:
