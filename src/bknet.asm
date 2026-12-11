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
        IF      BKSOLO=0
        lda     NST
        and     #NST_ST
        cmp     #NS_APPLY
        bcc     NO0
        jsr     APPLY           ; a repair's snapshot, half a frame at a time
NO0:
        ENDIF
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
        bne     BDC1
        lda     #SE_LEFT
        jmp     LEAVE
BDC1:
        IF      BKSOLO=0
; A REPAIR. The relay found the two consoles' checksums apart and froze them
; both at this record. The host sends its state (the checksummed cells) and
; the guest takes it; GO, when both are the same again. None of these records
; is a tick, and the frames in between stall.
        cmp     #WC_SYNCH
        bne     BDC3
        lda     #0
        sta     PEND            ; the snapshot's chunk 0 is next
        lda     FLG
        ora     #F_REPR|F_BLOB  ; the host takes no snapshot itself
        bne     BDEAT
BDC3:   cmp     #WC_SYNCG
        bne     BDC4
        lda     FLG
        ora     #F_REPR
        and     #(~F_BLOB)&$FF
        bne     BDEAT
BDC4:   cmp     #WC_GO
        bne     BDC2
        lda     #IW_IDLE
        sta     PEND
        lda     FLG
        and     #(~(F_REPR|F_BLOB))&$FF
BDEAT:  ora     #F_STALL        ; the record is used; the boundary is not
        sta     FLG
        lda     NST
        and     #(~NST_NV)&$FF
        sta     NST
        lda     #0
        sta     WDOG
        rts
        ENDIF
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
        bne     CP3
        jmp     CP9             ; (the inline checksum puts CP9 out of reach)
CP3:
; A WRITE still pending is never overwritten -- a tap is never lost -- but its
; checksum no longer belongs to the stamp it will be sent with.
        lda     FLG
        and     #F_WPEND
        beq     CP4
        ora     #F_STALE        ; (A = F_WPEND, still set)
        ora     FLG
        sta     FLG
        jmp     CP9
CP4:    lda     $F1
        sta     PEND
        INCLUDE "crc.inc"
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

; ===========================================================================
; The transport.
; ===========================================================================

; THE STACK. The game owns $FD-$FF and the netcode $F8-$FB, so bank 2 (entered
; with S = $FF) may call two deep and no deeper: NWAIT -> NSTEP, BOUND ->
; CAPTURE. Everything below that is a macro. The first live match lost its
; sequence number and its watchdog to a fourth level of FNRW.

; RW reg -- register reg = A: arm (data ignored), then commit.
RW      MACRO   reg
        sta     FNRSEL+reg
        sta     FNCMT
        ENDM

; BEGIN cmd,npar -- device N1:, the command, the parameter count, TX rewound.
BEGIN   MACRO   cmd,npar
        lda     #NETDEV
        RW      FR_DEV
        lda     #cmd
        RW      FR_CMD
        lda     #npar
        RW      FR_NPAR
        lda     #0
        RW      FR_DRST
        ENDM

; SETST st -- state st into NST's low bits.
SETST   MACRO   st
        lda     NST
        and     #(~NST_ST)&$FF
        IF      st<>0
        ora     #st
        ENDIF
        sta     NST
        ENDM

; LAUNCH st -- go to state st and commit the transaction. The sequence number
; is the CARTRIDGE'S ACKSEQ + 1, never a counter of ours: a console RESET does
; not reset the cartridge.
LAUNCH  MACRO   st
        SETST   st
        lda     FNACKS
        clc
        adc     #1
        bne     *+4
        lda     #1              ; 0 is "never used"
        sta     NSEQ
        RW      FR_SEQ
        ENDM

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

; NSTEP -- one bounded step. A compare chain, not the RTS trick: that pushes.
NSTEP:  lda     NST
        and     #NST_ST
        bne     NS1
        jmp     NSIDLE
NS1:    cmp     #NS_WACK
        bne     NS2
        jmp     NSWACK
NS2:    cmp     #NS_SACK
        bne     NS3
        jmp     NSSACK
NS3:    cmp     #NS_RACK
        bne     NS4
        jmp     NSRACK
NS4:    rts                     ; APPLY: the overscan's, not a step's

; ---------------------------------------------------------------------------
; IDLE -- what next. A WRITE first: the relay is waiting for it. Then the
; next record if one is known to be waiting, else ask how many are.
NSIDLE: lda     FLG
        and     #F_REPR
        beq     NI1
        lda     PEND            ; the host, with its snapshot still to send
        cmp     #$40
        bcs     NI0
        jmp     NISNAP
NI0:    lda     FLG
        and     #F_BLOB
        bne     NI1
; The guest, before the snapshot: nothing else may be read, or the blob would
; be taken for records. STATUS until all of it is there, then one READ.
        lda     NST
        and     #NST_BL
        cmp     #NST_BL
        beq     NIBLOB
        jmp     NIS
NIBLOB: BEGIN   NCREAD,1
        lda     #2
        sta     FNTX
        lda     #SNAPN
        sta     FNTX
        lda     #0
        sta     FNTX
        LAUNCH  NS_RACK
        rts
; THE NEXT RECORD FIRST: it is what the next boundary waits on, and a WRITE
; queued ahead of it was the one thing bk_sim.py found that made a slow cart
; stall (17 ms a transaction: 48 stalls in 5 minutes before, 3 after). A late
; WRITE only delays this console's own input by a band.
NI1:    lda     NST
        and     #NST_NV
        bne     NI1A            ; N full: nothing to read into
        lda     NST
        and     #NST_BL
        beq     NI1A            ; nothing known to be waiting
        jmp     NIR
NI1A:   lda     FLG
        and     #F_WPEND
        beq     NI1B
        jmp     NIW
NI1B:   lda     NST             ; nothing known waiting: ask (N full or not:
        and     #NST_BL         ;   with N full, the answer is what the next
        beq     NIS             ;   READ goes on, and what the relay paces by)
        rts

; STATUS: parameters (1, 0), each a size byte and a value.
NIS:    BEGIN   NCSTAT,2
        lda     #1
        sta     FNTX
        sta     FNTX
        sta     FNTX
        lda     #0
        sta     FNTX
        LAUNCH  NS_SACK
        rts

; The host's snapshot: one WRITE of len, type and SNAPN cells, built eight
; cells a step (each about 200 cycles, inside the band's gate) and committed
; with the last. PEND counts the steps; a wire byte always has bit 6 set, so
; PEND below $40 cannot be one.
NISNAP: lda     PEND
        bne     NISN1
        BEGIN   NCWRITE,1
        lda     #2
        sta     FNTX
        lda     #SNAPN+2
        sta     FNTX
        lda     #0
        sta     FNTX
        lda     #SNAPN+1
        sta     FNTX
        lda     #WT_SNAP
        sta     FNTX
NISN1:  lda     PEND
        asl     a
        asl     a
        asl     a
        tax
NISN2:  ldy     SNAPC,x
        lda     $0000,y
        sta     FNTX
        inx
        cpx     #SNAPN
        beq     NISN3
        txa
        and     #7
        bne     NISN2
        inc     PEND
        rts
NISN3:  lda     #IW_IDLE
        sta     PEND
        LAUNCH  NS_WACK
        rts

; WRITE: len, type, stamp, wire, checksum, status -- six bytes.
NIW:    BEGIN   NCWRITE,1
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
        LAUNCH  NS_WACK
        rts

; READ: one record, two bytes.
NIR:    BEGIN   NCREAD,1
        lda     #2
        sta     FNTX
        sta     FNTX
        lda     #0
        sta     FNTX
        LAUNCH  NS_RACK
        rts

; A failed step: forget what we thought was waiting and start again. A dead
; connection shows up as records that never come, and the watchdog in BOUND
; is what gives up.
NFAIL:  lda     NST
        and     #(~(NST_BL|NST_ST))&$FF
        sta     NST
        rts

; ---------------------------------------------------------------------------
; The answers. ACKSEQ is published last, after the reply, its length and the
; error, so a match means all of it is readable.
NSWACK: lda     FNACKS
        cmp     NSEQ
        bne     NW09
        lda     FNERR
        bne     NFAIL           ; the WRITE stays pending and goes again
        lda     FLG
        and     #(~F_WPEND)&$FF
        sta     FLG
        SETST   NS_IDLE
NW09:   rts

NSSACK: lda     FNACKS
        cmp     NSEQ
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
NSA1:   lda     FLG
        and     #F_REPR|F_BLOB
        cmp     #F_REPR
        bne     NSA0
        lda     FNRPLY+NSAVHI   ; the guest's wait: all SNAPN bytes, or none
        bne     NSA2
        lda     FNRPLY+NSAVLO
        cmp     #SNAPN
        bcs     NSA2
        lda     #0
        beq     NSA3
NSA0:   lda     FNRPLY+NSAVHI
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
        and     #(~(NST_BL|NST_ST))&$FF
        ora     $F1
        sta     NST             ; ...and the state is IDLE
        rts

NSRACK: lda     FNACKS
        cmp     NSEQ
        bne     NW09
        lda     FNERR
        bne     NFAIL
        lda     FNRXLO
        cmp     #SNAPN
        bne     NR1
        lda     NST             ; the snapshot: no transaction until it is
        and     #(~(NST_BL|NST_ST))&$FF ;   applied, or the next one's reply
        ora     #NS_APPLY       ;   would paint over it
        sta     NST
        rts
NR1:    cmp     #2
        beq     NR2
        jmp     NFAIL
NR2:    lda     FNRPLY
        sta     N0
        lda     FNRPLY+1
        sta     N1
        lda     NST
        and     #(~NST_ST)&$FF  ; IDLE
        ora     #NST_NV
        sec
        sbc     #$10            ; one fewer known waiting (it was nonzero)
        sta     NST
        rts

; APPLY -- the guest's snapshot, out of the reply window into the cells it
; came from: the second half of the cells on the first frame, the first half
; on the next (all 81 at once would not fit an overscan beside the digits).
; Then the collision latches are cleared, so the frames drawn before GO latch
; the host's picture and nothing of the old one.
APPLY:  bne     AP2             ; (Z from the CMP in NETOS: state 4 or 5)
        ldx     #SNAPN-1
AP1:    lda     FNRPLY,x
        ldy     SNAPC,x
        sta     $0000,y
        dex
        cpx     #SNAPN/2-1
        bne     AP1
        lda     NST
        and     #(~NST_ST)&$FF
        ora     #NS_APPLY+1
        sta     NST
        rts
AP2:    ldx     #SNAPN/2-1
AP3:    lda     FNRPLY,x
        ldy     SNAPC,x
        sta     $0000,y
        dex
        bpl     AP3
        sta     CXCLR
        lda     FLG
        ora     #F_BLOB
        sta     FLG
        lda     NST
        and     #(~NST_ST)&$FF
        sta     NST             ; IDLE
        rts

        INCLUDE "cells.inc"


        ENDIF   ; BKSOLO=0

; ===========================================================================
        INCLUDE "digits.inc"

        IF      * > $17FF
        FATAL   "bank 2 is full"
        ENDIF
        END
