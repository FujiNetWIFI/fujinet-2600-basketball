; bkdisp36.inc -- bank 0's text screens on the cartridge's 36-column kernel:
; 14 rows of 36 characters. Needs fw >= bddc0aa42 (Go 2600 desktop v0.13.0).
;
; The kernel is Omegamatrix's "36 Character Kernel (redux)" (AtariAge, 2021),
; used with his permission; the cartridge writes it as code from the rows it
; is sent and serves it as banks K36BK0 up. This file does the players' set-up
; and jumps in through KGO; the kernel comes back at $17FD (the bank's last
; three bytes: `jmp DLBACK`). A fork of M.U.L.E.'s clients/atari-2600
; disp36.inc and k36set.inc, on the same frame:
;
;   DFRAME waits out the overscan the last frame armed, does VSYNC and the
;   vblank, draws, and returns in the next overscan with OSTIM running: a
;   caller has about 2,000 cycles there before the next DFRAME.
;
; Every character is drawn on alternate frames, half of each row's pairs a
; frame, so K36PAR picks which frame's code runs and where the missiles go.

K36P1X  EQU     64              ; his P1_POSITION
K36MX   EQU     143             ; his M0_POS; the odd frame's missiles are 4 on
; NTSC: 3 vsync + 35 vblank + 199 picture + 25 overscan = 262 (M.U.L.E.'s,
; measured in Stella).
VBTIM   EQU     33              ; the vblank up to the set-up (64-cycle ticks)
VBKPOS  EQU     9               ; the set-up: four lines, and the mark's slack
DOSTIM  EQU     29              ; ~25 lines of overscan

; ---------------- DINIT: the TIA set-up every frame shares ----------------
DINIT:  lda     #0
        sta     VDELP0
        sta     VDELP1
        sta     GRP0
        sta     GRP1
        sta     PF1
        sta     PF2
        sta     COLUPF
        sta     COLUBK
        sta     ENAM0
        sta     ENAM1
        sta     ENABL
        sta     RESMP0
        sta     RESMP1
        sta     REFP0
        sta     REFP1
        sta     HMCLR
        lda     #$30
        sta     PF0
        lda     #$03
        sta     NUSIZ0
        sta     NUSIZ1
        lda     #$05            ; ball 1 clock, playfield in front, reflected
        sta     CTRLPF
        rts

; ---------------- K36NEW: a fresh screen ----------------
; Off and on again: the cartridge starts the kernel blank. Then row 0 black,
; where the cartridge's default is a blue title strip.
K36NEW: lda     #0
        jsr     K36SET
        lda     #1
        jsr     K36SET
        lda     #0
        ldx     #0
; KBG -- row X's background = A.
KBG:    sta     FNRSEL+FH_BCNT
        stx     FNRSEL+FH_BDL
        lda     #0
        sta     FNRSEL+FH_BDH
        lda     #FB_K36BG
        jmp     KBLIT

; K36SET -- FB_K36 with source low A: 1 on, 0 off; no band. Waits for the
; cartridge to say it is done, a blank frame at a time: a kernel bank entered
; before it has written the code is open bus. Two seconds at most.
K36SET: sta     FNRSEL+FH_BSL
        lda     #$FF            ; no band row
        sta     FNRSEL+FH_BSH
        lda     #FB_K36
; KBLIT -- fire blit A, and wait (blank frames) until it lands.
KBLIT:  ldx     FNBGEN
        stx     MTMP
        sta     FNRSEL+FH_BGO
        lda     #120
        sta     MTMP2
KS1:    lda     FNBGEN
        cmp     MTMP
        bne     KS9
        bit     TIMINT
        bpl     KS1
        jsr     KBLANK
        dec     MTMP2
        bne     KS1
KS9:    rts

; KBLANK -- a blank frame: VSYNC, then the timer runs out the rest of it
; (19 x 1024 cycles, 256 lines) while the caller polls TIMINT.
KBLANK: lda     #2
        sta     VBLANK
        sta     WSYNC
        sta     VSYNC
        sta     WSYNC
        sta     WSYNC
        sta     WSYNC
        lda     #0
        sta     VSYNC
        lda     #19
        sta     T1024T
        rts

; ---------------- KPOS: put object X (1 P1, 2 M0, 3 M1) at pixel A ----------------
; His Positioning. The divide loop must not cross a page, and the HMxx store
; must be the absolute,X form for its fifth cycle.
        IF      ((*+3)&$FF)>=$FC
        DS      4
        ENDIF
KPOS:   sec
        sta     WSYNC
KPOS1:  sbc     #15
        bcs     KPOS1
        IF      (KPOS1>>8)<>((KPOS1+3)>>8)
        FATAL   "KPOS's divide loop crosses a page"
        ENDIF
        eor     #7
        asl     a
        asl     a
        asl     a
        asl     a
        DB      $9D,HMP0,$00    ; sta HMP0,x, absolute
        sta     RESP0,x
        rts

; ---------------- DFRESH / DFRAME ----------------
; DFRESH arms the overscan timer DFRAME waits on: after a blank frame or a
; game, a stale count could be seconds.
DFRESH: lda     #DOSTIM
        sta     TIM64T
        rts

; DFRAME -- draw ONE frame, then return in its overscan, OSTIM running.
; A JSR into this is safe despite the kernel owning S: the return address is
; pushed before SAVSP takes S, and nothing pushes again until DLBACK.
DFRAME: bit     TIMINT          ; TIMINT, not INTIM: it latches the underflow
        bpl     DFRAME
        sta     WSYNC
        lda     #2
        sta     VSYNC
        sta     WSYNC
        sta     WSYNC
        sta     WSYNC
        lda     #0
        sta     VSYNC
        lda     #2
        sta     VBLANK
        lda     #VBTIM
        sta     TIM64T
        inc     MFRAME
        bne     DVBLP
        inc     MFRAMEH
DVBLP:  bit     TIMINT
        bpl     DVBLP
        lda     #VBKPOS
        sta     TIM64T
; His VBLANK set-up: P1, then the missiles by parity, then the motions every
; kernel line's HMOVE applies. Four lines. The carry KPOS leaves is part of
; his sum.
        lda     #K36P1X
        ldx     #1
        jsr     KPOS
        lda     K36PAR
        eor     #4
        and     #4
        sta     K36PAR
        adc     #K36MX-1
        tay
        inx
        jsr     KPOS            ; M0
        tya
        inx
        jsr     KPOS            ; M1
        sta     WSYNC
        sta     HMOVE
        lda     #$60            ; HMP0: LEFT74_14
        sta     HMP0
        lda     #$C0            ; HMM0, HMM1: LEFT74_4
        sta     HMM0
        sta     HMM1
        asl     a               ; HMP1: RIGHT_8
        sta     HMP1
DFWT2:  bit     TIMINT
        bpl     DFWT2
        sta     WSYNC
        lda     #0
        sta     VBLANK
; The picture. S is the kernel's: its PHA/PHP clear the missiles through it.
        sta     WSYNC
        tsx
        stx     SAVSP
        ldx     #ENAM1
        txs
        lda     #K36BK0
        ldy     K36PAR
        beq     DFK1
        lda     #K36BK0+K36NBK
DFK1:   jmp     KGO             ; the kernel comes back at $17FD

; ---------------- DLBACK: the bottom edge, into the overscan ----------------
DLBACK: ldx     SAVSP
        txs
        sta     WSYNC
        lda     #0
        sta     COLUBK
        lda     #2
        sta     VBLANK
        lda     #DOSTIM         ; the next DFRAME waits this out
        sta     TIM64T
        rts

; ---------------- SAY: one row of text ----------------
; SAY -- row A: SCOL spaces, then the zero-terminated string at SPTR, in ink
; SINK (0 = the default white). The rest of the row stays blank. Between
; frames, and only with no transaction out: the cartridge holds rows while
; one is. Then frames until the cartridge has taken it (FNBTXG's bit 7 flips:
; it has one row buffer).
SAY:    sta     FNRSEL+FH_TROW
        ldx     SCOL
        beq     SY2
        lda     #' '
SY1:    sta     FNRSEL+FH_TCHR
        dex
        bne     SY1
SY2:    ldy     #0
SY3:    lda     (SPTR),y
        beq     SY4
        sta     FNRSEL+FH_TCHR
        iny
        cpy     #K36COL
        bne     SY3
SY4:    ldx     FNBTXG
        stx     MTMP
        lda     SINK
        sta     FNRSEL+FH_TEND
; ...and wait for it, a frame at a time, two seconds at most.
        lda     #120
        sta     MTMP2
SY5:    lda     FNBTXG
        eor     MTMP
        bmi     SY9
        jsr     DFRAME
        dec     MTMP2
        bne     SY5
SY9:    rts
