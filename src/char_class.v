// SPDX-License-Identifier: Apache-2.0
//
// char_class.v
// ------------------------------------------------------------------
// 256 -> 5-bit character-class encoder.
//
// V1 baked classification table (full JSON, including literals):
//
//   0  WS         0x09 0x0A 0x0D 0x20
//   1  LBRACE     {
//   2  RBRACE     }
//   3  LBRACK     [
//   4  RBRACK     ]
//   5  COMMA      ,
//   6  COLON      :
//   7  QUOTE      "
//   8  BSLASH     \
//   9  MINUS      -
//  10  PLUS       +
//  11  DIGIT0     0
//  12  DIG19      1..9
//  13  DOT        .
//  14  EE_LO      e   (lowercase only — used by literal terminators)
//  15  T          t
//  16  R          r
//  17  U          u
//  18  F          f   (lowercase)
//  19  A          a
//  20  L          l
//  21  S          s
//  22  N          n
//  23  B          b   (lowercase)
//  24  SLASH      /
//  25  HEX_LO_CD  c d (lowercase hex letters not already classified)
//  26  HEX_UP_AF  A B C D F (uppercase hex letters minus E)
//  27  EE_UP      E   (uppercase only — accepted by number exponent, NOT by literals)
//  28  STR_BODY   any other byte (control bytes, '@', etc.)
//
// 29 classes used. Encoded in 5 bits. Synthesizes to a small priority/case tree.
// ------------------------------------------------------------------

`default_nettype none

module char_class (
    input  wire [7:0] byte_in,
    output reg  [4:0] cclass
);

    always @* begin
        case (byte_in)
            // whitespace
            8'h09, 8'h0A, 8'h0D, 8'h20:                       cclass = 5'd0;
            // structural punctuation
            8'h7B:                                            cclass = 5'd1;  // {
            8'h7D:                                            cclass = 5'd2;  // }
            8'h5B:                                            cclass = 5'd3;  // [
            8'h5D:                                            cclass = 5'd4;  // ]
            8'h2C:                                            cclass = 5'd5;  // ,
            8'h3A:                                            cclass = 5'd6;  // :
            8'h22:                                            cclass = 5'd7;  // "
            8'h5C:                                            cclass = 5'd8;  // backslash
            // number lexical pieces
            8'h2D:                                            cclass = 5'd9;  // -
            8'h2B:                                            cclass = 5'd10; // +
            8'h30:                                            cclass = 5'd11; // 0
            8'h31, 8'h32, 8'h33, 8'h34,
            8'h35, 8'h36, 8'h37, 8'h38, 8'h39:                cclass = 5'd12; // 1-9
            8'h2E:                                            cclass = 5'd13; // .
            // case-strict letters: literals only use lowercase
            8'h65:                                            cclass = 5'd14; // e (lowercase only)
            8'h74:                                            cclass = 5'd15; // t
            8'h72:                                            cclass = 5'd16; // r
            8'h75:                                            cclass = 5'd17; // u
            8'h66:                                            cclass = 5'd18; // f
            8'h61:                                            cclass = 5'd19; // a
            8'h6C:                                            cclass = 5'd20; // l
            8'h73:                                            cclass = 5'd21; // s
            8'h6E:                                            cclass = 5'd22; // n
            8'h62:                                            cclass = 5'd23; // b
            8'h2F:                                            cclass = 5'd24; // /
            // hex letters not already covered above
            8'h63, 8'h64:                                     cclass = 5'd25; // c, d
            8'h41, 8'h42, 8'h43, 8'h44, 8'h46:                cclass = 5'd26; // A B C D F (no E)
            8'h45:                                            cclass = 5'd27; // E (uppercase)
            // everything else: only legal inside string content; rejected outside.
            default:                                          cclass = 5'd28;
        endcase
    end

endmodule
