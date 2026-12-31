; (snippet) a program's camera or scroll as shown, whatever the amount: r1 = where it was, r2 = its speed (both
; signed, x 256), r5 = the seamless period (x 256), r6 = the amount last frame -> r1 where it is, in [-period / 2,
; period / 2), r3 = the amount (keep it for r6). It moves at speed x amount and wraps without a trace; while the
; amount falls it shrinks with it, so it is home by the shortest way when the effect is gone. (A position scaled by
; the amount instead would race through every turn since the start as the effect glides, and jump at each wrap while
; the amount is below 1.) Uses r4.
        IN r3, P15
        LDI r4, 0
        BNE r3, r4, dr0
        LDI r1, 0               ; (gone: home)
dr0:    BGE r3, r6, dr1
        DIV r4, r3, r6, 14
        MUL r1, r1, r4, 14      ; (falling)
dr1:    MUL r2, r2, r3, 8
        ADD r1, r1, r2
        SHR r4, r5, 1
dr2:    BLT r1, r4, dr3
        SUB r1, r1, r5
        JMP dr2
dr3:    LDI r2, 0
        SUB r4, r2, r4
dr4:    BGE r1, r4, dr5
        ADD r1, r1, r5
        JMP dr4
dr5:
