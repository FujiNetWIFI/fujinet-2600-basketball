; bkboot.asm -- bank 0: power-on, the session, the text screens, and the
; hand-over into a match or into local play.

        CPU     6502
        INCLUDE "vcs.inc"
        INCLUDE "fujinet.inc"
        INCLUDE "cfg.inc"
        INCLUDE "bkdefs.inc"
        INCLUDE "tail.inc"

        ORG     $1000
        jmp     BCOLD           ; B_COLD
        jmp     BLEAVE          ; B_LEAVE

; ---------------------------------------------------------------------------
; BCOLD -- power-on, from the tail's BKCOLD (mailbox armed, S = $FF).
BCOLD:  jsr     BZERO
        IF      BKSOLO
        jmp     BHAND
        ELSE
        jmp     BSESS
        ENDIF

; BLEAVE -- a match ended; SERR says why.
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
        lda     #2
        sta     WSYNC
        sta     VSYNC
        sta     WSYNC
        sta     WSYNC
        sta     WSYNC
        lda     #0
        sta     VSYNC
        lda     #$33
        sta     TIM64T
        ldx     #0
        jmp     TOSTART

        IF      BKSOLO=0
BSESS:  jmp     BHAND           ; (the session goes here)
BENDED: jmp     BCOLD
        ENDIF

        IF      * > $17FF
        FATAL   "bank 0 is full"
        ENDIF
        END
