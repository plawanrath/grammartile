// SPDX-License-Identifier: Apache-2.0
//
// tt_um_grammartile.v
// ------------------------------------------------------------------
// Tiny Tapeout top wrapper.
//
//   Pin map (see info.yaml + docs/architecture.md):
//     ui_in[0] : SPI SCK
//     ui_in[1] : SPI MOSI
//     ui_in[2] : SPI CS_N (active low)
//     ui_in[3] : mode_sel (0=SPI, 1=parallel byte-in fast path)
//     ui_in[4] : par_strobe (parallel byte-in latch when mode_sel=1)
//     ui_in[7:5] : reserved
//
//     uo_out[0]   : SPI MISO
//     uo_out[1]   : accept (combinational, low-latency)
//     uo_out[2]   : ready
//     uo_out[3]   : error  (stack overflow / underflow / invalid byte)
//     uo_out[7:4] : NFA state[3:0] (silicon-bring-up debug)
//
//     uio[7:0]    : V1 input-only -- parallel byte-in fast path.
//                   Reserved for QSPI in V2.
// ------------------------------------------------------------------

`default_nettype none

module tt_um_grammartile (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);

    // ---------- Pin unpacking --------------------------------------
    wire spi_sck    = ui_in[0];
    wire spi_mosi   = ui_in[1];
    wire spi_cs_n   = ui_in[2];
    wire mode_sel   = ui_in[3];
    wire par_strobe = ui_in[4];

    // ---------- Reset synchronizer ---------------------------------
    reg rst_meta, rst_sync;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rst_meta <= 1'b0;
            rst_sync <= 1'b0;
        end else begin
            rst_meta <= 1'b1;
            rst_sync <= rst_meta;
        end
    end
    wire rst_n_s = rst_sync;

    // ---------- SPI slave ------------------------------------------
    wire        spi_reset_engine;
    wire        spi_advance;
    wire        spi_checkpoint;
    wire        spi_restore;
    wire [7:0]  spi_byte;
    wire        spi_load_strobe;
    wire [63:0] spi_load_nfa;
    wire [63:0] spi_load_stack;
    wire [4:0]  spi_load_sp;
    wire        spi_miso;

    wire        accept_comb;
    wire        error_q;
    wire [7:0]  status_byte = {6'b0, error_q, accept_comb};

    spi_slave u_spi (
        .clk               (clk),
        .rst_n             (rst_n_s),
        .sck               (spi_sck),
        .mosi              (spi_mosi),
        .cs_n              (spi_cs_n),
        .miso              (spi_miso),
        .status_byte       (status_byte),
        .reset_engine      (spi_reset_engine),
        .advance_strobe    (spi_advance),
        .checkpoint_strobe (spi_checkpoint),
        .restore_strobe    (spi_restore),
        .byte_out          (spi_byte),
        .load_state_strobe (spi_load_strobe),
        .load_nfa          (spi_load_nfa),
        .load_stack        (spi_load_stack),
        .load_sp           (spi_load_sp)
    );

    // ---------- Parallel byte-in synchronizer ---------------------
    // Edge-detect par_strobe so a held high doesn't keep advancing.
    reg par_str_q;
    always @(posedge clk or negedge rst_n_s) begin
        if (!rst_n_s) par_str_q <= 1'b0;
        else          par_str_q <= par_strobe;
    end
    wire par_pulse = par_strobe & ~par_str_q;

    // ---------- Mode-sel mux ---------------------------------------
    wire        adv_pulse  = mode_sel ? par_pulse : spi_advance;
    wire [7:0]  byte_in    = mode_sel ? uio_in    : spi_byte;

    // ---------- Char-class encoder --------------------------------
    wire [4:0] cclass;
    char_class u_cc (
        .byte_in (byte_in),
        .cclass  (cclass)
    );

    // ---------- NFA + stack ---------------------------------------
    wire        push_req;
    wire        pop_req;
    wire [3:0]  push_sym;
    wire [3:0]  stack_top;
    wire        stack_empty;
    wire        stack_overflow;
    wire        stack_underflow;
    wire [63:0] nfa_state;
    wire        nfa_invalid;

    nfa_engine u_nfa (
        .clk               (clk),
        .rst_n             (rst_n_s),
        .reset_engine      (spi_reset_engine),
        .advance           (adv_pulse),
        .cclass            (cclass),
        .stack_top         (stack_top),
        .stack_empty       (stack_empty),
        .load_strobe       (spi_load_strobe),
        .load_nfa          (spi_load_nfa),
        .checkpoint_strobe (spi_checkpoint),
        .restore_strobe    (spi_restore),
        .state             (nfa_state),
        .accept_bit        (accept_comb),
        .invalid_byte      (nfa_invalid),
        .push_req          (push_req),
        .pop_req           (pop_req),
        .push_sym          (push_sym)
    );

    pda_stack u_stack (
        .clk               (clk),
        .rst_n             (rst_n_s),
        .reset_engine      (spi_reset_engine),
        .load_strobe       (spi_load_strobe),
        .load_data         (spi_load_stack),
        .load_sp           (spi_load_sp),
        .checkpoint_strobe (spi_checkpoint),
        .restore_strobe    (spi_restore),
        .push              (push_req),
        .pop               (pop_req),
        .data_in           (push_sym),
        .top               (stack_top),
        .empty             (stack_empty),
        .overflow          (stack_overflow),
        .underflow         (stack_underflow)
    );

    // ---------- Sticky error latch --------------------------------
    reg invalid_latch;
    always @(posedge clk or negedge rst_n_s) begin
        if (!rst_n_s)              invalid_latch <= 1'b0;
        else if (spi_reset_engine) invalid_latch <= 1'b0;
        // RESTORE clears invalid_latch because the restored shadow state
        // is presumed to be a known-good earlier state.
        else if (spi_restore)      invalid_latch <= 1'b0;
        else if (nfa_invalid)      invalid_latch <= 1'b1;
    end
    assign error_q = invalid_latch | stack_overflow | stack_underflow;

    // ---------- Output drivers ------------------------------------
    assign uo_out[0]   = spi_miso;
    assign uo_out[1]   = accept_comb;
    assign uo_out[2]   = ~adv_pulse;
    assign uo_out[3]   = error_q;
    assign uo_out[7:4] = nfa_state[3:0];

    // V1: uio is input-only.
    assign uio_oe  = 8'h00;
    assign uio_out = 8'h00;

    // Drain unused inputs and the upper NFA-state bits (debug output uses
    // only nfa_state[3:0]; the remaining bits are visible internally to the
    // engine). Tying them into a single wire keeps verilator lint clean.
    wire _unused = ena | (|ui_in[7:5]) | (|nfa_state[63:4]);

endmodule
