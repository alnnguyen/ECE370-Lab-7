
;***********************************************************
;*
;*	This is the TRANSMIT skeleton file for Lab 7 of ECE 375
;*
;*  	Rock Paper Scissors
;* 	Requirement:
;* 	1. USART1 communication
;* 	2. Timer/counter1 Normal mode to create a 1.5-sec delay
;***********************************************************
;*
;*	 Author: Alan Nguyen
;*	   Date: Enter Date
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
.def olcnt = r19                ;outer loop ocounter for debounce
.def ledPat = r23               ;holds which of the 4 countdown leds PB7-4 are lit
.def cdCount = r24              ;tracks how many of the 4 countdown steps are leftr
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

.equ TimerStart = 18661
.equ TimerHalf = 49911

;***********************************************************
;*  Data Memory Variables
;***********************************************************
.dseg                           ; Data segment (SRAM)
.org    $0200                   ; After LCD buffer ($0100-$011F)
myHand:     .byte 1             ; My current hand
oppHand:    .byte 1             ; Opponent's hand
oppReady:   .byte 1             ; 1 = opponent sent ready
btnPrev:    .byte 1             ; Last PD4 state (used later)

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
        rjmp    USART_Receive   ; jump to RX ISR (you'll write this)


.org    $0056                   ; End of Interrupt Vectors

;***********************************************************
;*  Program Initialization
;***********************************************************
INIT:
	;Stack Pointer (VERY IMPORTANT!!!!)
	ldi mpr, low(RAMEND)    
	out SPL, mpr          
	ldi mpr, high(RAMEND)   
	out SPH, mpr           

	; I/O Ports
    ; Port B: LEDS
    in   mpr, DDRB           ; Read current PORTB direction
    ori  mpr, 0b11110000     ; Set Pb7-4 as outputs
    out  DDRB, mpr

    in   mpr, PORTB           ; Set off
    andi mpr, 0b00001111 
    out  PORTB, mpr 

    ; Port D: Buttons
    in   mpr, DDRD 
    andi mpr, 0b01001111        ; Clear PD7, PD5, PD4 for inputs
	out  DDRD, mpr              

	in   mpr, PORTD             ; Read current PORTD values
	ori  mpr, 0b10110000        ; Set PD7, PD5, PD4 -> pull-ups on
	out  PORTD, mpr             



	;USART1
		;Set baudrate at 2400bps
		;Enable receiver and transmitter
		;Set frame format: 8 data bits, 2 stop bits


	; Baud rate formula in datsheet p.191 neeed UBRR1 = 416 for 8 MHz clcok with U2X1 = 1 (double mode)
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
	ldi mpr, (1<<USBS1)|(1<<UCSZ11)|(1<<UCSZ10)
	sts UCSR1C, mpr         ; UMSEL1 = 00, UPM1 = 00, UCPOL1 = 0

	
    
    ;TIMER/COUNTER1
	;Set Normal mode is when WGM10-WGM13 are all set to 0 and prescale = 256 so it ticks every 31,250 counts/sec so 1.5 sec fits in 65536
    ldi mpr, 0
    sts TCCR1A, mpr 

    ; Prescaler is last 3 bits C12-10, C12 for 256 
    ldi mpr, (1<<CS12)
    sts TCCR1B, mpr
	

    ;Init the game variables
    clr mpr     ;make mpr 0
    sts oppReady, mpr       ;Opp is not ready yet
    ldi mpr, NONE
    sts myHand, mpr         ;start the game with no "play" chosen
    sts oppHand, mpr        ;opp hand also starts unpicked
    ldi mpr, (1<<4)         ;setting PD4 as not being hit
    sts btnPrev, mpr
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

	;TODO: 
	;Welcome screen
	ldi  ZL, low(STRING_START<<1)    ; Z -> start of welcome text << 1 to double to get byte addy
	ldi  ZH, high(STRING_START<<1)
	rcall CopyLine1                  ; Copy first line
    rcall CopyLine2                 ; Copy to LCD line 2 buffer
    rcall LCDWrite                  ; Show both lines

WAIT_PD7:
	sbic PIND, 7        ; Skip next if PD7 is pressed
	rjmp WAIT_PD7       ; Not pressed keep checking

    ldi waitcnt, 5      
    rcall Wait          ;Wait for debounce
	; PD7 pressed so tell opponent im ready
    ldi  mpr, SendReady     ; Ready code 0b11111111 from above
    rcall USART_Send        ; Send it

    ;Check to see if opp is already ready, if so, skip the waiting screen
    lds mpr, oppReady
    cpi mpr, 1
    breq GAME_START

    ldi  ZL, low(STR_READY<<1)      ; Point Z at "Ready. Waiting  "
    ldi  ZH, high(STR_READY<<1)      ; Load high byte
    rcall CopyLine1                ; Copy to Line 1 buffer
    ldi  ZL, low(STR_OPP<<1)        ; Point Z at "for the opponent"
    ldi  ZH, high(STR_OPP<<1)       ; Load high byte
    rcall CopyLine2                 ; Copy to Line 2 buffer
    rcall LCDWrite                  ; Update LCD screen


    ;Wait for the opp and resend "ready" every half second just in case there was a weird start condition
    WAIT_OPP_INIT:
        ldi mpr, high(TimerHalf)
        sts TCNT1H, mpr
        ldi mpr, low(TimerHalf)
        sts TCNT1L, mpr
        ldi mpr, (1<<TOV1)      ;clear timer flag
        out TIFR1, mpr          ;clear any old timer1 overflow flags
    
    WAIT_OPP:
        lds mpr, oppReady       ;Check if background RX set oppReady to 1
        cpi mpr, 1              ;check if start = yes
        breq GAME_START
        sbis TIFR1, TOV1        ;Check if 0.5 secs has passed
        rjmp WAIT_OPP           ;If not, poll for opp ready

        ldi mpr, SendReady      ;load ready signal again
        rcall USART_Send        ;send it
        rjmp WAIT_OPP_INIT      ;restart the timer














;Decide winner:
;subtract my hand from opp, will return a result that is between -2 and 2. Add 3 if the result is negative
;There are only 3 winning conditions, 1 tie conditions, and the rest are losing
;Rock = 0, paper = 1, scissor = 2
;Only winning conditions are paper-rock = 1, scissor-paper = 1, aand rock-scissor = -2, but add 3 if negative
;so also =1
;First check if it is tie, then check if result is 1, if neither of those, you lost

lds mpr, myHand     ;loading my hand which is 0-2
lds temp, oppHand   ;loading opp hand
sub mpr, temp
brpl RESULT_CHECK   ;if the result is 0 or more, no need to add 3
subi mpr, -1

    RESULT_CHECK:
        ;check if tied
        cpi mpr, 0
        breq RESULT_DRAW ;if equal result is draw
        ;Use a truth table kind of thing to check for 1
        cpi mpr, 1
        breq RESULT_WIN
        ldi ZL, low(Lose_Start)
        ldi ZH, high(Lose_Start)
        rjmp RESULT_SHOW
    RESULT_WIN:
        ldi ZL, low(Win_Start)
        ldi ZH, high(Win_Start)
        rjmp RESULT_SHOW
    RESULT_DRAW:
        ldi ZL, low(Draw_Start)
        ldi ZH, high(Draw_Start)
    RESULT_SHOW:
        rcall CopyLine1     ;only overwrite the line one buffer/ print the first line so my hands
        rcall LCDWrLn1      ;stays visable on top line

        rcall Countdown


        rjmp MAIN
	


;***********************************************************
;*	Functions and Subroutines
;***********************************************************
;-----------------------------------------------------------
; Func: USART_Receive (ISR)
; Desc: Runs when a byte comes in on USART1. If its the
;       ready code set oppReady, else its a hand so save it
;-----------------------------------------------------------
USART_Receive:
	push mpr                       ; Save mpr og 
	in   mpr, SREG                 ; Get status register ISR's cpi will change the flags, and MAIN needs its own flags back.
	push mpr                       ; Save sreg

	lds mpr, UDR1                 ; Load received byte to mpr
	cpi mpr, SendReady                 ; Compare received byte to ready code
	brne RX_DONE					; If not ready code, go to RX_DONE

	ldi mpr, 1                       ; Set oppReady to 1
	sts oppReady, mpr                ; Store to oppReady


RX_DONE:

	pop  mpr                        ; Restore sreg
	out  SREG, mpr                  ; Restore status register
	pop  mpr                        ; Restore mpr
	reti                             ; Return from interrupt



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
    rjmp US_WAIT                    ; Keep waitin if not empty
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

;***********************************************************
;*	Stored Program Data
;***********************************************************

;-----------------------------------------------------------
; An example of storing a string. Note the labels before and
; after the .DB directive; these can help to access the data
;-----------------------------------------------------------
STRING_START:
    .DB		"Welcome!        "		; Declaring data in ProgMem
    .DB     "Please Press PD7"
STRING_END:

Standby_START:
    .DB     "Ready, Waiting  "     ; Waiting for the opponent to be ready
    .DB     "For the Opponent" 
Standby_END: 

Game_START:
    .DB     "Game Start!     "     ; Game started
Game_END:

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
    .DB		"You Won!!       "		; Declaring data in ProgMem
Win_END:

Lose_Start:
	.DB		"You Lost        "
Lose_END:

Draw_Start:
	.DB		"Draw!           "
Draw_END:



;***********************************************************
;*	Additional Program Includes
;***********************************************************
.include "LCDDriver.asm"		; Include the LCD Driver

