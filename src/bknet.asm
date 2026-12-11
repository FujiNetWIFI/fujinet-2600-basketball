; bknet.asm -- bank 2: the frame from line 234 to the next logic.
;
; Bank 1 jumps here at $F1DF, where stock called its 1700-cycle digit build
; and then did VSYNC; and at $F0F3, the vblank's spin. This bank does what
; stock did there -- the digits (from tables, in a sixth of the time) and the
; VSYNC, line for line -- and in the time that frees:
;
;   * the TICK BOUNDARY. A tick is four frames, and the game's own frame
;     counter $80 (INC'd once per logic frame, nowhere else) says where in it
;     we are: `$80 AND 3 = 0` after a frame's logic means the next logic frame
;     starts a new tick. That needs the next merged record. If it is here, its
;     two wire bytes become the tick's inputs; if not, the next frame is a
;     STALL: it skips the logic and is drawn exactly as the last one was.
;   * the TRANSPORT: a WRITE of this console's input when it changed (and
;     every eighth tick regardless, for the checksum), READs of the merged
;     stream, STATUS when it does not know what is waiting. One bounded step
;     at a time, while the timer allows, in two bands: the overscan and the
;     vblank's spin.
;
; The merged stream is the relay's: both consoles get the same two bytes for
; every tick, so both run the same game. Nothing here decides anything a peer
; could disagree with.

        CPU     6502
        INCLUDE "vcs.inc"
        INCLUDE "fujinet.inc"
        INCLUDE "cfg.inc"
        INCLUDE "bkdefs.inc"
        INCLUDE "tail.inc"

; The overscan's timer, armed on entry. It must run out inside the line
; before the one stock's VSYNC sequence starts on; a WSYNC then lands the
; sequence exactly where stock's was. Measured: emu/stella/bkprobe, `make
; frames`.
OSTIM   EQU     25
; TIM64T ticks a transport step needs before it starts: the worst step is
; about 310 cycles, and 6 ticks is 384.
GATE    EQU     6
; Frames with no record before the match is given up: 255, about 4.3 s.
WDMAX   EQU     $FF

        ORG     $1000
        jmp     NETOS           ; N_OS
        jmp     NETVB           ; N_VB

; ===========================================================================
; NETOS -- the overscan.
; ===========================================================================
NETOS:  ldx     #6              ; 31 cycles: the timer then runs out mid-line,
NOS0:   dex                     ;   not at its edge (bkprobe: line 255, cycle
        bne     NOS0            ;   ~40), so polling jitter cannot cross it
        lda     #OSTIM
        sta     TIM64T
        jsr     DIGITS
; The local fire button, every frame: a press that comes and goes inside a
; tick is still that tick's press.
        bit     INPT4
        bmi     NO1
        lda     FLG
        ora     #F_LATCH
        sta     FLG
NO1:    jsr     BOUND
        IF      BKSOLO=0
        jsr     NWAIT
        ENDIF
; The timer runs out in the line before stock's VSYNC line; WSYNC finishes it.
OSW:    bit     TIMINT
        bpl     OSW
        sta     WSYNC
; ...and from here it is stock's $F1E2-$F1FB, instruction for instruction.
        lda     #$2A
        sta     WSYNC
        sta     VBLANK
        sta     VSYNC
        sta     TIM8T
VSW:    ldx     INTIM
        bne     VSW
        stx     WSYNC
        stx     VSYNC
; The vblank's timer is armed LAST, just before the jump: the logic's worst
; frame reaches the vblank's spin with one tick to spare (bkprobe, the same
; as stock's), so every cycle between the arm and $F24E counts. Stock spends
; 3 there; this spends 10, the bank switch being the difference.
; X = 0 here, and decimal mode is clear: both are what $F24E expects.
        lda     FLG
        and     #F_STALL
        bne     OSTL
        lda     #$33
        sta     TIM64T
        jmp     TOLOGIC
OSTL:   lda     #$33
        sta     TIM64T
        jmp     TOSTALL

; ===========================================================================
; NETVB -- the vblank's spin. Steps the transport while the timer allows,
; then waits it out as stock did, and returns with X = 0.
; ===========================================================================
NETVB:
        IF      BKSOLO=0
        jsr     NWAIT
        ENDIF
NVW:    ldx     INTIM
        bne     NVW
        jmp     TOVBRET

; ===========================================================================
; DIGITS -- $DA-$ED from $87-$8A, byte-identical to stock's $F000.
; tools/mkdigits.py generates the tables from the stock font and checks the
; result against stock's for every value.
; ===========================================================================
DIGIT   MACRO   val,dst,lot,hit
        lda     val
        and     #$0F
        tay
        lda     val
        lsr     a
        lsr     a
        lsr     a
        lsr     a
        tax
        lda     lot,y
        ora     hit,x
        sta     dst
        lda     lot+16,y
        ora     hit+16,x
        sta     dst+1
        lda     lot+32,y
        ora     hit+32,x
        sta     dst+2
        lda     lot+48,y
        ora     hit+48,x
        sta     dst+3
        lda     lot+64,y
        ora     hit+64,x
        sta     dst+4
        ENDM

DIGITS: DIGIT   $87,$DA,DGLO,DGHI
        DIGIT   $88,$DF,DGLO,DGHI
        DIGIT   $89,$E4,DGLO,DGHI
        DIGIT   $8A,$E9,DGRLO,DGRHI
        rts

; ===========================================================================
; BOUND -- the tick boundary, in the overscan.
; ===========================================================================
BOUND:  lda     FLG
        and     #(~F_STALL)&$FF
        sta     FLG
        lda     $80
        and     #3
        beq     BD1
        rts                     ; mid-tick
BD1:
        IF      BKSOLO=0
        lda     FLG
        and     #F_PREP
        bne     BD2
        jsr     CAPTURE         ; once a boundary, however many stalls
        ENDIF
BD2:    lda     NST
        and     #NST_NV
        beq     BDSTL
        lda     N0
        and     #IW_NORM
        beq     BDCTL           ; a control record
; The tick's inputs. $D2 is SWCHA as the game read it: player 0's stick in
; the high nibble, player 1's in the low; a wire byte keeps its stick in
; bits 5-2.
        lda     N1
        sta     W1
        lsr     a
        lsr     a
        and     #$0F
        sta     $F1
        lda     N0
        sta     W0
        asl     a
        asl     a
        and     #$F0
        ora     $F1
        sta     $D2
        lda     NST
        and     #(~NST_NV)&$FF
        sta     NST
        lda     FLG
        and     #(~F_PREP)&$FF
        sta     FLG
        lda     #0
        sta     WDOG
        rts
; No record: the next frame stalls.
BDSTL:  lda     FLG
        ora     #F_STALL|F_STLD
        sta     FLG
        lda     WDOG
        cmp     #WDMAX
        beq     BDGONE
        inc     WDOG
        rts
BDGONE: lda     #SE_LOST
        jmp     LEAVE
; A control record. The peer left; anything else this build does not know.
BDCTL:  lda     N0
        and     #$3F
        cmp     #WC_LEFT
        bne     BDC2
        lda     #SE_LEFT
        jmp     LEAVE
BDC2:   lda     #SE_PROTO
        jmp     LEAVE

; LEAVE -- the match is over: A = why. Bank 0 says so and closes the socket.
; Called from the overscan; the stack is abandoned by the switch.
LEAVE:  sta     SERR
        jmp     TOBOOTL

        IF      BKSOLO=0
; ===========================================================================
; CAPTURE -- this console's input for the tick, and whether it is news.
; ===========================================================================
CAPTURE:
; The stick: SWCHA's high nibble (the left port, which is the one every
; player plugs into) into bits 5-2; bit 6 and SELECT (bit 1) are always 1.
        lda     SWCHA
        lsr     a
        lsr     a
        ora     #IW_NORM|$03    ; bits 6, 1 and 0 set; bit 7 is cleared next
        and     #$7F
        sta     $F1
; Fire: pressed now, or at any frame since the last boundary.
        lda     FLG
        and     #F_LATCH
        bne     CP1
        bit     INPT4
        bpl     CP1
        lda     $F1
        ora     #IW_FIRE
        sta     $F1
CP1:
; RESET means a rematch, so it is only sent while the clock is stopped
; ($81 = 0: game over, or the attract screen before the first game).
        lda     $81
        bne     CP2
        lda     SWCHB
        lsr     a
        bcs     CP2
        lda     $F1
        and     #(~IW_RST)&$FF
        sta     $F1
CP2:
; News is a change, a stall to report (the relay paces the stream by them),
; or every eighth tick (the heartbeat, which carries the checksum at stamps
; both consoles share). $80 AND $1C = 0 is stamp AND 7 = 0.
        lda     FLG
        and     #F_STLD
        bne     CP3
        lda     $80
        and     #$1C
        beq     CP3
        lda     $F1
        cmp     PEND
        beq     CP9
CP3:
; A WRITE still pending is never overwritten -- a tap is never lost -- but its
; checksum no longer belongs to the stamp it will be sent with.
        lda     FLG
        and     #F_WPEND
        beq     CP4
        lda     FLG
        ora     #F_STALE
        sta     FLG
        jmp     CP9
CP4:    lda     $F1
        sta     PEND
        jsr     BKCRC
        sta     CRCV
        lda     FLG
        ora     #F_WPEND
        and     #(~F_STALE)&$FF
        sta     FLG
CP9:    lda     FLG
        ora     #F_PREP
        and     #(~F_LATCH)&$FF
        sta     FLG
        rts

        INCLUDE "crc.inc"

; ===========================================================================
; The transport.
; ===========================================================================

; NWAIT -- steps while the band lasts. The band's EXPIRY is tested before its
; value (Dodge 'Em's PORTING.md 14): past the underflow INTIM reads large
; again, and a large INTIM is exactly what this loop treats as room.
NWAIT:  bit     TIMINT
        bmi     NW9
NW1:    lda     INTIM
        cmp     #GATE
        bcc     NW9
        jsr     NSTEP
        bit     TIMINT
        bpl     NW1
NW9:    rts

; NSTEP -- one bounded step, dispatched through RTS.
NSTEP:  lda     NST
        and     #NST_ST
        asl     a
        tax
        lda     NSJT+1,x
        pha
        lda     NSJT,x
        pha
        rts
NSJT:   DW      NSIDLE-1
        DW      NSWACK-1
        DW      NSSACK-1
        DW      NSRACK-1

; NSET -- state A into NST's low bits.
NSET:   sta     $F1
        lda     NST
        and     #(~NST_ST)&$FF
        ora     $F1
        sta     NST
        rts

; NLNCH -- commit the transaction and go to state A. The sequence number is
; the CARTRIDGE'S ACKSEQ + 1, never a counter of ours: a console RESET does
; not reset the cartridge.
NLNCH:  jsr     NSET
        lda     FNACKS
        clc
        adc     #1
        bne     NL1
        lda     #1              ; 0 is "never used"
NL1:    sta     NSEQ
        ldx     #FR_SEQ
        jmp     FNRW

; NBEGIN -- device N1:, command A, X parameters; the TX stream rewound.
NBEGIN: pha
        txa
        ldx     #FR_NPAR
        jsr     FNRW
        pla
        ldx     #FR_CMD
        jsr     FNRW
        lda     #NETDEV
        ldx     #FR_DEV
        jsr     FNRW
        lda     #0
        ldx     #FR_DRST
        jmp     FNRW

; ---------------------------------------------------------------------------
; IDLE -- what next. A WRITE first: the relay is waiting for it. Then the
; next record if one is known to be waiting, else ask how many are.
NSIDLE: lda     FLG
        and     #F_WPEND
        bne     NIW
        lda     NST
        and     #NST_NV
        bne     NI2
        lda     NST
        and     #NST_BL
        bne     NIR
        jmp     NIS
NI2:    lda     NST             ; the next record is in hand: keep the count
        and     #NST_BL         ;   of what waits behind it fresh, which is
        bne     NI9             ;   also what the relay paces by
        jmp     NIS
NI9:    rts

; WRITE: len, type, stamp, wire, checksum, status -- six bytes.
NIW:    lda     #NCWRITE
        ldx     #1
        jsr     NBEGIN
        lda     #2
        sta     FNTX
        lda     #IR_LEN
        sta     FNTX
        lda     #0
        sta     FNTX
        lda     #IR_LEN-1
        sta     FNTX
        lda     #WT_INPUT
        sta     FNTX
        lda     $80             ; the stamp: the tick, which is $80 / 4
        lsr     a
        lsr     a
        and     #$3F
        sta     FNTX
        lda     PEND
        sta     FNTX
        lda     CRCV
        sta     FNTX
; status: bits 0-3 records known waiting, bit 4 the checksum is stale, bit 5
; this console stalled since its last WRITE.
        lda     NST
        lsr     a
        lsr     a
        lsr     a
        lsr     a
        sta     $F1
        lda     FLG
        and     #F_STALE|F_STLD
        ora     $F1
        sta     FNTX
        lda     FLG
        and     #(~F_STLD)&$FF
        sta     FLG
        lda     #NS_WACK
        jmp     NLNCH

; STATUS: parameters (1, 0), each a size byte and a value.
NIS:    lda     #NCSTAT
        ldx     #2
        jsr     NBEGIN
        lda     #1
        jsr     FNPB
        lda     #0
        jsr     FNPB
        lda     #NS_SACK
        jmp     NLNCH

; READ: one record, two bytes.
NIR:    lda     #NCREAD
        ldx     #1
        jsr     NBEGIN
        lda     #2
        sta     FNTX
        lda     #2
        sta     FNTX
        lda     #0
        sta     FNTX
        lda     #NS_RACK
        jmp     NLNCH

; ---------------------------------------------------------------------------
; The answers. Z from NDONE says the cartridge has answered; ACKSEQ is
; published last, after the reply, its length and the error.
NDONE:  lda     FNACKS
        cmp     NSEQ
        rts

NSWACK: jsr     NDONE
        bne     NW09
        lda     FNERR
        bne     NFAIL           ; the WRITE stays pending and goes again
        lda     FLG
        and     #(~F_WPEND)&$FF
        sta     FLG
        lda     #NS_IDLE
        jmp     NSET
NW09:   rts

NSSACK: jsr     NDONE
        bne     NW09
        lda     FNERR
        bne     NFAIL
        lda     FNRPLY+NSDEVST  ; nDevStatus_t: SUCCESS is 1
        cmp     #1
        bne     NFAIL
        lda     FNRPLY+NSCONN   ; the relay hung up: nothing more will come
        bne     NSA1
        lda     #WDMAX
        sta     WDOG
NSA1:   lda     FNRPLY+NSAVHI
        bne     NSA2
        lda     FNRPLY+NSAVLO
        lsr     a               ; bytes to records
        cmp     #16
        bcc     NSA3
NSA2:   lda     #15
NSA3:   asl     a
        asl     a
        asl     a
        asl     a
        sta     $F1
        lda     NST
        and     #(~NST_BL)&$FF
        ora     $F1
        sta     NST
        lda     #NS_IDLE
        jmp     NSET

NSRACK: jsr     NDONE
        bne     NW09
        lda     FNERR
        bne     NFAIL
        lda     FNRXLO
        cmp     #2
        bne     NFAIL
        lda     FNRPLY
        sta     N0
        lda     FNRPLY+1
        sta     N1
        lda     NST
        ora     #NST_NV
        sec
        sbc     #$10            ; one fewer known waiting (it was nonzero)
        sta     NST
        lda     #NS_IDLE
        jmp     NSET

; A failed step: forget what we thought was waiting and start again. A dead
; connection shows up as records that never come, and the watchdog in BOUND
; is what gives up.
NFAIL:  lda     NST
        and     #(~NST_BL)&$FF
        sta     NST
        lda     #NS_IDLE
        jmp     NSET

        ENDIF   ; BKSOLO=0

; ===========================================================================
        INCLUDE "digits.inc"

        IF      * > $17FF
        FATAL   "bank 2 is full"
        ENDIF
        END
