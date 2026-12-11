; bkdefs.inc -- networked Basketball's equates: banks, the fixed tail, the
; netcode's RAM, the wire format. No TIA or RIOT names: bank 1 is DiStella's
; source, which defines its own, and two definitions of VSYNC are an error.

; ---------------- banks ----------------
BANKBOOT EQU    0               ; boot, session, k36 screens
BANKGAME EQU    1               ; the stock game plus tools/patches.py
BANKNET EQU     2               ; the frame from line 238: digits, the tick
                                ;   boundary, the transport
BANKSTOK EQU    3               ; the stock game, verbatim: LOCAL PLAY
NBANKS  EQU     7               ; 7 + the fixed half = 16K

; Where the stock game is entered, as bank 1 and bank 3 map it ($F000 = $1000
; on a 6507: the stock code never reads past $F7FF, so it needs no rebase).
G_START EQU     $11FD           ; START: the cold path, TIA cleared, no RAM
G_LOGIC EQU     $124E           ; INC $80: the frame's logic
G_SETUP EQU     $109B           ; the display set-up: a stall frame enters here
G_VBRET EQU     $10F8           ; after the vblank's spin, X = 0

; Bank 2's fixed entries.
N_OS    EQU     $1000           ; the overscan, from bank 1's $F1DF
N_VB    EQU     $1003           ; the vblank's spin, from bank 1's $F0F3

; ---------------- the netcode's RAM ----------------
; The stock game uses every byte but $84-$86, $8B-$8D and $F8-$FC (no indexed
; store reaches them: checked by hand and by the 3000-frame census), and its
; stack is $FD-$FF. Bank 2 is entered with S = $FF and calls no deeper than
; two, so $FC is the netcode's stack and $F8-$FB are its own.
W0      EQU     $84             ; the tick's merged inputs: player 0's wire
W1      EQU     $85             ;   byte, then player 1's. Adjacent and in this
                                ;   order: the game reads fire as `LDA W0,X`
NST     EQU     $86             ; bits 0-2 the transport state, bit 3 N valid,
                                ;   bits 4-7 records known waiting (STATUS)
N0      EQU     $8B             ; the next merged record
N1      EQU     $8C
FLG     EQU     $8D             ; F_* below
PEND    EQU     $F8             ; the wire byte last captured (sent or due)
CRCV    EQU     $F9             ; the checksum sampled with it
NSEQ    EQU     $FA             ; the transaction in flight's sequence number
WDOG    EQU     $FB             ; frames since a record was last consumed

NST_ST  EQU     $07
NST_NV  EQU     $08
NST_BL  EQU     $F0

F_PREP  EQU     $01             ; this boundary's capture is done
F_WPEND EQU     $02             ; PEND/CRCV are waiting to be written
F_LATCH EQU     $04             ; fire was pressed during this tick
F_STALE EQU     $08             ; a boundary passed with a WRITE pending: its
                                ;   checksum no longer matches its stamp
F_STALL EQU     $10             ; the next frame is a stall
F_STLD  EQU     $20             ; a stall happened since the last WRITE
F_REPR  EQU     $40             ; a desync repair is under way
F_BLOB  EQU     $80             ; the repair's snapshot has been applied

; ---------------- the wire ----------------
; A wire byte is one player's tick of input, active low like the hardware:
;   bit 7 fire (INPT4's sense), bit 6 always 1 (0 marks a control record),
;   bits 5-2 the stick (right left down up: SWCHA's nibble, shifted),
;   bit 1 SELECT (always 1), bit 0 RESET.
IW_IDLE EQU     $FF
IW_FIRE EQU     $80
IW_NORM EQU     $40
IW_STK  EQU     $3C
IW_RST  EQU     $01

; Bank 2's transport states.
NS_IDLE EQU     0
NS_WACK EQU     1
NS_SACK EQU     2
NS_RACK EQU     3
NS_APPLY EQU    4               ; a repair's snapshot: 4 the first half, 5 the
                                ;   second, in the overscan (bknet's APPLY)

; ---------------- the session's RAM ----------------
; Bank 0 runs before a match and after one, never during: the game's cells are
; free then, and the hand-over clears them. These never touch the net cells.
FNDEV   EQU     $C0             ; a transaction's device, command, parameter
FNCMD   EQU     $C1             ;   count (the tail's FNBEG reads them)
FNNPR   EQU     $C2
FNTMO   EQU     $C3             ; timeout in ~0.57 s quanta
FNCNT   EQU     $C4
FNSEQ   EQU     $C5
CSDLY   EQU     $C6             ; a frame counter for the screens' waits
MFRAME  EQU     $C7             ; frames, 16 bits
MFRAMEH EQU     $C8
MTMP    EQU     $C9
MTMP2   EQU     $CA
K36PAR  EQU     $CB             ; the 36-column kernel's frame parity
SAVSP   EQU     $CC             ; S, while the kernel owns it
SROLE   EQU     $CD             ; 0 left, 1 right (START's role byte)
SERR    EQU     $CE             ; why the session ended
SPTR    EQU     $CF             ; a string's address, 2 bytes
SNLEN   EQU     $D1             ; the opponent's name's length
SSCR    EQU     $D2             ; which screen is up (bkboot.asm)

; ---------------- the protocol ----------------
; Console -> relay frames: len (counting what follows), type, payload.
WT_HELLO EQU    $01             ; version, tv, name
WT_START EQU    $05             ; relay -> console: role, then the opponent
WT_INPUT EQU    $06             ; stamp, wire, checksum, status
WT_SNAP EQU     $07             ; a repair's snapshot, $80-$F7
IR_LEN  EQU     6               ; an INPUT frame on the wire
WPROTO  EQU     1               ; the protocol version HELLO declares
; Relay -> console in play: two bytes a tick, [player 0][player 1]. Bit 6 of
; the first clear marks a CONTROL record; its low six bits say which.
WC_LEFT EQU     1               ; the opponent has gone
WC_SYNCH EQU    2               ; repair: freeze; you are the host, send RAM
WC_SYNCG EQU    3               ; repair: freeze; you are the guest, take it
WC_GO   EQU     4               ; repair done: carry on

; Why a session or a match ended (SERR).
SE_NONE EQU     0
SE_LOST EQU     1               ; no record for ~4 s, or the relay hung up
SE_LEFT EQU     2               ; the opponent left
SE_PROTO EQU    3               ; a record this build does not know
SE_NONET EQU    4               ; nothing to connect with, or it failed

; Bank 0's fixed entries.
B_COLD  EQU     $1000           ; power-on
B_LEAVE EQU     $1003           ; a match ended: SERR says why
SCOL    EQU     $D3             ; SAY: the column the text starts at
SINK    EQU     $D4             ; SAY: the ink, 0 = white
STIMER  EQU     $D5             ; a screen's frame countdown

; ---------------- the session's constants ----------------
BKAPPKEY EQU    29              ; $1D: the room's URL, written by the Lobby
AKNAMEK EQU     0               ; the FujiNet's username
PB_NAME EQU     5               ; FP_SEL0: path buffer 0, the username
PB_URL  EQU     6               ; FP_SEL1: path buffer 1, the room's URL
NAMEMIN EQU     2
NAMEMAX EQU     8
STARTLEN EQU    13              ; len, type, role, opponent(8), d, pad
VSFRAMES EQU    120             ; the VS screen: the relay starts the match
                                ;   two seconds after START (--start-delay)
QUANT   EQU     34              ; frames per FNTMO quantum (~0.57 s)
