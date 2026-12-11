; bkboot.asm -- bank 0: power-on, the session, the text screens (on the
; cartridge's 36-column kernel), and the hand-over into a match or into the
; stock game.
;
; EVERY FAILURE IS SOFT AND LANDS IN THE SAME PLACE: no cartridge, no relay,
; no room -- the stock game, from bank 3, byte for byte the 1978 cartridge.
; A player who chose a network game is told why it started without them.

        CPU     6502
        INCLUDE "vcs.inc"
        INCLUDE "fujinet.inc"
        INCLUDE "cfg.inc"
        INCLUDE "bkdefs.inc"
        INCLUDE "tail.inc"

        ORG     $1000
        jmp     BCOLD           ; B_COLD
        jmp     BLEAVE          ; B_LEAVE

; SAY row, column, string, ink.
SAYAT   MACRO   row,col,str,ink
        lda     #(str)&$FF
        sta     SPTR
        lda     #(str)>>8
        sta     SPTR+1
        lda     #col
        sta     SCOL
        lda     #ink
        sta     SINK
        lda     #row
        jsr     SAY
        ENDM

CTITLE  EQU     $2C             ; the title's ink: orange
CNOTE   EQU     $9C             ; a hint's: light blue

; ---------------------------------------------------------------------------
; BCOLD -- power-on, from the tail's BKCOLD (mailbox armed, S = $FF).
BCOLD:  jsr     BZERO
        IF      BKSOLO
        jmp     BHAND
        ELSE
        jmp     BSESS
        ENDIF

; BLEAVE -- a match ended; SERR says why (bank 2's LEAVE).
BLEAVE: ldx     #$FF
        txs
        IF      BKSOLO
        jmp     BCOLD
        ELSE
        jmp     BENDED
        ENDIF

; ---------------------------------------------------------------------------
; BZERO -- the TIA, and the RAM below the stack. The game clears no RAM of
; its own, and two consoles about to play one game must start from the same
; bytes, so this is the whole of what "the same" means at the start.
BZERO:  lda     #0
        ldx     #$7F
BZ1:    sta     $00,x           ; $7F down to $00: the TIA and its mirror
        dex
        bpl     BZ1
        ldx     #$7B            ; $FB down to $80
BZ2:    sta     $80,x
        dex
        bpl     BZ2
        rts

; ---------------------------------------------------------------------------
; BHAND -- into the match: the game's RAM cleared, the netcode's cells set,
; one blank frame's VSYNC, the vblank's timer armed as stock arms it, and
; bank 1's START, which clears the TIA and draws the first frame. The first
; overscan is the first tick boundary, and the relay's first record presses
; RESET, which starts the game on both consoles on the same tick.
BHAND:  jsr     BZERO
        lda     #IW_IDLE
        sta     W0
        sta     W1
        sta     PEND
        lda     #0
        sta     NST
        sta     FLG
        sta     WDOG
        sta     NSEQ
        jsr     BVSYNC
        lda     #$33
        sta     TIM64T
        ldx     #0
        jmp     TOSTART

; BVSYNC -- three lines of VSYNC, VBLANK on.
BVSYNC: lda     #2
        sta     WSYNC
        sta     VBLANK
        sta     VSYNC
        sta     WSYNC
        sta     WSYNC
        sta     WSYNC
        lda     #0
        sta     VSYNC
        rts

        IF      BKSOLO=0

; ===========================================================================
; The session.
; ===========================================================================
BSESS:  jsr     FNCHK           ; Z set if 'F','N' is there
        beq     BS1
        jmp     BSTOCK          ; no cartridge at all: no screen, the game
BS1:    jsr     BTITLE
        SAYAT   7,13,STCONN,0
; The username, and the room's URL, out of their appkeys and into path
; buffers: neither ever passes through console RAM.
        lda     #AKNAMEK
        ldx     #PB_NAME
        jsr     AKGET
        lda     #BKAPPKEY
        ldx     #PB_URL
        jsr     AKGET
        jsr     BOPEN
        bcs     BS2
        jmp     BFAILN          ; nothing opened, nothing to close
BS2:    jsr     BHELLO
        bcs     BS3
        jmp     BFAILC
BS3:    jsr     BTITLE
        SAYAT   7,7,STWAIT,0
        SAYAT   11,9,STALONE,CNOTE
; No time limit: two people picking the room from the Lobby arrive seconds
; or minutes apart. Every poll draws frames, so this loop IS the screen.
BW1:    jsr     BNSTAT
        bcs     BW2
        jmp     BFAILC
BW2:    sta     MTMP
        lda     SWCHB
        lsr     a
        bcc     BWRST           ; RESET: play alone after all
        lda     MTMP
        cmp     #STARTLEN
        bcc     BW1
        jsr     BSTART
        bcs     BW3
        jmp     BFAILC
BW3:
; The opponent, and which side is yours, while the relay counts down.
        jsr     BTITLE
        lda     SROLE
        bne     BV1
        SAYAT   6,8,STLEFT,0
        jmp     BV2
BV1:    SAYAT   6,8,STRIGHT,0
BV2:    SAYAT   8,15,STVS,0
        jsr     BOPPNAME
        lda     #VSFRAMES
        sta     STIMER
BV3:    jsr     DFRAME
        dec     STIMER
        bne     BV3
        jsr     BOFF
        jmp     BHAND

BWRST:  jsr     BCLOSE
        jmp     BALONE

; ---- every failure arrives here ----
; CLOSE first, if anything is open: a console that plays alone with its socket
; up is, to the relay, a console still waiting for an opponent.
BFAILC: jsr     BCLOSE
BFAILN: lda     #SE_NONET
        sta     SERR
        jsr     BTITLE
        SAYAT   7,13,STNONET,0
        SAYAT   9,12,STPLAYAL,0
        lda     #90
        sta     STIMER
BF1:    jsr     DFRAME
        dec     STIMER
        bne     BF1
BALONE: jsr     BOFF
BSTOCK: jsr     BZERO
        jsr     BVSYNC
        lda     #$33
        sta     TIM64T
        ldx     #0
        jmp     TOSTOCK

; ---------------------------------------------------------------------------
; BENDED -- after a match: say why, close, and offer the choice.
; The kernel first: BCLOSE waits frame by frame through DFRAME, which jumps
; into the 36-column kernel's banks, and coming out of a match it is off.
BENDED: jsr     FNARM
        jsr     BTITLE
; A match can end with a transaction still out (bank 2's state not IDLE). Its
; answer must land before the CLOSE is asked: the next sequence number is
; ACKSEQ + 1, and until then that is the one still in flight, so the old
; answer would be taken for the CLOSE's. A second at most.
        lda     NST
        and     #NST_ST
        beq     BEN2
        lda     #60
        sta     STIMER
BEN1:   lda     FNACKS
        cmp     NSEQ
        beq     BEN2
        jsr     DFRAME
        dec     STIMER
        bne     BEN1
BEN2:   jsr     BCLOSE
        lda     SERR
        cmp     #SE_LEFT
        bne     BE1
        SAYAT   7,9,STLEFTM,0
        jmp     BE2
BE1:    SAYAT   7,9,STLOST,0
BE2:    SAYAT   10,6,STAGAIN,CNOTE
        SAYAT   11,9,STALONE,CNOTE
; Wait for the button to be let go first, then for FIRE or RESET.
BE3:    jsr     DFRAME
        bit     INPT4
        bpl     BE3
        lda     SWCHB
        lsr     a
        bcc     BE3
BE4:    jsr     DFRAME
        bit     INPT4
        bpl     BE5
        lda     SWCHB
        lsr     a
        bcs     BE4
        jmp     BALONE
BE5:    jsr     BOFF
        jsr     BZERO
        jmp     BSESS

; ---------------------------------------------------------------------------
; BTITLE -- a fresh screen with the title on it. BOFF -- the kernel off.
BTITLE: jsr     DINIT
        jsr     K36NEW
        jsr     DFRESH
        SAYAT   1,13,STTITLE,CTITLE
        SAYAT   2,10,STNET,0
        rts

BOFF:   lda     #0
        jsr     K36SET
        jmp     DINIT

; BOPPNAME -- the opponent's name, centred on row 10, straight out of the
; reply window (START's bytes 3-10, NUL-padded).
BOPPNAME:
        lda     #10
        sta     FNRSEL+FH_TROW
        ldx     #0
BO1:    lda     FNRPLY+3,x
        beq     BO2
        inx
        cpx     #8
        bne     BO1
BO2:    stx     MTMP            ; the name's length
        txa
        eor     #$FF
        sec
        adc     #K36COL         ; 36 - length
        lsr     a
        tax
        beq     BO4
        lda     #' '
BO3:    sta     FNRSEL+FH_TCHR
        dex
        bne     BO3
BO4:    ldx     #0
BO5:    cpx     MTMP
        beq     BO6
        lda     FNRPLY+3,x
        sta     FNRSEL+FH_TCHR
        inx
        bne     BO5
BO6:    ldx     FNBTXG
        stx     MTMP
        lda     #CTITLE
        sta     FNRSEL+FH_TEND
        lda     #60
        sta     MTMP2
BO7:    lda     FNBTXG
        eor     MTMP
        bmi     BO9
        jsr     DFRAME
        dec     MTMP2
        bne     BO7
BO9:    rts

; ===========================================================================
; Transactions, paced by the display.
; ===========================================================================

; BBGO -- the tail's FNGO, a frame at a time. A = FNE* (0 = done).
; The next sequence number is the CARTRIDGE'S ACKSEQ + 1, never a counter of
; ours. NOTHING IS COUNTED IN X OR Y: DFRAME spends both.
BBGO:   lda     FNACKS
        clc
        adc     #1
        bne     BG1
        lda     #1              ; 0 is "never used"
BG1:    sta     FNSEQ
        ldx     #FR_SEQ
        jsr     FNRW
        lda     FNTMO
        sta     FNCNT
BG2:    lda     #QUANT
        sta     CSDLY
BG3:    jsr     DFRAME
        lda     FNACKS          ; published LAST, after the reply
        cmp     FNSEQ
        beq     BG5
        dec     CSDLY
        bne     BG3
        dec     FNCNT
        bne     BG2
        lda     #FNEWAIT
        rts
BG5:    lda     FNERR
        rts

; BGOOK -- launch; carry set if the cartridge AND the server said yes.
BGOOK:  jsr     BBGO
        cmp     #FNEOK
        bne     BGF
        jsr     FNACK
        cmp     #FNEOK
        bne     BGF
        sec
        rts
BGF:    clc
        rts

; BOPEN -- N: OPEN the room, read-write. The devicespec is "N:" and then the
; room's URL out of path buffer 1, or the baked endpoint if there is none.
BOPEN:  lda     #NETDEV
        sta     FNDEV
        lda     #NCOPEN
        sta     FNCMD
        lda     #2
        sta     FNNPR
        jsr     FNBEG
        lda     #NMRDWR
        jsr     FNPB
        lda     #NTRNONE
        jsr     FNPB
        lda     #'N'
        sta     FNTX
        lda     #':'
        sta     FNTX
        lda     #PB_URL
        sta     FNRSEL+FH_PATHO
        jsr     PBLEN
        beq     BOP1
        lda     #FP_TXRAW       ; exactly what is in the buffer
        sta     FNRSEL+FH_PATHO
        jmp     BGOOK
BOP1:   ldx     #0
BOP2:   lda     UENDPT,x
        beq     BOP3
        sta     FNTX
        inx
        bne     BOP2
BOP3:   jmp     BGOOK

; BHELLO -- len, type, version, NTSC, and the name: the username if it is a
; plausible one, else the baked PLAYER. The relay cleans it up either way.
BHELLO: lda     #NETDEV
        sta     FNDEV
        lda     #NCWRITE
        sta     FNCMD
        lda     #1
        sta     FNNPR
        jsr     FNBEG
        lda     #PB_NAME
        sta     FNRSEL+FH_PATHO
        jsr     PBLEN
        cmp     #NAMEMIN        ; through the carry: unsigned
        bcc     BHB
        cmp     #NAMEMAX+1
        bcs     BHB
        sta     MTMP            ; the username: MTMP2 = 1
        lda     #1
        bne     BH2
BHB:    lda     #DNAMELEN       ; the baked name: MTMP2 = 0. Its length is
        sta     MTMP            ;   loaded, not left in A by a STA (Combat
        lda     #0              ;   b3e8c57: a nameless FujiNet sent no name)
BH2:    sta     MTMP2
        lda     MTMP
        clc
        adc     #4              ; the WRITE's length: len, type, ver, tv, name
        ldx     #0
        jsr     FNPW
        lda     MTMP
        clc
        adc     #3              ; the len byte counts what follows it
        sta     FNTX
        lda     #WT_HELLO
        sta     FNTX
        lda     #WPROTO
        sta     FNTX
        lda     #0              ; NTSC
        sta     FNTX
        lda     MTMP2
        bne     BH4
        ldx     #0
BH3:    lda     DNAME,x
        sta     FNTX
        inx
        cpx     #DNAMELEN
        bne     BH3
        jmp     BGOOK
BH4:    lda     #FP_TXRAW       ; the name straight out of the buffer
        sta     FNRSEL+FH_PATHO
        jmp     BGOOK

; PBLEN -- the selected path buffer's length, 0 if it is 256 or more.
PBLEN:  lda     FNPLNH
        bne     PBL9
        lda     FNPLNL
        rts
PBL9:   lda     #0
        rts

; BNSTAT -- bytes waiting, in A (255 if more). Carry set if trustworthy.
; The parameters are (1, 0), each through FNPB as a size and a value.
BNSTAT: lda     #NETDEV
        sta     FNDEV
        lda     #NCSTAT
        sta     FNCMD
        lda     #2
        sta     FNNPR
        jsr     FNBEG
        lda     #1
        jsr     FNPB
        lda     #0
        jsr     FNPB
        jsr     BGOOK
        bcc     BNSF
        lda     FNRPLY+NSDEVST  ; SUCCESS is 1: the only place a dead socket
        cmp     #1              ;   shows
        bne     BNSF
        lda     FNRPLY+NSAVHI
        bne     BNSBIG
        lda     FNRPLY+NSAVLO
        sec
        rts
BNSBIG: lda     #$FF
        sec
        rts
BNSF:   clc
        rts

; BSTART -- READ the thirteen bytes of START. Carry set if it was one.
BSTART: lda     #NETDEV
        sta     FNDEV
        lda     #NCREAD
        sta     FNCMD
        lda     #1
        sta     FNNPR
        jsr     FNBEG
        lda     #STARTLEN
        ldx     #0
        jsr     FNPW
        jsr     BGOOK
        bcc     BSF
        lda     FNRPLY+1
        cmp     #WT_START
        bne     BSF
        lda     FNRPLY+2
        and     #1
        sta     SROLE
        sec
        rts
BSF:    clc
        rts

; BCLOSE -- N: CLOSE, best effort.
BCLOSE: lda     #NETDEV
        sta     FNDEV
        lda     #NCCLOSE
        sta     FNCMD
        lda     #0
        sta     FNNPR
        jsr     FNBEG
        jmp     BGOOK

; ---------------------------------------------------------------------------
; AKGET -- appkey (creator 1, app 1, key A) into path buffer X. A missing or
; empty key leaves the buffer empty, which is not a failure: the callers use
; a baked default.
AKGET:  stx     MTMP2
        pha
        lda     MTMP2           ; select and empty it first: a stale buffer
        sta     FNRSEL+FH_PATHO ;   is indistinguishable from a fresh one
        lda     #FP_RST
        sta     FNRSEL+FH_PATHO
        pla
        sta     CSDLY           ; the key, where FNBEG cannot reach it
        lda     #FNDEVF
        sta     FNDEV
        lda     #FCAKOPN
        sta     FNCMD
        lda     #0
        sta     FNNPR
        jsr     FNBEG
        lda     #AKCREAT
        sta     FNTX
        lda     #0
        sta     FNTX            ; creator, high
        lda     #AKAPP
        sta     FNTX
        lda     CSDLY
        sta     FNTX            ; the key
        lda     #AKMRD
        sta     FNTX
        lda     #0
        sta     FNTX            ; THE RESERVED SIXTH BYTE: five leaves the
        jsr     BGOOK           ;   firmware waiting, and that is a timeout
        bcc     AK9
        lda     #FNDEVF
        sta     FNDEV
        lda     #FCAKRD
        sta     FNCMD
        lda     #0
        sta     FNNPR
        jsr     FNBEG
        jsr     BGOOK
        bcc     AK8
        lda     FNRPLY+1        ; the length, little-endian; 256+ is not a key
        bne     AK8
        lda     FNRPLY
        beq     AK8
        sta     CSDLY
        ldx     #0
AK1:    lda     FNRPLY+2,x
        beq     AK8             ; a NUL ends it early
        sta     FNRSEL+FH_PATHC
        inx
        cpx     CSDLY
        bne     AK1
AK8:    lda     #FNDEVF
        sta     FNDEV
        lda     #FCAKCLS
        sta     FNCMD
        lda     #0
        sta     FNNPR
        jsr     FNBEG
        jsr     BGOOK
AK9:    rts

; ---------------------------------------------------------------------------
; The screens. 36 columns; every string is placed by its SAYAT.
STTITLE: DB     "BASKETBALL",0
STNET:  DB      "FUJINET  NETPLAY",0
STCONN: DB      "CONNECTING",0
STWAIT: DB      "WAITING FOR AN OPPONENT",0
STALONE: DB     "RESET: PLAY ALONE",0
STLEFT: DB      "YOU PLAY ON THE LEFT",0
STRIGHT: DB     "YOU PLAY ON THE RIGHT",0
STVS:   DB      "AGAINST",0
STNONET: DB     "NO NETWORK",0
STPLAYAL: DB    "PLAYING ALONE",0
STLEFTM: DB     "YOUR OPPONENT LEFT",0
STLOST: DB      "THE CONNECTION WAS LOST",0
STAGAIN: DB     "FIRE: FIND AN OPPONENT",0
DNAME:  DB      "PLAYER"
DNAMELEN EQU    6

        INCLUDE "endpoint.inc"
        INCLUDE "bkdisp36.inc"

        ENDIF   ; BKSOLO=0

BOOTEND:
        IF      * > K36BACK
        FATAL   "bank 0 runs into $17FD, where the kernel comes back"
        ENDIF
        IF      BKSOLO=0
        ORG     K36BACK
        jmp     DLBACK
        ENDIF
        END
