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
;*	 Author: Alan Nguyen
;*	   Date: 12/01/2026
;*
;***********************************************************

.include "m32U4def.inc"         ; Include definition file

;***********************************************************
;*  Internal Register Definitions and Constants
;***********************************************************
.def    mpr = r16               ; Multi-Purpose Register
.def    waitcnt = r17           ; Wait loop counter (x 10ms)
.def    ilcnt = r18             ; Inner loop counter for Wait
.def    olcnt = r19             ; Outer loop counter for Wait
.def    temp = r20              ; Temp register
.def    ledPat = r23            ; Current LED pattern for PB7-4
.def    cdCount = r24           ; How many LEDs left in countdown
.def    allowIn = r25           ; 1 = PD4 can change hand, 0 = ignore PD4

; Use this signal code between two boards for their game ready
.equ    SendReady = 0b11111111

; Hand codes sent between boards (anything not $FF is a hand)
.equ    ROCK = 0                ; Rock
.equ    PAPER = 1               ; Paper
.equ    SCISSOR = 2             ; Scissor
.equ    NONE = 3                ; Nothing picked yet

; Timer start value 65536 - 46875 = 18661 so it overflows after 1.5 sec
.equ    TimerStart = 18661

;***********************************************************
;*  Data Memory Variables
;***********************************************************
.dseg                           ; Data segment (SRAM)
.org    $0200                   ; Put after LCD buffer ($0100-$011F)
myHand:     .byte 1             ; My current hand
oppHand:    .byte 1             ; Opponent's last received hand
oppReady:   .byte 1             ; 1 = opponent sent ready
btnPrev:    .byte 1             ; Last PD4 state (for one press = one action)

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
        rjmp    USART_Receive   ; Jump to RX ISR

.org    $0056                   ; End of Interrupt Vectors

;***********************************************************
;*  Program Initialization
;***********************************************************
INIT:
	;Stack Pointer (VERY IMPORTANT!!!!)
	ldi mpr, low(RAMEND)        ; Low byte of end of SRAM
	out SPL, mpr                ; Stack pointer low
	ldi mpr, high(RAMEND)       ; High byte of end of SRAM
	out SPH, mpr                ; Stack pointer high

	; I/O Ports
    ; Port B
    in   mpr, DDRB              ; Read current PORTB direction
    ori  mpr, 0b11110000        ; Set PB7-4 as outputs
    out  DDRB, mpr              ; Write back, PB3-0 left for LCD

    in   mpr, PORTB             ; Read current PORTB values
    andi mpr, 0b00001111        ; Set LEDs off
    out  PORTB, mpr             ; Write back

    ; Port D
    in   mpr, DDRD              ; Read current PORTD direction
    andi mpr, 0b01001111        ; Clear PD7, PD5, PD4 for inputs
	out  DDRD, mpr              ; Write back

	in   mpr, PORTD             ; Read current PORTD values
	ori  mpr, 0b10110000        ; Set PD7, PD5, PD4 -> pull-ups on
	out  PORTD, mpr             ; Write back

	;USART1
		;Set baudrate at 2400bps
		;Enable receiver and transmitter
		;Set frame format: 8 data bits, 2 stop bits

	; Baud rate formula in datasheet p.191 need UBRR1 = 416 for 8 MHz clock with U2X1 = 1 (double mode)
	ldi mpr, high(416)          ; High byte of baud value
	sts UBRR1H, mpr             ; High byte first
	ldi mpr, low(416)           ; Load low byte of baud value
	sts UBRR1L, mpr             ; Low byte

	; UCSR1A enable double transmission speed
	ldi mpr, (1<<U2X1)          ; U2X1 = 1 -> double speed mode shift left by 1
	sts UCSR1A, mpr             ; Store to control/status register A

	; UCSR1B enable receiver, transmitter, and RX complete interrupt
	ldi mpr, (1<<RXCIE1)|(1<<RXEN1)|(1<<TXEN1) ; the bit shifts are bits of UCSR1B
	sts UCSR1B, mpr             ; UCSZ12 = 0

	; UCSR1C async, no parity, 2 stop bits, 8-bit data
	ldi mpr, (1<<USBS1)|(1<<UCSZ11)|(1<<UCSZ10) ; 2 stop bits, 8 data bits
	sts UCSR1C, mpr             ; UMSEL1 = 00, UPM1 = 00, UCPOL1 = 0

	;TIMER/COUNTER1
	;Normal mode is when WGM13-WGM10 are all 0, prescale = 256 so it counts 31,250 times/sec so 1.5 sec fits in 65536
    ldi mpr, 0                  ; WGM11-10 = 00, no output pins
    sts TCCR1A, mpr             ; Store to TCCR1A

    ; Prescaler is last 3 bits CS12-10, CS12 for 256
    ldi mpr, (1<<CS12)          ; CS12 = 1 -> /256, WGM13-12 = 00
    sts TCCR1B, mpr             ; Timer starts counting

	; Other
    ; Clear game variables (SRAM is random on power up)
    clr mpr                     ; mpr = 0
    sts oppReady, mpr           ; Opponent not ready
    ldi mpr, NONE               ; No hand yet
    sts myHand, mpr             ; My hand = none
    sts oppHand, mpr            ; Opp hand = none
    ldi mpr, (1<<4)             ; PD4 released reads as 1
    sts btnPrev, mpr            ; Start as released
    clr allowIn                 ; Ignore PD4 for now

    ; LCD INIT
    rcall LCDInit               ; Initialize the LCD

    sei                         ; Turn on global interrupts (needed for RX ISR)

;***********************************************************
;*  Main Program
;***********************************************************
MAIN:
    ; Welcome screen
    ldi ZL, low(STR_WELCOME<<1)     ; Z points to "Welcome!"
    ldi ZH, high(STR_WELCOME<<1)    ; High byte
    rcall CopyLine1                 ; Copy to LCD line 1 buffer
    ldi ZL, low(STR_PRESS<<1)       ; Z points to "Please press PD7"
    ldi ZH, high(STR_PRESS<<1)      ; High byte
    rcall CopyLine2                 ; Copy to LCD line 2 buffer
    rcall LCDWrite                  ; Show both lines

WAIT_PD7:
    sbic PIND, 7                    ; Skip next if PD7 pressed (0)
    rjmp WAIT_PD7                   ; Not pressed, keep checking
    ldi waitcnt, 10                 ; 100 ms debounce
    rcall Wait                      ; Debounce wait

    ; Tell opponent im ready
    ldi mpr, SendReady              ; Ready code
    rcall USART_Send                ; Send it

    ; If opponent already ready, start right away
    lds mpr, oppReady               ; Get opp ready flag
    cpi mpr, 1                      ; Opponent ready?
    breq GAME_START                 ; Yes go to game

    ; Otherwise show waiting screen
    ldi ZL, low(STR_READY<<1)       ; Z points to "Ready. Waiting"
    ldi ZH, high(STR_READY<<1)      ; High byte
    rcall CopyLine1                 ; Copy to line 1
    ldi ZL, low(STR_OPP<<1)         ; Z points to "for the opponent"
    ldi ZH, high(STR_OPP<<1)        ; High byte
    rcall CopyLine2                 ; Copy to line 2
    rcall LCDWrite                  ; Show both lines

WAIT_OPP:
    lds mpr, oppReady               ; Get opp ready flag (set in RX ISR)
    cpi mpr, 1                      ; Opponent ready yet?
    brne WAIT_OPP                   ; No keep waiting

GAME_START:
    ; Reset for new round
    clr mpr                         ; mpr = 0
    sts oppReady, mpr               ; Clear ready flag for next round
    ldi mpr, NONE                   ; No hand picked
    sts myHand, mpr                 ; My hand = none
    sts oppHand, mpr                ; Opp hand = none
    ldi mpr, (1<<4)                 ; PD4 released
    sts btnPrev, mpr                ; Reset button state

    ; "Game start" screen, line 2 blank until PD4 pressed
    ldi ZL, low(STR_START<<1)       ; Z points to "Game start"
    ldi ZH, high(STR_START<<1)      ; High byte
    rcall CopyLine1                 ; Copy to line 1
    ldi ZL, low(STR_BLANK<<1)       ; Z points to blank line
    ldi ZH, high(STR_BLANK<<1)      ; High byte
    rcall CopyLine2                 ; Copy to line 2
    rcall LCDWrite                  ; Show both lines

    ; 6 sec countdown, PD4 changes hand during this one
    ldi allowIn, 1                  ; Let PD4 work
    rcall Countdown                 ; 4 x 1.5 sec
    clr allowIn                     ; PD4 off again

    ; If someone never picked, count it as rock (both boards do same thing)
    lds mpr, myHand                 ; Get my hand
    cpi mpr, NONE                   ; Did i pick?
    brne CHECK_OPP                  ; Yes skip
    ldi mpr, ROCK                   ; No -> rock
    sts myHand, mpr                 ; Save
CHECK_OPP:
    lds mpr, oppHand                ; Get opp hand
    cpi mpr, NONE                   ; Did opp pick?
    brne SHOW_HANDS                 ; Yes skip
    ldi mpr, ROCK                   ; No -> rock
    sts oppHand, mpr                ; Save

SHOW_HANDS:
    ; Line 1 = opp hand, line 2 = my hand
    lds mpr, oppHand                ; Get opp hand
    rcall LoadHandZ                 ; Z points to its string
    rcall CopyLine1                 ; Copy to line 1
    lds mpr, myHand                 ; Get my hand
    rcall LoadHandZ                 ; Z points to its string
    rcall CopyLine2                 ; Copy to line 2
    rcall LCDWrite                  ; Show both lines

    rcall Countdown                 ; 6 sec countdown

    ; Result: diff = (mine - opp) mod 3 -> 0 draw, 1 win, 2 lose
    lds mpr, myHand                 ; mpr = my hand
    lds temp, oppHand               ; temp = opp hand
    sub mpr, temp                   ; mpr = mine - opp
    brpl RESULT_CHECK               ; If not negative skip
    subi mpr, -3                    ; Negative so add 3 (wrap)
RESULT_CHECK:
    cpi mpr, 0                      ; Same hand?
    breq RESULT_DRAW                ; Draw
    cpi mpr, 1                      ; I beat them?
    breq RESULT_WIN                 ; Win
    ldi ZL, low(STR_LOST<<1)        ; Else lost, Z -> "You lost!"
    ldi ZH, high(STR_LOST<<1)       ; High byte
    rjmp RESULT_SHOW                ; Go show it
RESULT_WIN:
    ldi ZL, low(STR_WON<<1)         ; Z -> "You won!"
    ldi ZH, high(STR_WON<<1)        ; High byte
    rjmp RESULT_SHOW                ; Go show it
RESULT_DRAW:
    ldi ZL, low(STR_DRAW<<1)        ; Z -> "Draw!"
    ldi ZH, high(STR_DRAW<<1)       ; High byte
RESULT_SHOW:
    rcall CopyLine1                 ; Copy result to line 1
    rcall LCDWrLn1                  ; Only update line 1, keep my hand on line 2

    rcall Countdown                 ; 6 sec countdown

		rjmp	MAIN                    ; Back to welcome screen

;***********************************************************
;*	Functions and Subroutines
;***********************************************************

;-----------------------------------------------------------
; Func: USART_Receive (ISR)
; Desc: Runs when a byte comes in on USART1. If its the
;       ready code set oppReady, else its a hand so save it
;-----------------------------------------------------------
USART_Receive:
    push mpr                        ; Save mpr
    in   mpr, SREG                  ; Get status register
    push mpr                        ; Save SREG (not saved automatically)

    lds  mpr, UDR1                  ; Read received byte
    cpi  mpr, SendReady             ; Is it ready code?
    brne RX_HAND                    ; No its a hand
    ldi  mpr, 1                     ; Yes
    sts  oppReady, mpr              ; Set opponent ready flag
    rjmp RX_DONE                    ; Done
RX_HAND:
    sts  oppHand, mpr               ; Save opponent hand (not shown yet)

RX_DONE:
    pop  mpr                        ; Get saved SREG
    out  SREG, mpr                  ; Restore SREG
    pop  mpr                        ; Restore mpr
    reti                            ; Return and turn interrupts back on

;-----------------------------------------------------------
; Func: USART_Send
; Desc: Sends byte in mpr over USART1. Waits until data
;       register is empty first
;-----------------------------------------------------------
USART_Send:
    push temp                       ; Save temp
US_WAIT:
    lds  temp, UCSR1A               ; Read status register A
    sbrs temp, UDRE1                ; Skip next if data register empty
    rjmp US_WAIT                    ; Not empty keep waiting
    sts  UDR1, mpr                  ; Send byte
    pop  temp                       ; Restore temp
    ret                             ; Return

;-----------------------------------------------------------
; Func: Countdown
; Desc: Turns on PB7-4 then turns one off every 1.5 sec
;       (6 sec total). If allowIn = 1, PD4 changes hand
;-----------------------------------------------------------
Countdown:
    push ledPat                     ; Save ledPat
    push cdCount                    ; Save cdCount

    ldi  ledPat, 0b11110000         ; All 4 LEDs on
    rcall SetLEDs                   ; Show it
    ldi  cdCount, 4                 ; 4 LEDs to turn off
CD_LOOP:
    rcall Wait15                    ; Wait 1.5 sec
    lsr  ledPat                     ; Shift pattern right
    andi ledPat, 0b11110000         ; Keep only PB7-4 -> one less LED on
    rcall SetLEDs                   ; Show it
    dec  cdCount                    ; One less LED
    brne CD_LOOP                    ; Loop until all off

    pop  cdCount                    ; Restore cdCount
    pop  ledPat                     ; Restore ledPat
    ret                             ; Return

;-----------------------------------------------------------
; Func: SetLEDs
; Desc: Writes ledPat to PB7-4 without touching PB3-0 (LCD)
;-----------------------------------------------------------
SetLEDs:
    push mpr                        ; Save mpr
    in   mpr, PORTB                 ; Read PORTB
    andi mpr, 0b00001111            ; Keep PB3-0, clear PB7-4
    or   mpr, ledPat                ; Put in LED pattern
    out  PORTB, mpr                 ; Write back
    pop  mpr                        ; Restore mpr
    ret                             ; Return

;-----------------------------------------------------------
; Func: Wait15
; Desc: 1.5 sec delay using Timer/Counter1 normal mode.
;       Loads TCNT1 = 18661 and polls overflow flag TOV1.
;       Checks PD4 while waiting if allowIn = 1
;-----------------------------------------------------------
Wait15:
    push mpr                        ; Save mpr
    ldi  mpr, high(TimerStart)      ; High byte of 18661
    sts  TCNT1H, mpr                ; High byte first
    ldi  mpr, low(TimerStart)       ; Low byte of 18661
    sts  TCNT1L, mpr                ; Low byte
    ldi  mpr, (1<<TOV1)             ; Write 1 to clear flag
    out  TIFR1, mpr                 ; Clear old overflow flag
W15_LOOP:
    tst  allowIn                    ; Is PD4 allowed?
    breq W15_CHECK                  ; No skip button check
    rcall CheckPD4                  ; Yes check button
W15_CHECK:
    sbis TIFR1, TOV1                ; Skip next if overflow happened
    rjmp W15_LOOP                   ; Not yet keep looping
    pop  mpr                        ; Restore mpr
    ret                             ; 1.5 sec done

;-----------------------------------------------------------
; Func: CheckPD4
; Desc: Only acts when PD4 goes from released to pressed so
;       one press = one action. Debounces both edges
;-----------------------------------------------------------
CheckPD4:
    push mpr                        ; Save mpr
    push temp                       ; Save temp
    push waitcnt                    ; Save waitcnt

    in   mpr, PIND                  ; Read port D pins
    andi mpr, (1<<4)                ; Keep PD4 only (0 = pressed)
    lds  temp, btnPrev              ; Get last state
    sts  btnPrev, mpr               ; Save new state
    cp   mpr, temp                  ; Did it change?
    breq CP_DONE                    ; No change do nothing
    tst  mpr                        ; Changed to what?
    brne CP_RELEASE                 ; Not 0 so it was released

    rcall NextHand                  ; Just pressed -> next hand
CP_RELEASE:
    ldi  waitcnt, 5                 ; 50 ms debounce
    rcall Wait                      ; Debounce wait

CP_DONE:
    pop  waitcnt                    ; Restore waitcnt
    pop  temp                       ; Restore temp
    pop  mpr                        ; Restore mpr
    ret                             ; Return

;-----------------------------------------------------------
; Func: NextHand
; Desc: Rock -> Paper -> Scissor -> Rock... Sends new hand
;       to opponent and shows it on line 2
;-----------------------------------------------------------
NextHand:
    push mpr                        ; Save mpr
    lds  mpr, myHand                ; Get my hand
    inc  mpr                        ; Next hand
    cpi  mpr, 3                     ; Past scissor? (or was none)
    brlo NH_SAVE                    ; No keep it
    ldi  mpr, ROCK                  ; Yes wrap to rock
NH_SAVE:
    sts  myHand, mpr                ; Save new hand
    rcall USART_Send                ; Send hand to opponent
    rcall LoadHandZ                 ; Z points to hand string
    rcall CopyLine2                 ; Copy to line 2
    rcall LCDWrLn2                  ; Update line 2 right away
    pop  mpr                        ; Restore mpr
    ret                             ; Return

;-----------------------------------------------------------
; Func: LoadHandZ
; Desc: Points Z at the string for hand in mpr. Hand strings
;       are back to back 16 bytes each so Z = rock + hand*16
;-----------------------------------------------------------
LoadHandZ:
    push mpr                        ; Save mpr
    push temp                       ; Save temp
    ldi  ZL, low(STR_ROCK<<1)       ; Z -> rock string
    ldi  ZH, high(STR_ROCK<<1)      ; High byte
    swap mpr                        ; Swap nibbles = hand*16 (hand < 16)
    add  ZL, mpr                    ; Add offset to low byte
    clr  temp                       ; temp = 0
    adc  ZH, temp                   ; Add carry to high byte
    pop  temp                       ; Restore temp
    pop  mpr                        ; Restore mpr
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
; Desc: Busy wait for waitcnt x 10ms (only for debouncing)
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
    dec  ilcnt                      ; Decrement inner
    brne W_ILOOP                    ; Loop inner
    dec  olcnt                      ; Decrement outer
    brne W_OLOOP                    ; Loop outer
    dec  waitcnt                    ; Decrement wait
    brne W_LOOP                     ; Loop wait
    pop  olcnt                      ; Restore olcnt
    pop  ilcnt                      ; Restore ilcnt
    pop  waitcnt                    ; Restore waitcnt
    ret                             ; Return

;***********************************************************
;*	Stored Program Data
;***********************************************************
; Every string is exactly 16 chars (pad with spaces) so the
; LCD never shows leftover garbage
STR_WELCOME:
    .DB     "Welcome!        "      ; Line 1 welcome
STR_PRESS:
    .DB     "Please press PD7"      ; Line 2 welcome
STR_READY:
    .DB     "Ready. Waiting  "      ; Line 1 waiting
STR_OPP:
    .DB     "for the opponent"      ; Line 2 waiting
STR_START:
    .DB     "Game start      "      ; Line 1 game start
STR_BLANK:
    .DB     "                "      ; Empty line
STR_WON:
    .DB     "You won!        "      ; Win
STR_LOST:
    .DB     "You lost!       "      ; Lose
STR_DRAW:
    .DB     "Draw!           "      ; Draw

; Hand strings MUST stay in this order and back to back (LoadHandZ uses rock + hand*16)
STR_ROCK:
    .DB     "Rock            "      ; Hand 0
STR_PAPER:
    .DB     "Paper           "      ; Hand 1
STR_SCISSOR:
    .DB     "Scissor         "      ; Hand 2

;***********************************************************
;*	Additional Program Includes
;***********************************************************
.include "LCDDriver.asm"		; Include the LCD Driver