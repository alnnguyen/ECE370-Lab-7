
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

; Use this signal code between two boards for their game ready
.equ    SendReady = 0b11111111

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
    ; Port B
    in   mpr, DDRB           ; Read current PORTB direction
    ori  mpr, 0b11110000     ; Set Pb7-4 as outputs
    out  DDRB, mpr

    in   mpr, PORTB           ; Set off
    andi mpr, 0b00001111 
    out  PORTB, mpr 

    ; Port D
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
	ldi mpr, high(416)      ; High byte of baud value
	sts UBRR1H, mpr         ; High byte first
	ldi mpr, low(416)       ; Load low byte of baud value
	sts UBRR1L, mpr         ; Low byte 

	; UCSR1A enable double transmission speed
	ldi mpr, (1<<U2X1)      ; U2X1 = 1 -> double speed mode shift left by 1
	sts UCSR1A, mpr         ; Store to control/status register A

	; UCSR1B enable receiver, transmitter, and RX complete interrupt 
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
	

	; Other

    ; LCD INIT
    rcall LCDInit               ; Initialize the LCD


;***********************************************************
;*  Main Program
;***********************************************************
MAIN:

	;TODO: ???

		rjmp	MAIN

;***********************************************************
;*	Functions and Subroutines
;***********************************************************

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

