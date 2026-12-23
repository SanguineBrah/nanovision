; (snippet) a row program's outputs, blended toward the plain row by its amount P15 (0 plain .. 256):
; in: r1 = T, r10 = v0, r11 = u0 (x 256), r12 = du, r13 = dv (x 65536) -- uses r2 .. r4; then END
        IN r2, P15
        SHL r3, r1, 8
        SUB r4, r10, r3
        MUL r4, r4, r2, 8
        ADD r4, r4, r3
        OUT V0, r4
        MUL r4, r11, r2, 8
        OUT U0, r4
        LDI r3, 1
        SHL r3, r3, 16
        SUB r4, r12, r3
        MUL r4, r4, r2, 8
        ADD r4, r4, r3
        OUT DUC, r4
        MUL r4, r13, r2, 8
        OUT DVC, r4
        END
