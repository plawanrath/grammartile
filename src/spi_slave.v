// SPDX-License-Identifier: Apache-2.0
//
// spi_slave.v
// ------------------------------------------------------------------
// SPI mode-3 slave (CPOL=1, CPHA=1), MSB-first, byte-oriented.
//
//   - SCK / MOSI / CS_N are synchronized into clk domain via 3-FF
//     metastability filters, then edge-detected.
//   - MISO is driven on the falling edge of SCK; MOSI is sampled on
//     the rising edge.
//   - Each transaction begins on cs_fall and ends on cs_rise.
//
// Command set (V1):
//
//   Opcode  Name           Total bytes  Master sends           Slave drives MISO
//   ------  -------------  -----------  ---------------------  -------------------
//   0x00    RESET          1            opcode                 0
//   0x01    LOAD_STATE     18           opcode + 17 payload    0
//   0x02    ADVANCE        2            opcode + 1 input byte  0
//   0x03    QUERY_ACCEPT   2            opcode + 1 dummy       status_byte during byte 1
//   0x04    CHECKPOINT     1            opcode                 0
//   0x05    RESTORE        1            opcode                 0
//
// LOAD_STATE payload (17 bytes, MSB-first):
//
//   byte 0..7   : NFA state vector [63:0]   (byte 0 = NFA[63:56])
//   byte 8      : {3'b0, sp[4:0]}            stack pointer 0..16
//   byte 9..16  : stack[63:0]                16 entries × 4 bits;
//                                             entry 15 in MSBs of byte 9,
//                                             entry 0  in LSBs of byte 16.
// ------------------------------------------------------------------

`default_nettype none

module spi_slave (
    input  wire        clk,
    input  wire        rst_n,

    // SPI pads (not yet synchronized)
    input  wire        sck,
    input  wire        mosi,
    input  wire        cs_n,
    output reg         miso,

    // status visibility for QUERY_ACCEPT
    input  wire [7:0]  status_byte,

    // strobes / data to engine (one-cycle pulses)
    output reg         reset_engine,
    output reg         advance_strobe,
    output reg         checkpoint_strobe,
    output reg         restore_strobe,
    output reg [7:0]   byte_out,

    // bulk-load to engine
    output reg         load_state_strobe,
    output reg [63:0]  load_nfa,
    output reg [63:0]  load_stack,
    output reg [4:0]   load_sp
);

    // ---------- Synchronizers --------------------------------------
    reg s0, s1, s2; // SCK
    reg c0, c1, c2; // CS_N
    reg m0, m1;     // MOSI

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            s0 <= 1'b1; s1 <= 1'b1; s2 <= 1'b1;
            c0 <= 1'b1; c1 <= 1'b1; c2 <= 1'b1;
            m0 <= 1'b0; m1 <= 1'b0;
        end else begin
            s0 <= sck;  s1 <= s0; s2 <= s1;
            c0 <= cs_n; c1 <= c0; c2 <= c1;
            m0 <= mosi; m1 <= m0;
        end
    end

    wire sck_rise = s1 & ~s2;
    wire sck_fall = ~s1 & s2;
    wire cs_fall  = ~c1 & c2;
    wire cs_rise  =  c1 & ~c2;
    wire active   = ~c1;
    wire mosi_v   = m1;

    // ---------- FSM -------------------------------------------------
    localparam ST_IDLE = 2'd0;
    localparam ST_CMD  = 2'd1;
    localparam ST_PL   = 2'd2;
    localparam ST_RPL  = 2'd3;

    reg [1:0] st;
    reg [2:0] bit_idx;     // MOSI bit index, 7 -> 0
    reg [2:0] out_idx;     // MISO bit index, 7 -> 0
    reg [7:0] shreg_in;
    reg [7:0] shreg_out;
    reg       byte_done;
    reg [7:0] opcode;
    reg [4:0] payload_idx; // 0..16 for LOAD_STATE

    localparam OP_RESET      = 8'h00;
    localparam OP_LOAD       = 8'h01;
    localparam OP_ADV        = 8'h02;
    localparam OP_QUERY      = 8'h03;
    localparam OP_CHECKPOINT = 8'h04;
    localparam OP_RESTORE    = 8'h05;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st                <= ST_IDLE;
            bit_idx           <= 3'd7;
            out_idx           <= 3'd7;
            shreg_in          <= 8'h00;
            shreg_out         <= 8'h00;
            byte_done         <= 1'b0;
            opcode            <= 8'h00;
            payload_idx       <= 5'd0;
            miso              <= 1'b0;
            reset_engine      <= 1'b0;
            advance_strobe    <= 1'b0;
            checkpoint_strobe <= 1'b0;
            restore_strobe    <= 1'b0;
            byte_out          <= 8'h00;
            load_state_strobe <= 1'b0;
            load_nfa          <= 64'h0;
            load_stack        <= 64'h0;
            load_sp           <= 5'h0;
        end else begin
            // default-deassert all one-cycle pulses
            reset_engine      <= 1'b0;
            advance_strobe    <= 1'b0;
            checkpoint_strobe <= 1'b0;
            restore_strobe    <= 1'b0;
            load_state_strobe <= 1'b0;
            byte_done         <= 1'b0;

            if (cs_fall) begin
                st          <= ST_CMD;
                bit_idx     <= 3'd7;
                out_idx     <= 3'd7;
                shreg_in    <= 8'h00;
                shreg_out   <= 8'h00;
                miso        <= 1'b0;
                payload_idx <= 5'd0;
            end else if (cs_rise) begin
                st   <= ST_IDLE;
                miso <= 1'b0;
            end else if (active) begin
                if (sck_rise) begin
                    shreg_in[bit_idx] <= mosi_v;
                    if (bit_idx == 3'd0) begin
                        bit_idx   <= 3'd7;
                        byte_done <= 1'b1;
                    end else begin
                        bit_idx <= bit_idx - 3'd1;
                    end
                end
                if (sck_fall) begin
                    miso    <= shreg_out[out_idx];
                    out_idx <= (out_idx == 3'd0) ? 3'd7 : (out_idx - 3'd1);
                end
            end

            if (byte_done) begin
                case (st)
                    ST_CMD: begin
                        opcode      <= shreg_in;
                        payload_idx <= 5'd0;
                        case (shreg_in)
                            OP_RESET: begin
                                reset_engine <= 1'b1;
                                st           <= ST_IDLE;
                            end
                            OP_ADV:   st <= ST_PL;
                            OP_LOAD:  st <= ST_PL;
                            OP_QUERY: begin
                                shreg_out <= status_byte;
                                st        <= ST_RPL;
                            end
                            OP_CHECKPOINT: begin
                                checkpoint_strobe <= 1'b1;
                                st                <= ST_IDLE;
                            end
                            OP_RESTORE: begin
                                restore_strobe <= 1'b1;
                                st             <= ST_IDLE;
                            end
                            default: st <= ST_IDLE;
                        endcase
                    end

                    ST_PL: begin
                        case (opcode)
                            OP_ADV: begin
                                byte_out       <= shreg_in;
                                advance_strobe <= 1'b1;
                                st             <= ST_IDLE;
                            end
                            OP_LOAD: begin
                                case (payload_idx)
                                    5'd0:  load_nfa[63:56]   <= shreg_in;
                                    5'd1:  load_nfa[55:48]   <= shreg_in;
                                    5'd2:  load_nfa[47:40]   <= shreg_in;
                                    5'd3:  load_nfa[39:32]   <= shreg_in;
                                    5'd4:  load_nfa[31:24]   <= shreg_in;
                                    5'd5:  load_nfa[23:16]   <= shreg_in;
                                    5'd6:  load_nfa[15:8]    <= shreg_in;
                                    5'd7:  load_nfa[7:0]     <= shreg_in;
                                    5'd8:  load_sp           <= shreg_in[4:0];
                                    5'd9:  load_stack[63:56] <= shreg_in;
                                    5'd10: load_stack[55:48] <= shreg_in;
                                    5'd11: load_stack[47:40] <= shreg_in;
                                    5'd12: load_stack[39:32] <= shreg_in;
                                    5'd13: load_stack[31:24] <= shreg_in;
                                    5'd14: load_stack[23:16] <= shreg_in;
                                    5'd15: load_stack[15:8]  <= shreg_in;
                                    5'd16: load_stack[7:0]   <= shreg_in;
                                    default: ;
                                endcase
                                if (payload_idx == 5'd16) begin
                                    load_state_strobe <= 1'b1;
                                    st                <= ST_IDLE;
                                end
                                payload_idx <= payload_idx + 5'd1;
                            end
                            default: st <= ST_IDLE;
                        endcase
                    end

                    ST_RPL: begin
                        st <= ST_IDLE;
                    end

                    default: ;
                endcase
            end
        end
    end

endmodule
