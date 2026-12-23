; (snippet) the line's light r5 (256 = 1) blended toward 1 by the row program's amount P15; then END
        IN r2, P15
        LDI r3, 256
        SUB r4, r5, r3
        MUL r4, r4, r2, 8
        ADD r4, r4, r3
        ST 13, r4               ; m13: the line's light, handed to the column program (vlens, vdrum, vglass build on it)
        OUT S0, r4
        LDI r4, 0
        OUT DS, r4
        OUT DDS, r4
        END
