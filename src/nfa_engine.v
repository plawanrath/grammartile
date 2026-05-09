// SPDX-License-Identifier: Apache-2.0
//
// nfa_engine.v
// ------------------------------------------------------------------
// 64-bit one-hot bit-parallel Glushkov NFA, with the V1 JSON
// transition matrix baked into combinational logic.
//
// V1 grammar:
//
//   value  = object | array | string | number | "true" | "false" | "null"
//   object = "{" [ pair ("," pair)* ] "}"
//   pair   = string ":" value
//   array  = "[" [ value ("," value)* ] "]"
//   string = '"' (any byte except '"' '\\')* (BSLASH any-byte)* '"'
//   number = "-"? ("0" | [1-9][0-9]*) ("." [0-9]+)? ([eE] [+\-]? [0-9]+)?
//
// The chip recognises all three JSON literals on chip (case-strict; "True"
// is rejected). `\uXXXX` unicode escape is accepted permissively (any 4
// bytes after `\u` advance through string content).
//
// Every state is one bit of a 64-bit register. The accept output is
// combinational: state[ACCEPT] & stack_empty.
//
// Edge actions (push / pop) are emitted alongside the next-state
// computation so the stack module can react in the same cycle.
//
// Bit-parallel semantics: more than one state bit can be active at
// once (NFA non-determinism). This happens around number termination
// (e.g. "1" simultaneously occupies S11_NUM_INTNZ and S63_ACCEPT).
//
// CHECKPOINT/RESTORE: the engine carries a 64-bit shadow register.
//   - CHECKPOINT copies state -> shadow in one cycle.
//   - RESTORE  copies shadow -> state in one cycle.
//   - LOAD_STATE writes state directly from the host bus, leaving shadow alone.
// ------------------------------------------------------------------

`default_nettype none

module nfa_engine (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        reset_engine,
    input  wire        advance,

    input  wire [4:0]  cclass,
    input  wire [3:0]  stack_top,
    input  wire        stack_empty,

    input  wire        load_strobe,
    input  wire [63:0] load_nfa,

    input  wire        checkpoint_strobe,
    input  wire        restore_strobe,

    output reg  [63:0] state,
    output wire        accept_bit,
    output wire        invalid_byte,

    output wire        push_req,
    output wire        pop_req,
    output wire [3:0]  push_sym
);

    // ---------- Char-class constants (5-bit) ------------------------
    localparam C_WS         = 5'd0;
    localparam C_LBRACE     = 5'd1;
    localparam C_RBRACE     = 5'd2;
    localparam C_LBRACK     = 5'd3;
    localparam C_RBRACK     = 5'd4;
    localparam C_COMMA      = 5'd5;
    localparam C_COLON      = 5'd6;
    localparam C_QUOTE      = 5'd7;
    localparam C_BSLASH     = 5'd8;
    localparam C_MINUS      = 5'd9;
    localparam C_PLUS       = 5'd10;
    localparam C_DIGIT0     = 5'd11;
    localparam C_DIG19      = 5'd12;
    localparam C_DOT        = 5'd13;
    localparam C_EE_LO      = 5'd14;
    localparam C_T          = 5'd15;
    localparam C_R          = 5'd16;
    localparam C_U          = 5'd17;
    localparam C_F          = 5'd18;
    localparam C_A          = 5'd19;
    localparam C_L          = 5'd20;
    localparam C_S          = 5'd21;
    localparam C_N          = 5'd22;
    /* verilator lint_off UNUSEDPARAM */
    // The encoder produces these classes; the NFA catches them via the
    // default branch of each state's case statement (e.g. STR_BODY in
    // strings, everything else as a rejection path). Kept as named
    // parameters for documentation against char_class.v.
    localparam C_B          = 5'd23;
    localparam C_SLASH      = 5'd24;
    localparam C_HEX_LO_CD  = 5'd25;
    localparam C_HEX_UP_AF  = 5'd26;
    localparam C_STR_BODY   = 5'd28;
    /* verilator lint_on UNUSEDPARAM */
    localparam C_EE_UP      = 5'd27;

    // ---------- Stack symbols ---------------------------------------
    localparam SYM_OBJ = 4'h1;
    localparam SYM_ARR = 4'h2;

    // ---------- State bit positions (one-hot in state[63:0]) --------
    localparam S0_BETWEEN     = 0;   // initial / between top-level values
    localparam S1_OBJ_EXPK    = 1;
    localparam S2_OBJ_AFTK    = 2;
    localparam S3_OBJ_EXPV    = 3;
    localparam S4_ARR_EXPV    = 4;
    localparam S5_STR         = 5;
    localparam S6_KSTR        = 6;
    localparam S7_STR_ESC     = 7;
    localparam S8_KSTR_ESC    = 8;
    localparam S9_NUM_NEEDD   = 9;
    localparam S10_NUM_INTZ   = 10;
    localparam S11_NUM_INTNZ  = 11;
    localparam S12_NUM_AFTDOT = 12;
    localparam S13_NUM_FRAC   = 13;
    localparam S14_NUM_EXPI   = 14;
    localparam S15_NUM_EXPS   = 15;
    localparam S16_NUM_EXPD   = 16;
    localparam S17_LIT_T1     = 17;
    localparam S18_LIT_T2     = 18;
    localparam S19_LIT_T3     = 19;
    localparam S20_LIT_F1     = 20;
    localparam S21_LIT_F2     = 21;
    localparam S22_LIT_F3     = 22;
    localparam S23_LIT_F4     = 23;
    localparam S24_LIT_N1     = 24;
    localparam S25_LIT_N2     = 25;
    localparam S26_LIT_N3     = 26;
    // bits 27..62 are spare
    localparam S63_ACCEPT     = 63;

    // ---------- Combinational next-state logic ----------------------
    reg [63:0] state_shadow;

    reg [63:0] next_state;
    reg        nx_push;
    reg        nx_pop;
    reg [3:0]  nx_push_sym;

    always @* begin
        next_state  = 64'b0;
        nx_push     = 1'b0;
        nx_pop      = 1'b0;
        nx_push_sym = 4'h0;

        // ============ S0_BETWEEN ============
        if (state[S0_BETWEEN]) begin
            case (cclass)
                C_WS:     next_state[S0_BETWEEN]     = 1'b1;
                C_QUOTE:  next_state[S5_STR]         = 1'b1;
                C_LBRACE: begin
                    next_state[S1_OBJ_EXPK]          = 1'b1;
                    nx_push     = 1'b1;
                    nx_push_sym = SYM_OBJ;
                end
                C_LBRACK: begin
                    next_state[S4_ARR_EXPV]          = 1'b1;
                    nx_push     = 1'b1;
                    nx_push_sym = SYM_ARR;
                end
                C_MINUS:  next_state[S9_NUM_NEEDD]   = 1'b1;
                C_DIGIT0: begin
                    next_state[S10_NUM_INTZ]         = 1'b1;
                    next_state[S63_ACCEPT]           = 1'b1;
                end
                C_DIG19: begin
                    next_state[S11_NUM_INTNZ]        = 1'b1;
                    next_state[S63_ACCEPT]           = 1'b1;
                end
                C_T: next_state[S17_LIT_T1] = 1'b1;
                C_F: next_state[S20_LIT_F1] = 1'b1;
                C_N: next_state[S24_LIT_N1] = 1'b1;
                default: ;
            endcase
        end

        // ============ S1_OBJ_EXPK ============
        if (state[S1_OBJ_EXPK]) begin
            case (cclass)
                C_WS:    next_state[S1_OBJ_EXPK] = 1'b1;
                C_QUOTE: next_state[S6_KSTR]     = 1'b1;
                C_RBRACE: begin
                    if (~stack_empty && stack_top == SYM_OBJ) begin
                        next_state[S63_ACCEPT] = 1'b1;
                        nx_pop = 1'b1;
                    end
                end
                default: ;
            endcase
        end

        // ============ S2_OBJ_AFTK ============
        if (state[S2_OBJ_AFTK]) begin
            case (cclass)
                C_WS:    next_state[S2_OBJ_AFTK] = 1'b1;
                C_COLON: next_state[S3_OBJ_EXPV] = 1'b1;
                default: ;
            endcase
        end

        // ============ S3_OBJ_EXPV ============
        if (state[S3_OBJ_EXPV]) begin
            case (cclass)
                C_WS:     next_state[S3_OBJ_EXPV] = 1'b1;
                C_QUOTE:  next_state[S5_STR]      = 1'b1;
                C_LBRACE: begin
                    next_state[S1_OBJ_EXPK] = 1'b1;
                    nx_push = 1'b1; nx_push_sym = SYM_OBJ;
                end
                C_LBRACK: begin
                    next_state[S4_ARR_EXPV] = 1'b1;
                    nx_push = 1'b1; nx_push_sym = SYM_ARR;
                end
                C_MINUS:  next_state[S9_NUM_NEEDD] = 1'b1;
                C_DIGIT0: begin
                    next_state[S10_NUM_INTZ] = 1'b1;
                    next_state[S63_ACCEPT]   = 1'b1;
                end
                C_DIG19: begin
                    next_state[S11_NUM_INTNZ] = 1'b1;
                    next_state[S63_ACCEPT]    = 1'b1;
                end
                C_T: next_state[S17_LIT_T1] = 1'b1;
                C_F: next_state[S20_LIT_F1] = 1'b1;
                C_N: next_state[S24_LIT_N1] = 1'b1;
                default: ;
            endcase
        end

        // ============ S4_ARR_EXPV ============
        if (state[S4_ARR_EXPV]) begin
            case (cclass)
                C_WS:     next_state[S4_ARR_EXPV] = 1'b1;
                C_QUOTE:  next_state[S5_STR]      = 1'b1;
                C_LBRACE: begin
                    next_state[S1_OBJ_EXPK] = 1'b1;
                    nx_push = 1'b1; nx_push_sym = SYM_OBJ;
                end
                C_LBRACK: begin
                    next_state[S4_ARR_EXPV] = 1'b1;
                    nx_push = 1'b1; nx_push_sym = SYM_ARR;
                end
                C_MINUS:  next_state[S9_NUM_NEEDD] = 1'b1;
                C_DIGIT0: begin
                    next_state[S10_NUM_INTZ] = 1'b1;
                    next_state[S63_ACCEPT]   = 1'b1;
                end
                C_DIG19: begin
                    next_state[S11_NUM_INTNZ] = 1'b1;
                    next_state[S63_ACCEPT]    = 1'b1;
                end
                C_T: next_state[S17_LIT_T1] = 1'b1;
                C_F: next_state[S20_LIT_F1] = 1'b1;
                C_N: next_state[S24_LIT_N1] = 1'b1;
                C_RBRACK: begin
                    if (~stack_empty && stack_top == SYM_ARR) begin
                        next_state[S63_ACCEPT] = 1'b1;
                        nx_pop = 1'b1;
                    end
                end
                default: ;
            endcase
        end

        // ============ S5_STR (value string) ============
        if (state[S5_STR]) begin
            case (cclass)
                C_QUOTE:  next_state[S63_ACCEPT]  = 1'b1;
                C_BSLASH: next_state[S7_STR_ESC]  = 1'b1;
                default:  next_state[S5_STR]      = 1'b1; // any other byte stays in string
            endcase
        end

        // ============ S6_KSTR (key string) ============
        if (state[S6_KSTR]) begin
            case (cclass)
                C_QUOTE:  next_state[S2_OBJ_AFTK] = 1'b1;
                C_BSLASH: next_state[S8_KSTR_ESC] = 1'b1;
                default:  next_state[S6_KSTR]     = 1'b1;
            endcase
        end

        // ============ S7_STR_ESC / S8_KSTR_ESC ============
        // V1 simplification: any byte after backslash is accepted and we
        // return to string content. `\uXXXX` is therefore permissive.
        if (state[S7_STR_ESC])  next_state[S5_STR]  = 1'b1;
        if (state[S8_KSTR_ESC]) next_state[S6_KSTR] = 1'b1;

        // ============ S9_NUM_NEEDD (after '-', need digit) ============
        if (state[S9_NUM_NEEDD]) begin
            case (cclass)
                C_DIGIT0: begin
                    next_state[S10_NUM_INTZ] = 1'b1;
                    next_state[S63_ACCEPT]   = 1'b1;
                end
                C_DIG19: begin
                    next_state[S11_NUM_INTNZ] = 1'b1;
                    next_state[S63_ACCEPT]    = 1'b1;
                end
                default: ;
            endcase
        end

        // ============ S10_NUM_INTZ (int = '0', cannot grow) ============
        if (state[S10_NUM_INTZ]) begin
            case (cclass)
                C_DOT:   next_state[S12_NUM_AFTDOT] = 1'b1;
                C_EE_LO,
                C_EE_UP: next_state[S14_NUM_EXPI]   = 1'b1;
                default: ;
            endcase
        end

        // ============ S11_NUM_INTNZ (int 1-9 .., more ok) ============
        if (state[S11_NUM_INTNZ]) begin
            case (cclass)
                C_DIGIT0,
                C_DIG19: begin
                    next_state[S11_NUM_INTNZ] = 1'b1;
                    next_state[S63_ACCEPT]    = 1'b1;
                end
                C_DOT:   next_state[S12_NUM_AFTDOT] = 1'b1;
                C_EE_LO,
                C_EE_UP: next_state[S14_NUM_EXPI]   = 1'b1;
                default: ;
            endcase
        end

        // ============ S12_NUM_AFTDOT (need fractional digit) ============
        if (state[S12_NUM_AFTDOT]) begin
            case (cclass)
                C_DIGIT0,
                C_DIG19: begin
                    next_state[S13_NUM_FRAC] = 1'b1;
                    next_state[S63_ACCEPT]   = 1'b1;
                end
                default: ;
            endcase
        end

        // ============ S13_NUM_FRAC ============
        if (state[S13_NUM_FRAC]) begin
            case (cclass)
                C_DIGIT0,
                C_DIG19: begin
                    next_state[S13_NUM_FRAC] = 1'b1;
                    next_state[S63_ACCEPT]   = 1'b1;
                end
                C_EE_LO,
                C_EE_UP: next_state[S14_NUM_EXPI] = 1'b1;
                default: ;
            endcase
        end

        // ============ S14_NUM_EXPI (after e/E) ============
        if (state[S14_NUM_EXPI]) begin
            case (cclass)
                C_PLUS,
                C_MINUS: next_state[S15_NUM_EXPS] = 1'b1;
                C_DIGIT0,
                C_DIG19: begin
                    next_state[S16_NUM_EXPD] = 1'b1;
                    next_state[S63_ACCEPT]   = 1'b1;
                end
                default: ;
            endcase
        end

        // ============ S15_NUM_EXPS (after exp sign, need digit) ============
        if (state[S15_NUM_EXPS]) begin
            case (cclass)
                C_DIGIT0,
                C_DIG19: begin
                    next_state[S16_NUM_EXPD] = 1'b1;
                    next_state[S63_ACCEPT]   = 1'b1;
                end
                default: ;
            endcase
        end

        // ============ S16_NUM_EXPD ============
        if (state[S16_NUM_EXPD]) begin
            case (cclass)
                C_DIGIT0,
                C_DIG19: begin
                    next_state[S16_NUM_EXPD] = 1'b1;
                    next_state[S63_ACCEPT]   = 1'b1;
                end
                default: ;
            endcase
        end

        // ============ Literal: TRUE ============
        if (state[S17_LIT_T1]) begin
            if (cclass == C_R) next_state[S18_LIT_T2] = 1'b1;
        end
        if (state[S18_LIT_T2]) begin
            if (cclass == C_U) next_state[S19_LIT_T3] = 1'b1;
        end
        if (state[S19_LIT_T3]) begin
            // case-strict: only lowercase 'e' accepts. Uppercase 'E' (C_EE_UP) is rejected.
            if (cclass == C_EE_LO) next_state[S63_ACCEPT] = 1'b1;
        end

        // ============ Literal: FALSE ============
        if (state[S20_LIT_F1]) begin
            if (cclass == C_A) next_state[S21_LIT_F2] = 1'b1;
        end
        if (state[S21_LIT_F2]) begin
            if (cclass == C_L) next_state[S22_LIT_F3] = 1'b1;
        end
        if (state[S22_LIT_F3]) begin
            if (cclass == C_S) next_state[S23_LIT_F4] = 1'b1;
        end
        if (state[S23_LIT_F4]) begin
            if (cclass == C_EE_LO) next_state[S63_ACCEPT] = 1'b1;
        end

        // ============ Literal: NULL ============
        if (state[S24_LIT_N1]) begin
            if (cclass == C_U) next_state[S25_LIT_N2] = 1'b1;
        end
        if (state[S25_LIT_N2]) begin
            if (cclass == C_L) next_state[S26_LIT_N3] = 1'b1;
        end
        if (state[S26_LIT_N3]) begin
            if (cclass == C_L) next_state[S63_ACCEPT] = 1'b1;
        end

        // ============ S63_ACCEPT (a value just completed) ============
        if (state[S63_ACCEPT]) begin
            case (cclass)
                C_WS: next_state[S63_ACCEPT] = 1'b1;
                C_COMMA: begin
                    if (~stack_empty && stack_top == SYM_OBJ)
                        next_state[S1_OBJ_EXPK] = 1'b1;
                    else if (~stack_empty && stack_top == SYM_ARR)
                        next_state[S4_ARR_EXPV] = 1'b1;
                end
                C_RBRACE: begin
                    if (~stack_empty && stack_top == SYM_OBJ) begin
                        next_state[S63_ACCEPT] = 1'b1;
                        nx_pop = 1'b1;
                    end
                end
                C_RBRACK: begin
                    if (~stack_empty && stack_top == SYM_ARR) begin
                        next_state[S63_ACCEPT] = 1'b1;
                        nx_pop = 1'b1;
                    end
                end
                default: ;
            endcase
        end
    end

    // ---------- Sequential state register ---------------------------
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state        <= 64'b1; // S0
            state_shadow <= 64'b1;
        end else if (reset_engine) begin
            state        <= 64'b1;
            state_shadow <= 64'b1;
        end else begin
            // Active state — priority: restore > load > advance.
            if (restore_strobe)
                state <= state_shadow;
            else if (load_strobe)
                state <= load_nfa;
            else if (advance)
                state <= next_state;

            // Shadow update — independent of active register.
            if (checkpoint_strobe)
                state_shadow <= state;
        end
    end

    // ---------- Outputs ---------------------------------------------
    assign accept_bit   = state[S63_ACCEPT] & stack_empty;
    assign invalid_byte = advance & (next_state == 64'b0);

    assign push_req = advance & nx_push;
    assign pop_req  = advance & nx_pop;
    assign push_sym = nx_push_sym;

endmodule
