// SPDX-License-Identifier: Apache-2.0
//
// pda_stack.v
// ------------------------------------------------------------------
// 16-deep x 4-bit pushdown stack with a checkpoint shadow.
//
//   - One push or one pop per cycle (push && pop is treated as no-op).
//   - Sticky overflow / underflow flags; clear on reset_engine or rst_n.
//   - CHECKPOINT copies (stack, sp) -> shadow in one cycle.
//   - RESTORE  copies shadow -> (stack, sp) in one cycle.
//   - LOAD_STATE writes (stack, sp) directly from the host bus.
//
// The whole stack is one flat 64-bit register so the synthesizer can
// pick whatever encoding it likes.
//
// Bit layout: stack[63:60]=entry15, [59:56]=entry14, ..., [3:0]=entry0.
// sp == 0 means empty; sp == 16 means full. top is stack[sp-1].
// ------------------------------------------------------------------

`default_nettype none

module pda_stack (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        reset_engine,

    // Bulk load (from SPI LOAD_STATE)
    input  wire        load_strobe,
    input  wire [63:0] load_data,
    input  wire [4:0]  load_sp,

    // Checkpoint / restore
    input  wire        checkpoint_strobe,
    input  wire        restore_strobe,

    // Per-cycle stack ops
    input  wire        push,
    input  wire        pop,
    input  wire [3:0]  data_in,

    output wire [3:0]  top,
    output wire        empty,
    output reg         overflow,
    output reg         underflow
);

    reg [63:0] stack;
    reg [4:0]  sp;       // 0..16

    // Shadow registers used by CHECKPOINT / RESTORE.
    reg [63:0] stack_shadow;
    reg [4:0]  sp_shadow;

    assign empty = (sp == 5'd0);

    // Combinational read of top-of-stack (mux on sp).
    reg [3:0] top_q;
    always @* begin
        case (sp)
            5'd0:  top_q = 4'h0;
            5'd1:  top_q = stack[3:0];
            5'd2:  top_q = stack[7:4];
            5'd3:  top_q = stack[11:8];
            5'd4:  top_q = stack[15:12];
            5'd5:  top_q = stack[19:16];
            5'd6:  top_q = stack[23:20];
            5'd7:  top_q = stack[27:24];
            5'd8:  top_q = stack[31:28];
            5'd9:  top_q = stack[35:32];
            5'd10: top_q = stack[39:36];
            5'd11: top_q = stack[43:40];
            5'd12: top_q = stack[47:44];
            5'd13: top_q = stack[51:48];
            5'd14: top_q = stack[55:52];
            5'd15: top_q = stack[59:56];
            default: top_q = stack[63:60]; // sp == 16
        endcase
    end
    assign top = top_q;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            stack        <= 64'b0;
            sp           <= 5'd0;
            stack_shadow <= 64'b0;
            sp_shadow    <= 5'd0;
            overflow     <= 1'b0;
            underflow    <= 1'b0;
        end else if (reset_engine) begin
            stack        <= 64'b0;
            sp           <= 5'd0;
            stack_shadow <= 64'b0;
            sp_shadow    <= 5'd0;
            overflow     <= 1'b0;
            underflow    <= 1'b0;
        end else begin
            // Active register update — priority: restore > load > push/pop.
            if (restore_strobe) begin
                stack <= stack_shadow;
                sp    <= sp_shadow;
                // Restoring also clears overflow/underflow because the restored
                // state is presumed valid.
                overflow  <= 1'b0;
                underflow <= 1'b0;
            end else if (load_strobe) begin
                stack <= load_data;
                sp    <= (load_sp <= 5'd16) ? load_sp : 5'd16;
                overflow  <= 1'b0;
                underflow <= 1'b0;
            end else if (push && !pop) begin
                if (sp == 5'd16) begin
                    overflow <= 1'b1;
                end else begin
                    case (sp)
                        5'd0:  stack[3:0]   <= data_in;
                        5'd1:  stack[7:4]   <= data_in;
                        5'd2:  stack[11:8]  <= data_in;
                        5'd3:  stack[15:12] <= data_in;
                        5'd4:  stack[19:16] <= data_in;
                        5'd5:  stack[23:20] <= data_in;
                        5'd6:  stack[27:24] <= data_in;
                        5'd7:  stack[31:28] <= data_in;
                        5'd8:  stack[35:32] <= data_in;
                        5'd9:  stack[39:36] <= data_in;
                        5'd10: stack[43:40] <= data_in;
                        5'd11: stack[47:44] <= data_in;
                        5'd12: stack[51:48] <= data_in;
                        5'd13: stack[55:52] <= data_in;
                        5'd14: stack[59:56] <= data_in;
                        5'd15: stack[63:60] <= data_in;
                        default: ;
                    endcase
                    sp <= sp + 5'd1;
                end
            end else if (pop && !push) begin
                if (sp == 5'd0) begin
                    underflow <= 1'b1;
                end else begin
                    sp <= sp - 5'd1;
                end
            end

            // Shadow update — independent of active register update so a
            // CHECKPOINT in the same cycle as an ADVANCE captures the *old*
            // (pre-advance) state.
            if (checkpoint_strobe) begin
                stack_shadow <= stack;
                sp_shadow    <= sp;
            end
        end
    end

endmodule
