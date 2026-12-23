; (snippet, drum and glass: the frame) the drum's centre, size and camera, with the rules that keep the
; illusion: its size never changes while it shows (the drift's radius is taken only at
; amount 0 or when a travelling drum has wrapped off-screen); when it moves its surface rolls with the motion
; (the camera against it, no spin on top); parked, a new axis is rolled to (a row a frame at most), not jumped
; to, and only a drum standing still spins (the drift's camera speed).
; m0 the camera, shown (rows x 256)  m4 the camera before the amount's blend  m1 the centre (rows x 256)  m2 R' = 1.664 R  m3 R (x 256, latched)
        IN r10, P15             ; the amount
        LD r1, 3                ; R (x 256), latched while it shows
        IN r8, P0
        SHL r8, r8, 8           ; the axis (x 256)
        LDI r7, 0
        BEQ r10, r7, dsnap      ; (amount 0: unseen -- the drift's radius, and the axis)
        BNE r1, r7, dkeep
dsnap:  IN r1, P1
        SHL r1, r1, 8
        ST 3, r1
        ST 1, r8
dkeep:  IN r3, P3
        SHL r3, r3, 8
        SAR r3, r3, 8           ; travel
        LD r9, 1                ; c
        LDI r6, GH
        SHL r6, r6, 8           ; (GH)
        BNE r3, r7, dtrav
        SUB r11, r8, r9         ; parked: rolls to the axis, at most a row a frame
        LDI r12, 1024//CELL     ; (a 4-px row: the same on screen at 2 x 2)
        MIN r11, r11, r12
        SUB r12, r7, r12
        MAX r11, r11, r12
        JMP dmove
dtrav:  ADD r11, r3, r7         ; travelling
dmove:  ADD r9, r9, r11         ; c += the motion
        ADD r12, r6, r1         ; (wraps over [-R, GH + R): off-screen there, so the drift's radius is taken)
        BLT r9, r12, dw1
        SUB r9, r9, r12
        SUB r9, r9, r1
        JMP dnew
dw1:    SUB r12, r7, r1
        BGE r9, r12, dw2
        ADD r9, r9, r6
        ADD r9, r9, r1
        ADD r9, r9, r1
dnew:   IN r1, P1
        SHL r1, r1, 8
        ST 3, r1
dw2:    ST 1, r9
        LDI r2, 426
        MUL r2, r1, r2, 8
        ST 2, r2                ; R' = R x 1.664
        LD r5, 0                ; the camera: moving, the program's own (droll: drum rolls it, glass holds
        BNE r11, r7, droll      ;  it -- optics; each jumps back to dcam); standing still, the drift's spin
        IN r4, P2
        SHL r4, r4, 8
        SAR r4, r4, 8
        MUL r4, r4, r10, 8      ; (x the amount: calmer at calm)
        ADD r5, r5, r4
        JMP dcam
dcam:   LD r6, 5                ; (m5: the surface's period, set by the program: drum's mirrored 2 GH, glass's
        SHR r12, r6, 1          ;  plain GH -- the camera into [-period/2, period/2))
        SUB r13, r7, r12
dc1:    BLT r5, r12, dc2
        SUB r5, r5, r6
        JMP dc1
dc2:    BGE r5, r13, dc3
        ADD r5, r5, r6
        JMP dc2
dc3:    ST 0, r5
        LDI r12, 64             ; m4: the camera before the blend (the shown one / a; below a quarter the
        MAX r12, r10, r12       ;  shown one fades out with the amount)
        DIV r5, r5, r12, 8
        ST 4, r5
