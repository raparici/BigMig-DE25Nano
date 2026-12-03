//============================================================================
//  Copyright 2026 Ruben Aparicio (@raparici)
//
//  This program is free software: you can redistribute it and/or modify it under the terms of
//  the GNU General Public License as published by the Free Software Foundation, either version 3
//  of the License, or (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
//  without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
//  See the GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along with this program.
//  If not, see <https://www.gnu.org/licenses/>.
//============================================================================

// Copyright 2026 Ruben Aparicio
//
// This file is part of BigMig
//
// BigMig is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 3 of the License, or
// (at your option) any later version.
//
// BigMig is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

// ColorDither: 4x4 ordered dithering of one RGBA8888 fragment colour at the colour
// write-out, with the SST-1 (Voodoo Graphics) arithmetic:
//   5-bit channel: ((v << 1) - (v >> 4) + (v >> 7) + m) >> 4
//   6-bit channel: ((v << 2) - (v >> 4) + (v >> 6) + m) >> 4
// with m = the 4x4 Bayer threshold { 0, 8, 2,10 / 12, 4,14, 6 / 3,11, 1, 9 / 15, 7,13, 5 } at
// (y & 3, x & 3). The scale maps 0 -> 0 and 255 -> 31 (63) for every threshold, so black and white
// never dither. Reference: zSST fbi/sst1_pixel_pipeline.sv (dither_rb, dither_green, the matrix),
// Apache-2.0; the same formulas as MAME/86Box's Voodoo tables.
// Each dithered channel leaves its result in its top WIDTH bits and zeros below, so RasterIX's
// framebuffer Reduce() (a truncation to the stored width) keeps exactly the dithered value when the
// stored width equals WIDTH, and the stream-out's 565 truncation keeps it when the stored width is
// larger. A width of 0 or 8 leaves the channel untouched (no dither for that channel); alpha is never
// touched. With enable = 0 the colour passes unchanged (stock truncation downstream).
`default_nettype none
module ColorDither #(
    parameter R_WIDTH = 5,
    parameter G_WIDTH = 6,
    parameter B_WIDTH = 5
) (
    input  wire             enable,
    input  wire [1 : 0]     x,          // screen x & 3
    input  wire [1 : 0]     y,          // screen y & 3
    input  wire [31 : 0]    colorIn,    // R [31:24], G [23:16], B [15:8], A [7:0] (COLOR_*_POS)
    output wire [31 : 0]    colorOut
);
    function [3 : 0] threshold;
        input [1 : 0] ty;
        input [1 : 0] tx;
        begin
            case ({ ty, tx })
                4'h0: threshold = 4'd0;   4'h1: threshold = 4'd8;   4'h2: threshold = 4'd2;   4'h3: threshold = 4'd10;
                4'h4: threshold = 4'd12;  4'h5: threshold = 4'd4;   4'h6: threshold = 4'd14;  4'h7: threshold = 4'd6;
                4'h8: threshold = 4'd3;   4'h9: threshold = 4'd11;  4'ha: threshold = 4'd1;   4'hb: threshold = 4'd9;
                4'hc: threshold = 4'd15;  4'hd: threshold = 4'd7;   4'he: threshold = 4'd13;  default: threshold = 4'd5;
            endcase
        end
    endfunction

    function [7 : 0] ditherChannel;
        input [7 : 0] v;
        input [3 : 0] m;
        input integer width;
        reg   [10 : 0] s;
        begin
            if (width == 5)
            begin
                s = ({ 3'b000, v } << 1) - { 7'd0, v[7 : 4] } + { 10'd0, v[7] } + { 7'd0, m };
                ditherChannel = { s[8 : 4], 3'b000 };
            end
            else if (width == 6)
            begin
                s = ({ 3'b000, v } << 2) - { 7'd0, v[7 : 4] } + { 9'd0, v[7 : 6] } + { 7'd0, m };
                ditherChannel = { s[9 : 4], 2'b00 };
            end
            else
            begin
                ditherChannel = v;
            end
        end
    endfunction

    wire [3 : 0] m = threshold(y, x);
    assign colorOut = enable ? { ditherChannel(colorIn[31 : 24], m, R_WIDTH),
                                 ditherChannel(colorIn[23 : 16], m, G_WIDTH),
                                 ditherChannel(colorIn[15 :  8], m, B_WIDTH),
                                 colorIn[7 : 0] }
                             : colorIn;
endmodule
`default_nettype wire
