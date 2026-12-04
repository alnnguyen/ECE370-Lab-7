;***********************************************************
;*
;*	Lab 7 of ECE 370
;*
;*  	Rock Paper Scissors
;* 	Requirement:
;* 	1. USART1 communication
;* 	2. Timer/counter1 Normal mode to create a 1.5-sec delay
;***********************************************************
;*
;*	 Author: Alan Nguyen, Sawyer Lamont
;*	   Date: 12/3/26
;*
;***********************************************************

.include "m32U4def.inc"         ; Include definition file

;***********************************************************
;*  Internal Register Definitions and Constants
;***********************************************************
.def    mpr = r16               ; Multi-Purpose Register
.def    temp = r20              ; Temp register / loop counter

.def waitcnt = r17              ;How many 20 ms chunks need to be counted during debounce
.def ilcnt = r18                ;inner loop counter for debounce
.def olcnt = r19                ;outer loop counter for debounce
.def ledPat = r23               ;holds which of the 4 countdown leds PB7-4 are lit
.def cdCount = r24              ;tracks how many of the 4 countdown steps are left
.def allowIn = r25              ; latch flag, if high 1 then PD4 works

; Use this signal code between two boards for their game ready
.equ    SendReady = 0b11111111
; Hand codes
.equ    ROCK = 0                ; Rock
.equ    PAPER = 1               ; Paper
.equ    SCISSOR = 2             ; Scissor
.equ    NONE = 3                ; Nothing picked yet

;Timer/counter 1 starting values. Using a 256 prescaler as it fits enough for a 1.5 second delay 
;and doesn't have a decimal
;8MHz/256 = 31,250 ticks per second, timer overflow at 65536, so subtract the total time needed from this
; to get the starting point of the timer
;   1.5 secs = 46875 so start at 18661
;   0.5 secs = 15625 so start at 49911

.equ TimerStart = 18661 ;1.5 sec start val
.equ TimerHalf = 49911  ;0.5 sec start val

;***********************************************************
;*  Data Memory Variables
;***********************************************************
.dseg                           ; Data segment (SRAM)
.org    $0200                   ; After LCD buffer ($0100-$011F)
myHand:     .byte 1             ; My current hand
oppHand:    .byte 1             ; Opponent's hand
oppReady:   .byte 1             ; 1 = opponent sent ready
btnPrev:    .byte 1             ; Last PD4 state for edge detection

;***********************************************************
;*  Start of Code Segment
;***********************************************************
.cseg                           ; Beginning of code segment

;***********************************************************
;*  Interrupt Vectors
;***********************************************************
.org    $0000                   ; Beginning of IVs
	    rjmp    INIT            	; Reset interrupt

.org    URXC1addr               ; USART1 receive complete
        rjmp    USART_Receive   ; jump to RX ISR

.org    $0056                   ; End of Interrupt Vectors

;***********************************************************
;*  Program Initialization
;***********************************************************
INIT:
	;Stack Pointer (VERY IMPORTANT!!!!)
	ldi mpr, low(RAMEND)    ;low byte of end of ram
	out SPL, mpr          ;set stack pointer low
	ldi mpr, high(RAMEND)   ;high byte
	out SPH, mpr           ;set stack pointer high

	; I/O Ports
    ; Port B: LEDS
    in   mpr, DDRB           ; Read current PORTB direction
    ori  mpr, 0b11110000     ; Set Pb7-4 as outputs
    out  DDRB, mpr ;write back, leave PB3-0 for lcd

    in   mpr, PORTB           ;read current portb
    andi mpr, 0b00001111 ;turn leds off without touching lcd pins
    out  PORTB, mpr  ;write back

    ; Port D: Buttons
    in   mpr, DDRD ;read current DDRD
    andi mpr, 0b01001111        ; Clear PD7, PD5, PD4 for inputs
	out  DDRD, mpr              ;write back

	in   mpr, PORTD             ; Read current PORTD values
	ori  mpr, 0b10110000        ; Set PD7, PD5, PD4 -> pull-ups on
	out  PORTD, mpr             ;write back

	;USART1
		;Set baudrate at 2400bps
		;Enable receiver and transmitter
		;Set frame format: 8 data bits, 2 stop bits

	; Baud rate formula in datasheet p.191 need UBRR1 = 416 for 8 MHz clock with U2X1 = 1 (double mode)
    ;With a 8 MHz clock and 2400 bit/sec, we wait 3,333.33 cycles per bit, 
    ;since we are checking the bit 8 times (double speed) we wait ~416 cycles for every check
	ldi mpr, high(416)      ; High byte of baud value
	sts UBRR1H, mpr         ; High byte first
	ldi mpr, low(416)       ; Load low byte of baud value
	sts UBRR1L, mpr         ; Low byte 

	; UCSR1A enable double transmission speed
	ldi mpr, (1<<U2X1)      ; U2X1 = 1 -> double speed mode shift left by 1
	sts UCSR1A, mpr         ; Store to control/status register A

	; UCSR1B enable RX complete interrupt, receiver, transmitter
	ldi mpr, (1<<RXCIE1)|(1<<RXEN1)|(1<<TXEN1) ; the bit shifts are bits of UCSR1B
	sts UCSR1B, mpr         ; UCSZ12 = 0 

	; UCSR1C async, no parity, 2 stop bits, 8-bit data
	ldi mpr, (1<<USBS1)|(1<<UCSZ11)|(1<<UCSZ10) ;2 stop bits, 8 bit data
	sts UCSR1C, mpr         ; UMSEL1 = 00, UPM1 = 00, UCPOL1 = 0

    ;TIMER/COUNTER1
	;Set Normal mode is when WGM10-WGM13 are all set to 0 and prescale = 256 so it ticks every 31,250 counts/sec so 1.5 sec fits in 65536
    ldi mpr, 0 ;normal mode, no output pins
    sts TCCR1A, mpr  ;write to TCCR1A

    ; Prescaler is last 3 bits CS12-10, CS12 for 256 
    ldi mpr, (1<<CS12) ;set prescale to 256
    sts TCCR1B, mpr ;starts timer

    ;Init the game variables
    clr mpr     ;make mpr 0
    sts oppReady, mpr       ;Opp is not ready yet
    ldi mpr, NONE ;load none code (3)
    sts myHand, mpr         ;start the game with no "play" chosen
    sts oppHand, mpr        ;opp hand also starts unpicked
    ldi mpr, (1<<4)         ;setting PD4 as not being hit
    sts btnPrev, mpr ;save initial state
    clr allowIn             ;locking PD4 until countdown/ selection area

    ; LCD INIT
    rcall LCDInit               ; Initialize the LCD

;Empty out RX after full startup because no real byte would have arrived/ don't care about it yet
FLUSH_RX: 
    lds mpr, UCSR1A     ;Check the status flag
    sbrs mpr, RXC1      ;Is RXC1 high?
    rjmp FLUSH_DONE     ;Not high so it is clear and we can proceed
    lds mpr, UDR1       ;pull the byte and throw it away ewwwww
    rjmp FLUSH_RX       ;do another check just in case
FLUSH_DONE:
    sei                 ;now interrupts are allowed

;***********************************************************
;*  Main Program
;***********************************************************
MAIN:
	;Welcome screen
	ldi  ZL, low(STRING_START<<1)    ; Z -> start of welcome text << 1 to double to get byte addy
	ldi  ZH, high(STRING_START<<1) ;high byte
	rcall CopyLine1                  ; Copy first line
    rcall CopyLine2                 ; Copy to LCD line 2 buffer
    rcall LCDWrite                  ; Show both lines

WAIT_PD7:
	sbic PIND, 7        ; Skip next if PD7 is pressed
	rjmp WAIT_PD7       ; Not pressed keep checking

    ldi waitcnt, 5      ;~100ms debounce
    rcall Wait          ;Wait for debounce
	; PD7 pressed so tell opponent im ready
    ldi  mpr, SendReady     ; Ready code 0b11111111 from above
    rcall USART_Send        ; Send it

    ;Check to see if opp is already ready, if so, skip the waiting screen
    lds mpr, oppReady ;load oppReady flag
    cpi mpr, 1 ;is opp ready?
    breq GAME_START ;yes so jump straight to game

    ldi  ZL, low(Standby_START<<1)      ; Point Z at "Ready, Waiting  "
    ldi  ZH, high(Standby_START<<1)      ; Load high byte
    rcall CopyLine1                ; Copy to Line 1 buffer
    ldi  ZL, low(OPP_START<<1)        ; Point Z at "For the Opponent"
    ldi  ZH, high(OPP_START<<1)       ; Load high byte
    rcall CopyLine2                 ; Copy to Line 2 buffer
    rcall LCDWrite                  ; Update LCD screen

    ;Wait for the opp and resend "ready" every half second just in case there was a weird start condition
    WAIT_OPP_INIT:
        ldi mpr, high(TimerHalf) ;high byte of 0.5 sec val
        sts TCNT1H, mpr ;high byte first
        ldi mpr, low(TimerHalf) ;low byte
        sts TCNT1L, mpr ;store low byte
        ldi mpr, (1<<TOV1)      ;clear timer flag
        out TIFR1, mpr          ;clear any old timer1 overflow flags
    
    WAIT_OPP:
        lds mpr, oppReady       ;Check if background RX set oppReady to 1
        cpi mpr, 1              ;check if start = yes
        breq GAME_START ;opp is ready so start
        sbis TIFR1, TOV1        ;Check if 0.5 secs has passed
        rjmp WAIT_OPP           ;If not, poll for opp ready

        ldi mpr, SendReady      ;load ready signal again
        rcall USART_Send        ;send it
        rjmp WAIT_OPP_INIT      ;restart the timer

GAME_START:
    ; Send one final ready confirmation so the opponent can't get stuck waiting if they
    ; pressed PD7 right after our previous ping.
    ldi  mpr, SendReady             ; Load ready handshake code
    rcall USART_Send                ; Send final confirmation byte

; Reset everything cleanly for this round
    clr  mpr                        ; mpr = 0
    sts  oppReady, mpr              ; Clear ready flag so it doesn't carry into the next round
    ldi  mpr, NONE                  ; Load "not picked yet"
    sts  myHand, mpr                ; Reset my hand
    sts  oppHand, mpr               ; Reset opponent's hand
    ldi  mpr, (1<<4)                ; Assume PD4 is released
    sts  btnPrev, mpr               ; Reset button edge tracker

; Show "Game Start!" on Line 1 and leave Line 2 blank until player presses PD4
    ldi  ZL, low(GameSTR_START<<1) ;load game start string
    ldi  ZH, high(GameSTR_START<<1) ;high byte
    rcall CopyLine1 ;put on line 1
    ldi  ZL, low(Blank_START<<1) ;load blank spaces
    ldi  ZH, high(Blank_START<<1) ;high byte
    rcall CopyLine2 ;clear line 2
    rcall LCDWrite                  ; Update screen

    ;Unlock PD4 and start 6 sec timer
    ldi allowIn, 1 ;let PD4 work
    rcall Countdown ;run 6 sec countdown
    clr allowIn ;don't allow inputs anymore

    ;wipe opponents ready again just in case
    clr mpr ;make 0
    sts oppReady, mpr ;clear oppReady

    ;If either player never pressed button, default move is rock
    lds mpr, myHand ;get my hand
    cpi mpr, NONE ;did i pick?
    brne CHECK_OPP ;if yes skip
    ldi mpr, ROCK ;default to rock
    sts myHand, mpr ;save rock

CHECK_OPP:
    lds mpr, oppHand ;get opp hand
    cpi mpr, NONE ;did opp pick?
    brne SHOW_HANDS ;if yes skip
    ldi mpr, ROCK ;default opp to rock
    sts oppHand, mpr ;save rock

; now show the hands, 1st line is the opps, and 2nd line is my play
SHOW_HANDS:
    lds  mpr, oppHand               ; Get opponent's hand number (0, 1, or 2)
    rcall LoadHandZ                 ; Point Z at matching word ("Rock!", "Paper!", or "Scissors!")
    rcall CopyLine1                 ; Put opponent's hand on Line 1
    lds  mpr, myHand                ; Get my hand number (0, 1, or 2)
    rcall LoadHandZ                 ; Point Z at my matching word
    rcall CopyLine2                 ; Put my hand on Line 2
    rcall LCDWrite                  ; Reveal both hands on the LCD

    rcall Countdown                 ; Hold reveal screen for 6 seconds (PD4 is locked)

;Decide winner:
;subtract opp hand from my hand, will return a result that is between -2 and 2. Add 3 if the result is negative
;There are only 3 winning conditions, 1 tie condition, and the rest are losing
;Rock = 0, paper = 1, scissor = 2
;Only winning conditions are paper-rock = 1, scissor-paper = 1, and rock-scissor = -2, but add 3 if negative
;so also = 1
;First check if it is tie, then check if result is 1, if neither of those, you lost
    lds  mpr, myHand                ; loading my hand which is 0-2
    lds  temp, oppHand              ; loading opp hand
    sub  mpr, temp ;mpr = myHand - oppHand
    brpl RESULT_CHECK               ; if the result is 0 or more, no need to add 3
    subi mpr, -3                    ; negative result -> add 3 to wrap into 1 or 2

RESULT_CHECK:
    cpi  mpr, 0 ;check if 0
    breq RESULT_DRAW                ; if equal result is draw
    cpi  mpr, 1 ;check if 1
    breq RESULT_WIN ;if 1 i won
    ldi  ZL, low(Lose_Start<<1) ;else lost, load lose string
    ldi  ZH, high(Lose_Start<<1) ;high byte
    rjmp RESULT_SHOW ;go display it
RESULT_WIN:
    ldi  ZL, low(Win_Start<<1) ;load win string
    ldi  ZH, high(Win_Start<<1) ;high byte
    rjmp RESULT_SHOW ;go display it
RESULT_DRAW:
    ldi  ZL, low(Draw_Start<<1) ;load draw string
    ldi  ZH, high(Draw_Start<<1) ;high byte
RESULT_SHOW:
    rcall CopyLine1     ;only overwrite the line one buffer/ print the first line so my hand
    rcall LCDWrLn1      ;stays visible on bottom line

    rcall Countdown ;6 sec countdown before restarting

    rjmp MAIN ;loop back to welcome screen

;***********************************************************
;*	Functions and Subroutines
;***********************************************************
;-----------------------------------------------------------
; Func: USART_Receive (ISR)
; Desc: Runs when a byte comes in on USART1. If its the
;       ready code set oppReady, else its a hand so save it
;-----------------------------------------------------------
USART_Receive:
    push mpr                        ; save mpr og
    in   mpr, SREG                  ;grab status reg
    push mpr                        ; Save sreg

    lds  mpr, UDR1                  ; load received byte
    cpi  mpr, SendReady             ; see if opp is ready
    brne RX_HAND                    ; If not ready code, handle as opponent hand

    ldi  mpr, 1                     ; Set oppReady to 1
    sts  oppReady, mpr              ; Store to oppReady
    rjmp RX_DONE                    ; Done

RX_HAND:
    cpi  mpr, 3                     ; Valid hands are 0, 1, or 2
    brsh RX_DONE                    ;bytes could have gotten corrupted via noise so ignore anything >= 3
    sts  oppHand, mpr              ;save opp hand

RX_DONE:
    pop  mpr                        ; restore context
    out  SREG, mpr                  ;put sreg back
    pop  mpr                        ;put mpr back
    reti                            ;return from isr

;-----------------------------------------------------------
; Func: USART_Send
; Desc: Sends byte in mpr over USART1. Waits until data
;       register is empty first
;-----------------------------------------------------------
USART_Send:
    push temp                       ; Save temp
US_WAIT:
    lds  temp, UCSR1A               ; Read status register A to temp 
    sbrs temp, UDRE1                ; Skip next if data register empty UDRE1 = 1 which hardware controls
    rjmp US_WAIT                    ; Keep waiting if not empty
    sts  UDR1, mpr                  ; Send byte to USART1 data register
    pop  temp                       ; Restore temp
    ret                             ; Return

;-----------------------------------------------------------
; Func: CopyLine1 / CopyLine2
; Desc: Copies 16 chars from program memory (Z) into LCD
;       buffer line 1 ($0100) or line 2 ($0110)
;-----------------------------------------------------------
CopyLine1:
    ldi  YL, low($0100)             ; Y -> line 1 buffer
    ldi  YH, high($0100)            ; High byte
    rjmp CopyStr                    ; Go copy
CopyLine2:
    ldi  YL, low($0110)             ; Y -> line 2 buffer
    ldi  YH, high($0110)            ; High byte
CopyStr:
    push mpr                        ; Save mpr
    push temp                       ; Save temp
    ldi  temp, 16                   ; 16 chars per line
CS_LOOP:
    lpm  mpr, Z+                    ; Get char from program memory
    st   Y+, mpr                    ; Put in LCD buffer
    dec  temp                       ; One less char
    brne CS_LOOP                    ; Loop until 16 done
    pop  temp                       ; Restore temp
    pop  mpr                        ; Restore mpr
    ret                             ; Return

;-----------------------------------------------------------
; Func: Wait
; Desc: Short busy-wait loop used ONLY for switch debouncing
;       (each count in waitcnt is ~20 ms at 8 MHz; waitcnt=5 -> ~100 ms).
;-----------------------------------------------------------
Wait:
    push waitcnt                    ; Save waitcnt
    push ilcnt                      ; Save ilcnt
    push olcnt                      ; Save olcnt
W_LOOP:
    ldi  olcnt, 224                 ; Load outer loop count
W_OLOOP:
    ldi  ilcnt, 237                 ; Load inner loop count
W_ILOOP:
    dec  ilcnt                      ; Burn clock cycles in inner loop
    brne W_ILOOP                    ; Keep looping until inner counter hits 0
    dec  olcnt                      ; Decrement outer counter
    brne W_OLOOP                    ; Keep looping until outer counter hits 0
    dec  waitcnt                    ; Decrement total chunk counter
    brne W_LOOP                     ; Keep looping until requested debounce time finishes
    pop  olcnt                      ; Restore olcnt
    pop  ilcnt                      ; Restore ilcnt
    pop  waitcnt                    ; Restore waitcnt
    ret                             ; Return to caller

;-----------------------------------------------------------
; Func: Countdown
; Desc: Lights all 4 LEDs (PB7-4), then turns them off one by
;       one every 1.5 seconds (4 x 1.5s = 6 seconds total).
;-----------------------------------------------------------
Countdown:
    push ledPat                     ; Save ledPat on stack
    push cdCount                    ; Save cdCount on stack

    ldi  ledPat, 0b11110000      ;start with all 4 upper LEDs ON (PB7, PB6, PB5, PB4)
    rcall SetLEDs                   ; Display them on Port B
    ldi  cdCount, 4                 ; 4 steps to count down
CD_LOOP:
    rcall Wait15                    ;wait 1.5 seconds (also listens to PD4 if allowIn == 1)
    lsr  ledPat                     ; Shift pattern right
    andi ledPat, 0b11110000         ; Chop off bits that slid into PB3
    rcall SetLEDs                 ; Update leds
    dec  cdCount                    ; One step finished
    brne CD_LOOP                    ; Repeat until all 4 LEDs are off

    pop  cdCount                  ; Restore cdCount
    pop  ledPat                     ; Restore ledPat
    ret                             ; Return to caller

;-----------------------------------------------------------
; Func: SetLEDs
; Desc: Writes 'ledPat' onto PB7-4 without touching PB3-0,
;       which belong to the LCD driver.
;-----------------------------------------------------------
SetLEDs:
    push mpr                        ; Save mpr
    in   mpr, PORTB                 ; Read current Port B pins
    andi mpr, 0b00001111            ; Keep PB3-0 (LCD) intact, wipe old PB7-4 LED bits
    or   mpr, ledPat                ; Paste our new LED pattern into PB7-4
    out  PORTB, mpr                 ; Write combined byte back to Port B
    pop  mpr                        ; Restore mpr
    ret                             ; Return to caller

;-----------------------------------------------------------
; Func: Wait15
; Desc: Exact 1.5-second delay using Timer/Counter1 Normal mode.
;       Polls the TOV1 overflow flag while checking PD4 if allowed.
;-----------------------------------------------------------
Wait15:
    push mpr    ;save context
    ldi mpr, high(TimerStart) ;load high byte of 1.5 sec start point
    sts  TCNT1H, mpr ;Store high byte first, goes into a temp
    ldi  mpr, low(TimerStart) ;load low byte
    sts  TCNT1L, mpr ;store low byte second

    ldi mpr, (1<<TOV1) ;Prepare to clear flag
    out TIFR1, mpr ;clear flags

W15_LOOP:
    tst  allowIn                    ; Are we in the selection phase, allowed to press button
    breq W15_CHECK                  ; If not skip checking pd4
    rcall CheckPD4                  ; If yes, check to see if player has pressed button
W15_CHECK:
    sbis TIFR1, TOV1                ; Did Timer1 roll over?
    rjmp W15_LOOP                   ; Still counting -> keep looping
    pop  mpr                        ; Restore mpr
    ret                             ; 1.5 seconds have passed!

;-----------------------------------------------------------
; Func: CheckPD4
; Desc: Detects a fresh press of PD4 ("edge detection") so
;       holding the button down only cycles the hand ONCE.
;-----------------------------------------------------------
CheckPD4:
    push mpr                        ; Save context
    push temp                       ;save temp
    push waitcnt                    ;save waitcnt

    in   mpr, PIND                  ; Read all Port D rn
    andi mpr, (1<<4)                ; Isolate PD4
    lds  temp, btnPrev            ; Load what PD4 looked like last check
    sts  btnPrev, mpr             ;Update saved state
    cp   mpr, temp                  ; Is the current state identical to the previous state?
    breq CP_DONE                    ; Yes still in same position as last check, meaning do nothing
    tst  mpr                        ; It has changed, so now see if it got pressed
    brne CP_RELEASE                 ; Non-zero meaning it was released, just go to debounce

    rcall NextHand                  ; cycle choice
CP_RELEASE:
    ldi  waitcnt, 5                 ; Wait ~100ms so noisy switch springs settle down
    rcall Wait                      ; Run short debounce delay

CP_DONE:
    pop  waitcnt               ;restore context
    pop  temp                      ;restore temp
    pop  mpr                        ;restore mpr
    ret                             ;return

;-----------------------------------------------------------
; Func: NextHand
; Desc: Cycles Rock (0) -> Paper (1) -> Scissor (2) -> Rock (0),
;       sends the new choice to the opponent, and updates Line 2.
;-----------------------------------------------------------
NextHand:
    push mpr                        ;Save context
    lds  mpr, myHand                ; Load current hand, could be 3 if NONE remember
    inc  mpr                        ; Move to next hand (NONE(3)->4, Rock->1, Paper->2, Scissor->3)
    cpi  mpr, 3                     ; cpi will manipulate the carry flag, doing mpr-3, if it is less than 3 the flag goes up
    brlo NH_SAVE                    ;brlo looks at this flag, if is high, meaning the selection is valid, skip to send
    ldi  mpr, ROCK                  ;otherwise go to rock
NH_SAVE:
    sts  myHand, mpr                ; Save our new hand
    rcall USART_Send                ; Immediately transmit new choice
    rcall LoadHandZ                 ; point Z at new selection
    rcall CopyLine2                 ; copy new selection to LCD buffer
    rcall LCDWrLn2                  ; Refresh Line 2
    pop  mpr                        ; Restore mpr
    ret                             ;return

;-----------------------------------------------------------
; Func: LoadHandZ
; Desc: Points Z at "Rock!", "Paper!", or "Scissors!" based on the
;       number in 'mpr' (0, 1, or 2).
;-----------------------------------------------------------
LoadHandZ:
    push mpr                        ;save context
    push temp                       ;save temp
    ldi  ZL, low(Rock_START<<1)     ; Start Z at the beginning of "Rock!"
    ldi  ZH, high(Rock_START<<1)    ;high byte
    swap mpr                        ; swap multiplies by 16 by swapping lower and upper nibbles
    add  ZL, mpr                    ; Add offset after multi
    clr  temp                       ; temp = 0 (needed for carry-only addition)
    adc  ZH, temp                   ; If ZL overflowed past 255, carry the 1 into ZH
    pop  temp                       ; Restore temp
    pop  mpr                        ; Restore mpr
    ret                             ; Z now points right at the chosen hand's string

;***********************************************************
;*	Stored Program Data
;***********************************************************
STRING_START:
    .DB		"Welcome!        "		; Declaring data in ProgMem
    .DB     "Please Press PD7"      ;line 2 welcome
STRING_END:

Standby_START:
    .DB     "Ready, Waiting  "     ; Waiting for the opponent to be ready
Standby_END: 

OPP_START:
    .DB     "For the Opponent"     ;line 2 waiting
OPP_END:

GameSTR_START:
    .DB     "Game Start!     "     ; Game started
GameSTR_END:

Blank_START:
    .DB     "                "     ; 16 spaces, empty line
Blank_END:

Rock_START:
    .DB     "Rock!           "     ; Rock
Rock_END:

Paper_START:
    .DB     "Paper!          "     ; Paper
Paper_END:

Scissors_START:
    .DB     "Scissors!       "     ; Scissors
Scissors_END:

Win_Start:
    .DB		"You Won!!       "		;win message
Win_END:

Lose_Start:
	.DB		"You Lost        "     ;lose message
Lose_END:

Draw_Start:
	.DB		"Draw!           "     ;draw message
Draw_END:

;***********************************************************
;*	Additional Program Includes
;***********************************************************
.include "LCDDriver.asm"		; Include the LCD Driver
;end