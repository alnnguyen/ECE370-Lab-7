;Sawyer: Result check, resend handshake, review sending/ recieving, 


;***********************************************************
;*
;*  Lab 7 of ECE 370 - Remotely Communicated Rock Paper Scissors
;*
;*  Requirements:
;*  1. USART1 serial communication (2400 bps, double speed, 8N2)
;*  2. Timer/Counter1 Normal mode for 1.5-sec countdown steps
;*
;*   Author: Alan Nguyen
;*     Date: 12/01/2026
;*
;***********************************************************

.include "m32U4def.inc"             ; Dictionary that maps names (like PORTB) to chip addresses

;***********************************************************
;*  Internal Register Definitions and Constants
;*  Analogy: Registers (r16-r25) are the CPU's "desk space"
;*  for quick scratch work, while SRAM is the filing cabinet.
;***********************************************************
.def    mpr     = r16               ; Main scratchpad register used almost everywhere
.def    waitcnt = r17               ; How many ~20ms chunks the debounce Wait loop runs
.def    ilcnt   = r18               ; Inner loop counter for the debounce Wait loop
.def    olcnt   = r19               ; Outer loop counter for the debounce Wait loop
.def    temp    = r20               ; Secondary scratchpad so we don't overwrite mpr
.def    ledPat  = r23               ; Holds which of the 4 countdown LEDs (PB7-4) are lit
.def    cdCount = r24               ; Tracks how many of the 4 countdown steps remain
.def    allowIn = r25               ; Gatekeeper flag: 1 = PD4 button works, 0 = ignore PD4

; Secret handshake byte sent over the wire to say "I pressed PD7, I'm ready!"
; Picked 0xFF (255) because valid hands are only 0, 1, or 2, so they never get confused.
.equ    SendReady = 0b11111111

; Hand codes sent between the two boards (simple numbers are way easier to send than text)
.equ    ROCK    = 0                 ; 0 means Rock
.equ    PAPER   = 1                 ; 1 means Paper
.equ    SCISSOR = 2                 ; 2 means Scissor
.equ    NONE    = 3                 ; 3 means "player hasn't picked a hand yet"

; Timer/Counter1 starting values (8 MHz clock / 256 prescaler = 31,250 ticks per second)
; Analogy: A 16-bit timer is like an odometer that rolls over (overflows) at 65,536.
; Instead of starting at 0, we "pre-wind" the odometer so it rolls over right on schedule:
;   - 1.5 sec = 46,875 ticks -> start at 65,536 - 46,875 = 18,661
;   - 0.5 sec = 15,625 ticks -> start at 65,536 - 15,625 = 49,911
.equ    TimerStart = 18661          ; Pre-wind value for a 1.5-second countdown step
.equ    TimerHalf  = 49911          ; Pre-wind value for a 0.5-second ready-resend check

;***********************************************************
;*  Data Memory Variables (SRAM / "The Filing Cabinet")
;*  Stored in RAM because these values change while playing.
;***********************************************************
.dseg                               ; Switch to Data Memory (SRAM)
.org    $0200                       ; Start safely past the LCD's screen buffer ($0100-$011F)
myHand:     .byte 1                 ; Stores my currently selected hand (0, 1, 2, or 3)
oppHand:    .byte 1                 ; Stores the latest hand received from the opponent
oppReady:   .byte 1                 ; Sticky note flag: 1 = opponent said they are ready
btnPrev:    .byte 1                 ; Remembers last PD4 state so holding the button = 1 press

;***********************************************************
;*  Start of Code Segment (Flash Memory / Program Instructions)
;***********************************************************
.cseg                               ; Switch back to Program Memory (where code lives)

;***********************************************************
;*  Interrupt Vectors ("The Emergency Dispatch Table")
;*  Analogy: Fixed phone numbers the hardware automatically
;*  dials when a major event happens (like power-on or a byte arriving).
;***********************************************************
.org    $0000                       ; Hardware always starts here on power-up or Reset
        rjmp    INIT                ; Jump over the rest of the table to our setup code

.org    URXC1addr                   ; Hardware jumps here the instant a USART1 byte arrives
        rjmp    USART_Receive       ; Jump to our background "mail catcher" routine

.org    $0056                       ; End of the interrupt vector table; safe to start code

;***********************************************************
;*  Program Initialization (Runs Once on Boot / Reset)
;***********************************************************
INIT:
    ; --- 1. Set Up the Stack Pointer ---
    ; Analogy: The stack is a pile of bookmarks so 'rcall' and 'push' know where to return.
    ; We put the bottom of the pile at the very end of RAM (RAMEND) so it grows away from variables.
    ldi  mpr, low(RAMEND)           ; Grab lower 8 bits of the last RAM address
    out  SPL, mpr                   ; Store into Stack Pointer Low
    ldi  mpr, high(RAMEND)          ; Grab upper 8 bits of the last RAM address
    out  SPH, mpr                   ; Store into Stack Pointer High

    ; --- 2. Configure Port B (LEDs on PB7-4, LCD on PB3-0) ---
    ; Read-Modify-Write trick: We read the register first and use OR/AND masks so we only
    ; change PB7-4 without accidentally messing up the LCD wires on PB3-0.
    in   mpr, DDRB                  ; Read current Port B direction settings (1=out, 0=in)
    ori  mpr, 0b11110000            ; Force upper 4 bits (PB7-4) to 1 (outputs for LEDs)
    out  DDRB, mpr                  ; Save back without disturbing PB3-0

    in   mpr, PORTB                 ; Read current Port B pin levels
    andi mpr, 0b00001111            ; Clear upper 4 bits to 0 (turn countdown LEDs off)
    out  PORTB, mpr                 ; Save back without disturbing PB3-0

    ; --- 3. Configure Port D (Buttons on PD7/5/4, Serial on PD3/PD2) ---
    ; Buttons are inputs (0) with pull-up resistors ON (1).
    ; Analogy: A pull-up resistor is a gentle spring holding the pin at 1 (HIGH) until
    ; you press the button and yank it down to 0 (LOW). No floating/static guesswork.
    in   mpr, DDRD                  ; Read current Port D directions
    andi mpr, 0b01001011            ; Set PD7, PD5, PD4 (buttons) & PD2 (RXD1) as inputs (0)
    ori  mpr, (1<<3)                ; Set PD3 (TXD1) as an output (1) so it drives the wire cleanly
    out  DDRD, mpr                  ; Save updated Port D directions

    in   mpr, PORTD                 ; Read current Port D pull-up / output states
    ori  mpr, 0b10111100            ; Turn on pull-ups for PD7/5/4/2; idle TX (PD3) HIGH
    out  PORTD, mpr                 ; Save back (serial lines must rest HIGH when idle)

    ; --- 4. Configure USART1 ("The Walkie-Talkie" Between Boards) ---
    ; Both boards must tune to the exact same speed and packet shape or messages turn to static.
    ; Lab spec: 2400 bps, Double Speed (U2X1=1), Async, 8 data bits, No parity, 2 stop bits.
    ; Formula: UBRR1 = (8,000,000 / (8 * 2400)) - 1 = 415.67 -> round to 416.
    ldi  mpr, high(416)             ; Load high byte of baud divider (416)
    sts  UBRR1H, mpr                ; Write high byte FIRST (hardware rule for 16-bit pairs)
    ldi  mpr, low(416)              ; Load low byte of baud divider (416)
    sts  UBRR1L, mpr                ; Write low byte SECOND

    ; UCSR1A: Turn on Double Speed mode (U2X1 = 1) as required by the lab handout
    ldi  mpr, (1<<U2X1)             ; Set only bit 1 (U2X1)
    sts  UCSR1A, mpr                ; Store into USART1 Control/Status Register A

    ; UCSR1B: Turn on the radio receiver, transmitter, and "doorbell" interrupt on receive
    ; RXCIE1 = ring the interrupt bell whenever a byte arrives so MAIN doesn't have to stare at RX
    ldi  mpr, (1<<RXCIE1)|(1<<RXEN1)|(1<<TXEN1) ; Enable RX interrupt, RX, and TX (UCSZ12=0)
    sts  UCSR1B, mpr                ; Store into USART1 Control/Status Register B

    ; UCSR1C: Set packet layout -> Async (00), No parity (00), 2 stop bits (1), 8-bit data (11)
    ldi  mpr, (1<<USBS1)|(1<<UCSZ11)|(1<<UCSZ10) ; Build bitmask for 8N2 asynchronous mode
    sts  UCSR1C, mpr                ; Store into USART1 Control/Status Register C

    ; --- 5. Configure Timer/Counter1 ("The Stopwatch") ---
    ; Normal mode means it simply counts up by 1 until 65,535 and flips back to 0 (sets TOV1).
    ; Prescaler /256 slows the 8 MHz clock down to 31,250 ticks/sec so 1.5 sec fits in 16 bits.
    ldi  mpr, 0                     ; WGM11:10 = 00 (Normal mode), no hardware output pins
    sts  TCCR1A, mpr                ; Store into Timer1 Control Register A

    ldi  mpr, (1<<CS12)             ; CS12:10 = 100 -> divide clock by 256 (starts timer ticking)
    sts  TCCR1B, mpr                ; Store into Timer1 Control Register B

    ; --- 6. Initialize Game Variables ---
    ; SRAM holds random electrical junk on power-up, so we explicitly clean every variable first.
    clr  mpr                        ; mpr = 0
    sts  oppReady, mpr              ; Opponent has not checked in yet (0)
    ldi  mpr, NONE                  ; Load "nothing picked" code (3)
    sts  myHand, mpr                ; My hand starts unpicked
    sts  oppHand, mpr               ; Opponent's hand starts unpicked
    ldi  mpr, (1<<4)                ; Bit 4 = 1 means PD4 starts out released (not pressed)
    sts  btnPrev, mpr               ; Save initial released state for edge detection
    clr  allowIn                    ; Lock out PD4 until the actual game countdown starts

    ; --- 7. Start LCD & Flush Any Boot-Up Serial Noise ---
    rcall LCDInit                   ; Wake up and configure the LCD screen

    ; Analogy: Empty the mailbox right before turning on the doorbell so a random electrical
    ; spark from powering on the wires doesn't fool us into thinking a real byte arrived.
FLUSH_RX:
    lds  mpr, UCSR1A                ; Check USART1 status flags
    sbrs mpr, RXC1                  ; Is RXC1 set (meaning a stale byte is sitting in UDR1)?
    rjmp FLUSH_DONE                 ; No stale byte -> inbox is clean, move on
    lds  mpr, UDR1                  ; Read and throw away the stale byte
    rjmp FLUSH_RX                   ; Check again in case a second stale byte was buffered
FLUSH_DONE:
    sei                             ; Flip the master interrupt switch ON (RX ISR can now run)

;***********************************************************
;*  Main Program Loop (Runs One Complete Round, Then Repeats)
;***********************************************************
MAIN:
    ; --- Screen 1: Welcome Prompt ---
    ; Note: Program Memory is organized in 16-bit words, while 'lpm' reads 8-bit bytes.
    ; Shifting the label left by 1 (<<1) multiplies by 2 to convert word address -> byte address.
    ldi  ZL, low(STR_WELCOME<<1)    ; Point Z at "Welcome!" text in Flash
    ldi  ZH, high(STR_WELCOME<<1)   ; Load high byte of address
    rcall CopyLine1                 ; Copy those 16 characters into LCD Line 1 buffer
    ldi  ZL, low(STR_PRESS<<1)      ; Point Z at "Please press PD7"
    ldi  ZH, high(STR_PRESS<<1)     ; Load high byte of address
    rcall CopyLine2                 ; Copy those 16 characters into LCD Line 2 buffer
    rcall LCDWrite                  ; Push both lines onto the physical LCD screen

    ; --- Wait for Player to Press PD7 ---
WAIT_PD7:
    sbic PIND, 7                    ; Skip next line if PD7 is 0 (pressed)
    rjmp WAIT_PD7                   ; Still 1 (unpressed), keep checking
    ldi  waitcnt, 5                 ; 5 x ~20ms = ~100ms debounce (safely under 150ms lab limit)
    rcall Wait                      ; Let mechanical button contacts stop bouncing

    ; Tell the other board we are ready to play
    ldi  mpr, SendReady             ; Load ready handshake code ($FF)
    rcall USART_Send                ; Transmit it over TXD1

    ; If the opponent ALREADY sent ready while we were still on the Welcome screen,
    ; skip the waiting screen and jump straight into the game!
    lds  mpr, oppReady              ; Check our sticky-note flag
    cpi  mpr, 1                     ; Did the opponent already check in?
    breq GAME_START                 ; Yes -> start immediately

    ; --- Screen 2: Ready & Waiting for Opponent ---
    ldi  ZL, low(STR_READY<<1)      ; Point Z at "Ready. Waiting  "
    ldi  ZH, high(STR_READY<<1)     ; Load high byte
    rcall CopyLine1                 ; Copy to Line 1 buffer
    ldi  ZL, low(STR_OPP<<1)        ; Point Z at "for the opponent"
    ldi  ZH, high(STR_OPP<<1)       ; Load high byte
    rcall CopyLine2                 ; Copy to Line 2 buffer
    rcall LCDWrite                  ; Update LCD screen

    ; --- Wait for Opponent, Re-Pinging Every 0.5 Seconds ---
    ; Analogy: Instead of shouting "I'm ready!" once and hoping the other board wasn't still
    ; booting up, we calmly re-send "I'm ready!" every half-second using Timer1 until they reply.
WAIT_OPP_INIT:
    ldi  mpr, high(TimerHalf)       ; Load high byte of 0.5-sec pre-wind value (49911)
    sts  TCNT1H, mpr                ; Write HIGH byte first (puts it in hardware's temp airlock)
    ldi  mpr, low(TimerHalf)        ; Load low byte of 49911
    sts  TCNT1L, mpr                ; Write LOW byte second (latches all 16 bits at once)
    ldi  mpr, (1<<TOV1)             ; AVR quirk: you CLEAR an interrupt flag by writing a 1 to it
    out  TIFR1, mpr                 ; Clear any old Timer1 overflow flag

WAIT_OPP:
    lds  mpr, oppReady              ; Check if background RX ISR set oppReady = 1
    cpi  mpr, 1                     ; Did opponent reply yet?
    breq GAME_START                 ; Yes! Jump into the game
    sbis TIFR1, TOV1                ; Has 0.5 seconds passed on Timer1 yet?
    rjmp WAIT_OPP                   ; Not yet -> keep checking oppReady

    ldi  mpr, SendReady             ; 0.5 sec elapsed -> load ready code again
    rcall USART_Send                ; Re-send ready in case opponent missed the first one
    rjmp WAIT_OPP_INIT              ; Restart the 0.5-sec stopwatch and keep waiting

    ; --- Screen 3: Game Start & 6-Second Gesture Selection ---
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

    ; Show "Game start" on Line 1 and leave Line 2 blank until player presses PD4
    ldi  ZL, low(STR_START<<1)      ; Point Z at "Game start      "
    ldi  ZH, high(STR_START<<1)     ; Load high byte
    rcall CopyLine1                 ; Copy to Line 1
    ldi  ZL, low(STR_BLANK<<1)      ; Point Z at 16 blank spaces
    ldi  ZH, high(STR_BLANK<<1)     ; Load high byte
    rcall CopyLine2                 ; Copy to Line 2
    rcall LCDWrite                  ; Update screen

    ; Unlock PD4 and run the 6-second (4 x 1.5s) LED countdown while player picks a hand
    ldi  allowIn, 1                 ; Open the gate: CheckPD4 will now run during countdown
    rcall Countdown                 ; Count down 4 LEDs (6 seconds total)
    clr  allowIn                    ; Time's up! Lock PD4 again

    ; Wipe oppReady one more time here in case the opponent's final confirmation byte
    ; arrived a few milliseconds late during our 6-second countdown.
    clr  mpr                        ; mpr = 0
    sts  oppReady, mpr              ; Guarantee clean slate for Round 2

    ; Safety fallback: if either player never pressed PD4, both boards default that player to Rock
    lds  mpr, myHand                ; Read my final hand
    cpi  mpr, NONE                  ; Did I forget to pick?
    brne CHECK_OPP                  ; No, I picked -> check opponent next
    ldi  mpr, ROCK                  ; Yes -> default to Rock
    sts  myHand, mpr                ; Save Rock as my hand
CHECK_OPP:
    lds  mpr, oppHand               ; Read opponent's final hand
    cpi  mpr, NONE                  ; Did opponent forget to pick?
    brne SHOW_HANDS                 ; No -> go show both hands
    ldi  mpr, ROCK                  ; Yes -> default opponent to Rock
    sts  oppHand, mpr               ; Save Rock as opponent's hand

    ; --- Screen 4: Reveal Both Hands (Line 1 = Opponent, Line 2 = Me) ---
SHOW_HANDS:
    lds  mpr, oppHand               ; Get opponent's hand number (0, 1, or 2)
    rcall LoadHandZ                 ; Point Z at matching word ("Rock", "Paper", or "Scissor")
    rcall CopyLine1                 ; Put opponent's hand on Line 1
    lds  mpr, myHand                ; Get my hand number (0, 1, or 2)
    rcall LoadHandZ                 ; Point Z at my matching word
    rcall CopyLine2                 ; Put my hand on Line 2
    rcall LCDWrite                  ; Reveal both hands on the LCD

    rcall Countdown                 ; Hold reveal screen for 6 seconds (PD4 is locked)

    ; --- Screen 5: Decide Winner Using Circular Math ---
    ; Math trick: Since Rock=0, Paper=1, Scissor=2, computing (myHand - oppHand) mod 3 gives:
    ;   0 = Draw (same hand)
    ;   1 = I Win (Paper-Rock=1, Scissor-Paper=1, Rock-Scissor=-2 -> +3 = 1)
    ;   2 = I Lose (all other combinations)
    lds  mpr, myHand                ; mpr = my hand (0..2)
    lds  temp, oppHand              ; temp = opponent hand (0..2)
    sub  mpr, temp                  ; mpr = myHand - oppHand (result is between -2 and +2)
    brpl RESULT_CHECK               ; If result >= 0 (plus), no wrap needed
    subi mpr, -3                    ; Result was negative (-1 or -2), so add 3 to wrap into 1 or 2
RESULT_CHECK:
    cpi  mpr, 0                     ; Difference == 0?
    breq RESULT_DRAW                ; Same hand -> Draw!
    cpi  mpr, 1                     ; Difference == 1?
    breq RESULT_WIN                 ; I beat them -> You won!
    ldi  ZL, low(STR_LOST<<1)       ; Otherwise difference == 2 -> point Z at "You lost!"
    ldi  ZH, high(STR_LOST<<1)      ; Load high byte
    rjmp RESULT_SHOW                ; Jump to display step
RESULT_WIN:
    ldi  ZL, low(STR_WON<<1)        ; Point Z at "You won!"
    ldi  ZH, high(STR_WON<<1)       ; Load high byte
    rjmp RESULT_SHOW                ; Jump to display step
RESULT_DRAW:
    ldi  ZL, low(STR_DRAW<<1)       ; Point Z at "Draw!"
    ldi  ZH, high(STR_DRAW<<1)      ; Load high byte
RESULT_SHOW:
    rcall CopyLine1                 ; Overwrite Line 1 buffer with win/lose/draw message
    rcall LCDWrLn1                  ; Refresh ONLY Line 1 so my hand stays visible on Line 2

    rcall Countdown                 ; Hold outcome screen for 6 seconds

    rjmp MAIN                       ; Round complete -> loop back to Welcome screen

;***********************************************************
;*  Functions and Subroutines
;***********************************************************

;-----------------------------------------------------------
; Func: USART_Receive (Interrupt Service Routine / ISR)
; Desc: Runs automatically in the background the moment a byte
;       arrives from the other board.
; Analogy: Like pausing your movie to answer the door, jotting
;          down the message on a sticky note, and hitting play
;          again without losing your place.
;-----------------------------------------------------------
USART_Receive:
    push mpr                        ; Save whatever MAIN was holding in mpr
    in   mpr, SREG                  ; Copy CPU's math/comparison flags (Status Register)
    push mpr                        ; Save SREG too (otherwise we'd corrupt MAIN's 'cpi'/'breq'!)

    lds  mpr, UDR1                  ; Pull the freshly arrived byte out of the serial inbox
    cpi  mpr, SendReady             ; Is it the $FF "I'm ready!" handshake?
    brne RX_HAND                    ; No -> treat it as a hand gesture
    ldi  mpr, 1                     ; Yes -> write 1 onto our oppReady sticky note
    sts  oppReady, mpr              ; Store flag so MAIN sees it
    rjmp RX_DONE                    ; Done handling ready byte

RX_HAND:
    ; Safety bouncer: Only accept 0 (Rock), 1 (Paper), or 2 (Scissor).
    ; If wire noise creates a bogus number like 15, drop it so LoadHandZ never prints garbage.
    cpi  mpr, 3                     ; Compare received byte against 3
    brsh RX_DONE                    ; Branch if Same or Higher (>= 3): ignore noisy byte
    sts  oppHand, mpr               ; Valid hand -> save silently (don't show on LCD yet)

RX_DONE:
    pop  mpr                        ; Pull MAIN's saved Status Register off the stack
    out  SREG, mpr                  ; Restore MAIN's flags exactly as they were
    pop  mpr                        ; Restore MAIN's mpr value
    reti                            ; Return from interrupt AND turn interrupts back on

;-----------------------------------------------------------
; Func: USART_Send
; Desc: Sends the byte in 'mpr' to the opponent over TXD1.
; Analogy: Checks that the outbox tray is empty before dropping
;          a new letter into it so two letters don't collide.
;-----------------------------------------------------------
USART_Send:
    push temp                       ; Save temp so caller doesn't lose its value
US_WAIT:
    lds  temp, UCSR1A               ; Read USART1 status flags
    sbrs temp, UDRE1                ; Is UDRE1 == 1 (outbox buffer empty and ready)?
    rjmp US_WAIT                    ; No, previous byte still leaving -> wait
    sts  UDR1, mpr                  ; Drop our byte into UDR1; hardware shifts it out automatically
    pop  temp                       ; Restore temp
    ret                             ; Return to caller

;-----------------------------------------------------------
; Func: Countdown
; Desc: Lights all 4 LEDs (PB7-4), then turns them off one by
;       one every 1.5 seconds (4 x 1.5s = 6 seconds total).
;-----------------------------------------------------------
Countdown:
    push ledPat                     ; Save ledPat on stack
    push cdCount                    ; Save cdCount on stack

    ldi  ledPat, 0b11110000         ; Start with all 4 upper LEDs ON (PB7, PB6, PB5, PB4)
    rcall SetLEDs                   ; Display them on Port B
    ldi  cdCount, 4                 ; 4 steps to count down
CD_LOOP:
    rcall Wait15                    ; Wait 1.5 seconds (also listens to PD4 if allowIn == 1)
    lsr  ledPat                     ; Shift pattern right: 11110000 -> 01111000 -> 00111100...
    andi ledPat, 0b11110000         ; Chop off bits that slid into PB3-0 -> 01110000, 00110000...
    rcall SetLEDs                   ; Update LEDs (one fewer LED is now lit)
    dec  cdCount                    ; One step finished
    brne CD_LOOP                    ; Repeat until all 4 LEDs are off

    pop  cdCount                    ; Restore cdCount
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
    push mpr                        ; Save mpr
    ldi  mpr, high(TimerStart)      ; Load high byte of 18,661
    sts  TCNT1H, mpr                ; Write HIGH byte first (hardware 16-bit airlock rule)
    ldi  mpr, low(TimerStart)       ; Load low byte of 18,661
    sts  TCNT1L, mpr                ; Write LOW byte second (loads both bytes simultaneously)
    ldi  mpr, (1<<TOV1)             ; Prepare bitmask to clear TOV1 (writing 1 clears it)
    out  TIFR1, mpr                 ; Clear any previous overflow flag before starting
W15_LOOP:
    tst  allowIn                    ; Are we in the hand-selection phase (allowIn == 1)?
    breq W15_CHECK                  ; No (0) -> skip checking PD4
    rcall CheckPD4                  ; Yes (1) -> check if player pressed PD4 to switch hand
W15_CHECK:
    sbis TIFR1, TOV1                ; Did Timer1 roll over (TOV1 == 1)? Skip next line if yes
    rjmp W15_LOOP                   ; Still counting -> keep looping
    pop  mpr                        ; Restore mpr
    ret                             ; 1.5 seconds have passed!

;-----------------------------------------------------------
; Func: CheckPD4
; Desc: Detects a fresh press of PD4 ("edge detection") so
;       holding the button down only cycles the hand ONCE.
; Analogy: Comparing a photo of the button right now with a
;          photo from a millisecond ago. We only act when it
;          just transitioned from UP (1) to DOWN (0).
;-----------------------------------------------------------
CheckPD4:
    push mpr                        ; Save mpr
    push temp                       ; Save temp
    push waitcnt                    ; Save waitcnt

    in   mpr, PIND                  ; Read all Port D pins right now
    andi mpr, (1<<4)                ; Isolate ONLY PD4 (0 = pressed, 0b00010000 = released)
    lds  temp, btnPrev              ; Load what PD4 looked like last time we checked
    sts  btnPrev, mpr               ; Update saved state for the next check
    cp   mpr, temp                  ; Is the current state identical to the previous state?
    breq CP_DONE                    ; Yes (still held or still released) -> do nothing
    tst  mpr                        ; It changed! Is it now 0 (just pressed) or non-0 (released)?
    brne CP_RELEASE                 ; Non-zero means finger just lifted off -> just debounce

    rcall NextHand                  ; Just went from UP to DOWN -> cycle to next hand!
CP_RELEASE:
    ldi  waitcnt, 5                 ; Wait ~100ms so noisy switch springs settle down
    rcall Wait                      ; Run short debounce delay (under 150ms lab limit)

CP_DONE:
    pop  waitcnt                    ; Restore waitcnt
    pop  temp                       ; Restore temp
    pop  mpr                        ; Restore mpr
    ret                             ; Return to caller

;-----------------------------------------------------------
; Func: NextHand
; Desc: Cycles Rock (0) -> Paper (1) -> Scissor (2) -> Rock (0),
;       sends the new choice to the opponent, and updates Line 2.
;-----------------------------------------------------------
NextHand:
    push mpr                        ; Save mpr
    lds  mpr, myHand                ; Load current hand (3 if first press, else 0, 1, or 2)
    inc  mpr                        ; Move to next hand (NONE(3)->4, Rock->1, Paper->2, Scissor->3)
    cpi  mpr, 3                     ; Did we go past Scissor (or start from NONE)?
    brlo NH_SAVE                    ; If less than 3 (valid 0, 1, or 2), keep it
    ldi  mpr, ROCK                  ; Otherwise wrap back around to Rock (0)
NH_SAVE:
    sts  myHand, mpr                ; Save our new hand choice in SRAM
    rcall USART_Send                ; Immediately transmit the new choice to opponent
    rcall LoadHandZ                 ; Point Z at the text name for this hand
    rcall CopyLine2                 ; Copy name into LCD Line 2 buffer
    rcall LCDWrLn2                  ; Refresh Line 2 immediately so screen feels snappy
    pop  mpr                        ; Restore mpr
    ret                             ; Return to caller

;-----------------------------------------------------------
; Func: LoadHandZ
; Desc: Points Z at "Rock", "Paper", or "Scissor" based on the
;       number in 'mpr' (0, 1, or 2).
; Analogy: Like apartment mailboxes that are each 16 inches wide.
;          To find mailbox #N, start at mailbox #0 and jump forward N*16.
;-----------------------------------------------------------
LoadHandZ:
    push mpr                        ; Save mpr
    push temp                       ; Save temp
    ldi  ZL, low(STR_ROCK<<1)       ; Start Z at the beginning of "Rock" (hand 0)
    ldi  ZH, high(STR_ROCK<<1)      ; Load high byte of "Rock" address
    swap mpr                        ; Clever trick: swapping halves of a byte multiplies by 16!
    add  ZL, mpr                    ; Add offset (0, 16, or 32) to low byte of Z
    clr  temp                       ; temp = 0 (needed for carry-only addition)
    adc  ZH, temp                   ; If ZL overflowed past 255, carry the 1 into ZH
    pop  temp                       ; Restore temp
    pop  mpr                        ; Restore mpr
    ret                             ; Z now points right at the chosen hand's string

;-----------------------------------------------------------
; Func: CopyLine1 / CopyLine2
; Desc: Copies 16 characters from Flash (Z) into the LCD's
;       SRAM screen buffer: Line 1 ($0100) or Line 2 ($0110).
;-----------------------------------------------------------
CopyLine1:
    ldi  YL, low($0100)             ; Point Y at start of LCD Line 1 buffer in SRAM
    ldi  YH, high($0100)            ; High byte of $0100
    rjmp CopyStr                    ; Jump to shared copy loop
CopyLine2:
    ldi  YL, low($0110)             ; Point Y at start of LCD Line 2 buffer in SRAM
    ldi  YH, high($0110)            ; High byte of $0110
CopyStr:
    push mpr                        ; Save mpr
    push temp                       ; Save temp
    ldi  temp, 16                   ; Every LCD row is exactly 16 characters wide
CS_LOOP:
    lpm  mpr, Z+                    ; Read 1 character from Flash and advance Z
    st   Y+, mpr                    ; Write that character into SRAM buffer and advance Y
    dec  temp                       ; One fewer character left to copy
    brne CS_LOOP                    ; Loop until all 16 characters are copied
    pop  temp                       ; Restore temp
    pop  mpr                        ; Restore mpr
    ret                             ; Return to caller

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
;*  Stored Program Data (Fixed Text Strings in Flash)
;*  Every string is padded with spaces to EXACTLY 16 chars so
;*  writing a shorter word automatically erases leftover text.
;***********************************************************
STR_WELCOME:
    .DB     "Welcome!        "      ; Line 1 welcome prompt
STR_PRESS:
    .DB     "Please press PD7"      ; Line 2 welcome prompt
STR_READY:
    .DB     "Ready. Waiting  "      ; Line 1 waiting prompt
STR_OPP:
    .DB     "for the opponent"      ; Line 2 waiting prompt
STR_START:
    .DB     "Game start      "      ; Line 1 game start prompt
STR_BLANK:
    .DB     "                "      ; 16 spaces to wipe Line 2 clean
STR_WON:
    .DB     "You won!        "      ; Line 1 win message
STR_LOST:
    .DB     "You lost!       "      ; Line 1 lose message
STR_DRAW:
    .DB     "Draw!           "      ; Line 1 draw message

; IMPORTANT: Keep these 3 strings in this exact order and back-to-back!
; LoadHandZ jumps forward by hand*16 bytes starting from STR_ROCK.
STR_ROCK:
    .DB     "Rock            "      ; Hand 0 (offset +0)
STR_PAPER:
    .DB     "Paper           "      ; Hand 1 (offset +16)
STR_SCISSOR:
    .DB     "Scissor         "      ; Hand 2 (offset +32)

;***********************************************************
;*  Additional Program Includes
;***********************************************************
.include "LCDDriver.asm"            ; Include the LCD Driver library
; End of file