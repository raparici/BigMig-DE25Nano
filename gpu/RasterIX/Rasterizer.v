// RasterIX
// https://github.com/ToNi3141/RasterIX
// Copyright (c) 2023 ToNi3141

// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.

// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.

// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

// Modified by Ruben Aparicio (@raparici), 2026, for BigMig on the DE25-Nano: the walk look-ahead and steps, the line merge.

// Rasterizes a triangle by using increments and an edge walking algorithm.
// The edge walker searches for the left edge. When it is found, the position of the left edge is stored (push).
// Then the edge walker walks to the right edge.
// When the right edge is found, the increments are reset (pop) to the start of the edge.
// Then the y increment is applied.
// Then the left edge is searched again.
// When it starts from the beginning again, the edge walker searches for the right edge and so on...
// Note: Normally we can assume that after the y increment, we are inside or left of the triangle.
//      When inside: We walk to the left till the left edge is found
//      When outside: We walk to the right till the left edge is found
// But sometimes: We are after a y increment on the right side of the triangle. Therefore, when no edge is found when walking,
// the edge walker tries the other direction from the stored position, just to make sure we find
// the triangle. If still no triangle is found, a additional y increment is applied.

// The output is a stream of pixels and commands.
// m_rr_tlast: Is true when the algorithm terminates.
// m_rr_tready: Stalls the rasterizer when it is false.
// m_rr_tvalid: Is true when the algorithm runs and streams data. True does not mean, that it is inside a triangle, true 
//      only means that the rasterizer streams meaningful data.
// m_rr_tpixel: It is only true, when the edge walker is inside a triangle and false outside except for the last pixel.
//      The last pixel can be outside of the bounding box and is used, together with m_rr_tkeep to flush the pipeline.
// m_rr_tkeep: Marks a hidden pixel. When m_rr_tkeep and m_rr_tpixel are true, a pixel must be drawn. If m_rr_tkeep is false,
//      then the pixel must not be written to the framebuffer. It is used to flush the pipeline.
// m_rr_tbbx: x position in the bounding box.
// m_rr_tbby: y position in the bounding box.
// m_rr_tspx: x position on the screen.
// m_rr_tspy: y position on the screen.
// m_rr_tindex: Pixel address in the framebuffer.
// m_rr_tcmd: Command to an incremental interpolator. When calculating the attributes (color, tex coords, ...) via increments,
//      then this cmd can be used. It informs the interpolator to do a x inc/dec or a y inc. It needs to be synchronous
//      with the rasterizer.
//      Typically when m_rr_tpixel and m_rr_tvalid is true, a pixel can be drawn. It is expected that the the current attributes
//      can be used. The attributes of the current m_rr_tcmd a needed for the attributes in the next cycle. So a single cycle
//      interpolator can run in parallel to the perspective correction.
// BigMig: the walker's two fragment-less searches take steps of 1 or 8 pixels, decided from REGISTERED look-ahead
// sums (W at x+7 / x-7) so that no adder precedes a decision (timing); the step travels in the command's [7:6].
`define BM_WALK_STEPCMD
module Rasterizer
#(
    `include "RasterizerCommands.vh"

    // The maximum size of the screen in power of two
    parameter X_BIT_WIDTH = 11,
    parameter Y_BIT_WIDTH = 11,

    parameter INDEX_WIDTH = 14,

    parameter LINE_MODE = 0,

    parameter ATTRIBUTE_SIZE = 32,

    parameter KEEP_WIDTH = 1
)
(
    input wire                              clk,
    input wire                              reset,
    
    // Rasterizer Control
    output reg                              rasterizerRunning,
    input  wire                             startRendering,

    // Rasterizer config
    input  wire [Y_BIT_WIDTH - 1 : 0]       yOffset,
    input  wire [X_BIT_WIDTH - 1 : 0]       xResolution,
    input  wire [Y_BIT_WIDTH - 1 : 0]       yResolution,

    // Triangle Attributes
    input  wire [ATTRIBUTE_SIZE - 1 : 0]    bbStart,
    input  wire [ATTRIBUTE_SIZE - 1 : 0]    bbEnd,
    input  wire [ATTRIBUTE_SIZE - 1 : 0]    w0,
    input  wire [ATTRIBUTE_SIZE - 1 : 0]    w1,
    input  wire [ATTRIBUTE_SIZE - 1 : 0]    w2,
    input  wire [ATTRIBUTE_SIZE - 1 : 0]    w0IncX,
    input  wire [ATTRIBUTE_SIZE - 1 : 0]    w1IncX,
    input  wire [ATTRIBUTE_SIZE - 1 : 0]    w2IncX,
    input  wire [ATTRIBUTE_SIZE - 1 : 0]    w0IncY,
    input  wire [ATTRIBUTE_SIZE - 1 : 0]    w1IncY,
    input  wire [ATTRIBUTE_SIZE - 1 : 0]    w2IncY,

    // Fragment Stream
    output reg                              m_rr_tvalid,
    input  wire                             m_rr_tready,
    output reg                              m_rr_tlast,
    output reg                              m_rr_tpixel,
    output reg  [X_BIT_WIDTH - 1 : 0]       m_rr_tbbx,
    output reg  [Y_BIT_WIDTH - 1 : 0]       m_rr_tbby,
    output reg  [X_BIT_WIDTH - 1 : 0]       m_rr_tspx,
    output reg  [Y_BIT_WIDTH - 1 : 0]       m_rr_tspy,
    output reg  [INDEX_WIDTH - 1 : 0]       m_rr_tindex,
    output reg  [KEEP_WIDTH - 1 : 0]        m_rr_tkeep,
    output reg  [RR_CMD_SIZE - 1 : 0]       m_rr_tcmd
);
    localparam BB_X_POS = 0;
    localparam BB_Y_POS = 16;

    // Rasterizer main state machine
    localparam RASTERIZER_WAITFORCOMMAND = 0;
    localparam RASTERIZER_INIT = 1;
    localparam RASTERIZER_TEST = 2;

    // Rasterizer edge walker state machine
    localparam RASTERIZER_EDGEWALKER_SEARCH_LEFT_EDGE = 0;
    localparam RASTERIZER_EDGEWALKER_WALK_OUT = 1;
    localparam RASTERIZER_EDGEWALKER_WALK = 2;
    localparam RASTERIZER_EDGEWALKER_YINC = 3;
    localparam RASTERIZER_EDGEWALKER_INIT = 4;
    localparam RASTERIZER_EDGEWALKER_SEARCH_RIGHT_EDGE = 5;

    // Rasterizer variables
    reg  [ 5 : 0]                   rasterizerState;
    reg  [Y_BIT_WIDTH - 1 : 0]      y;
    reg  [Y_BIT_WIDTH - 1 : 0]      yScreen;
    reg  [Y_BIT_WIDTH - 1 : 0]      yScreenEnd;
    reg  [Y_BIT_WIDTH - 1 : 0]      lineBBStart;
    reg  [X_BIT_WIDTH - 1 : 0]      x;
    reg  [X_BIT_WIDTH - 1 : 0]      xStack;
    reg  [ATTRIBUTE_SIZE - 1 : 0]   regW0;
    reg  [ATTRIBUTE_SIZE - 1 : 0]   regW1;
    reg  [ATTRIBUTE_SIZE - 1 : 0]   regW2;
    reg  [ATTRIBUTE_SIZE - 1 : 0]   regW0Stack;
    reg  [ATTRIBUTE_SIZE - 1 : 0]   regW1Stack;
    reg  [ATTRIBUTE_SIZE - 1 : 0]   regW2Stack;

    // This fixes overlapping edges when drawing triangles which share the same edge.
    // This is only relevant for transparent triangles. It does not appear as a line,
    // instead only a few pixels along the edge might be drawn twice.
    reg                             edge0Inclusive;
    reg                             edge1Inclusive;
    reg                             edge2Inclusive;

    wire edge0Inside = !regW0[31] && ((regW0 != 0) || edge0Inclusive);
    wire edge1Inside = !regW1[31] && ((regW1 != 0) || edge1Inclusive);
    wire edge2Inside = !regW2[31] && ((regW2 != 0) || edge2Inclusive);
    wire isInTriangle = edge0Inside && edge1Inside && edge2Inside;
    wire isInTriangleAndInBounds = isInTriangle && (x < bbEnd[BB_X_POS +: X_BIT_WIDTH]) && (x >= bbStart[BB_X_POS +: X_BIT_WIDTH]);

    // BigMig: walk look-ahead. The edge functions one pixel to the left (regWnM) and one to the right (regWnP) of x are
    // kept beside regWn (and stacked with it), so the walker knows, at x, whether x-1 and x+1 are inside. Two beats a
    // line go away without changing a single fragment:
    //  (A) WALK_OUT: at an inside x whose left neighbour is outside, x IS the line's first fragment -- emit it
    //      (PUSH | X_INC, the SEARCH_LEFT_EDGE hit) instead of stepping out (X_DEC) and back in (X_INC);
    //  (B) WALK: at an inside x whose right neighbour is outside, emit x's fragment WITH the merged line change
    //      (POP | Y_INC) instead of a separate fragment-less exit beat.
    // The same fragments in the same order, every attribute bit-identical (the beats removed carried no fragment). The
    // integer edge sums are exact (wrap-around arithmetic: W +/- inc kept here is the same value the walker would reach
    // by stepping).
    reg  [ATTRIBUTE_SIZE - 1 : 0]   regW0M, regW1M, regW2M;         // W at x - 1
    reg  [ATTRIBUTE_SIZE - 1 : 0]   regW0P, regW1P, regW2P;         // W at x + 1
    reg  [ATTRIBUTE_SIZE - 1 : 0]   regW0MStack, regW1MStack, regW2MStack;
    reg  [ATTRIBUTE_SIZE - 1 : 0]   regW0PStack, regW1PStack, regW2PStack;
    wire laInM = !regW0M[31] && ((regW0M != 0) || edge0Inclusive)
              && !regW1M[31] && ((regW1M != 0) || edge1Inclusive)
              && !regW2M[31] && ((regW2M != 0) || edge2Inclusive);
    wire laInP = !regW0P[31] && ((regW0P != 0) || edge0Inclusive)
              && !regW1P[31] && ((regW1P != 0) || edge1Inclusive)
              && !regW2P[31] && ((regW2P != 0) || edge2Inclusive);
    wire [X_BIT_WIDTH : 0] laXM1 = { 1'b0, x } - 1'b1;
    wire [X_BIT_WIDTH : 0] laXP1 = { 1'b0, x } + 1'b1;
    // x - 1 / x + 1 inside the triangle AND the bounding box (isInTriangleAndInBounds at that pixel)
    wire laLeftIn  = laInM && (x > bbStart[BB_X_POS +: X_BIT_WIDTH]) && (laXM1 < { 1'b0, bbEnd[BB_X_POS +: X_BIT_WIDTH] });
    wire laRightIn = laInP && (laXP1 < { 1'b0, bbEnd[BB_X_POS +: X_BIT_WIDTH] }) && (laXP1 >= { 1'b0, bbStart[BB_X_POS +: X_BIT_WIDTH] });
    // BigMig: steps of 8 (needs the look-ahead above). A fragment-less search moves 8 pixels in one beat when that
    // skips no fragment:
    //  SEARCH_LEFT_EDGE (outside, moving right): x+1 .. x+7 are outside when an edge whose sum does not fall along
    //      x (incX >= 0) is already outside at x+7 (monotone); and x+8 <= bbEnd, so the walker still meets bbEnd.
    //  SEARCH_RIGHT_EDGE (outside, moving left): the mirror image, with an edge whose sum does not rise (incX <= 0)
    //      outside at x-7, and x-8 >= bbStart.
    // WALK_OUT steps one pixel. The command carries the step as a shift in cmd[7:6] (0 or 3); the interpolators add
    // the shifted increment (the same sum).
    reg  [ATTRIBUTE_SIZE - 1 : 0]   wsI3_0, wsI3_1, wsI3_2;        // 3 * incX, set at INIT (constant per triangle)
    reg  [ATTRIBUTE_SIZE - 1 : 0]   wsI7_0, wsI7_1, wsI7_2;        // 7 * incX
    function wsOut(input [ATTRIBUTE_SIZE - 1 : 0] v, input incl);
        wsOut = v[ATTRIBUTE_SIZE - 1] || ((v == 0) && !incl);
    endfunction
    wire wsRise0 = !w0IncX[ATTRIBUTE_SIZE - 1];
    wire wsRise1 = !w1IncX[ATTRIBUTE_SIZE - 1];
    wire wsRise2 = !w2IncX[ATTRIBUTE_SIZE - 1];
    wire [X_BIT_WIDTH + 1 : 0] wsBbEnd = { 2'b0, bbEnd[BB_X_POS +: X_BIT_WIDTH] };
    wire [X_BIT_WIDTH + 1 : 0] wsBbStart = { 2'b0, bbStart[BB_X_POS +: X_BIT_WIDTH] };
    wire [X_BIT_WIDTH + 1 : 0] wsX = { 2'b0, x };
    wire wsR8 = (wsX + 8 <= wsBbEnd) && ((wsRise0 && wsOut(regW0 + wsI7_0, edge0Inclusive))
                                      || (wsRise1 && wsOut(regW1 + wsI7_1, edge1Inclusive))
                                      || (wsRise2 && wsOut(regW2 + wsI7_2, edge2Inclusive)));
    wire wsR4 = (wsX + 4 <= wsBbEnd) && ((wsRise0 && wsOut(regW0 + wsI3_0, edge0Inclusive))
                                      || (wsRise1 && wsOut(regW1 + wsI3_1, edge1Inclusive))
                                      || (wsRise2 && wsOut(regW2 + wsI3_2, edge2Inclusive)));
    wire wsR2 = (wsX + 2 <= wsBbEnd) && ((wsRise0 && wsOut(regW0P, edge0Inclusive))
                                      || (wsRise1 && wsOut(regW1P, edge1Inclusive))
                                      || (wsRise2 && wsOut(regW2P, edge2Inclusive)));
    wire [ATTRIBUTE_SIZE - 1 : 0] wsL8_0 = regW0 - ($signed(w0IncX) <<< 3), wsL8_1 = regW1 - ($signed(w1IncX) <<< 3), wsL8_2 = regW2 - ($signed(w2IncX) <<< 3);
    wire [ATTRIBUTE_SIZE - 1 : 0] wsL4_0 = regW0 - ($signed(w0IncX) <<< 2), wsL4_1 = regW1 - ($signed(w1IncX) <<< 2), wsL4_2 = regW2 - ($signed(w2IncX) <<< 2);
    wire [ATTRIBUTE_SIZE - 1 : 0] wsL2_0 = regW0 - ($signed(w0IncX) <<< 1), wsL2_1 = regW1 - ($signed(w1IncX) <<< 1), wsL2_2 = regW2 - ($signed(w2IncX) <<< 1);
    wire wsL8 = (wsX >= wsBbStart + 8) && !wsOut(wsL8_0, edge0Inclusive) && !wsOut(wsL8_1, edge1Inclusive) && !wsOut(wsL8_2, edge2Inclusive);
    wire wsL4 = (wsX >= wsBbStart + 4) && !wsOut(wsL4_0, edge0Inclusive) && !wsOut(wsL4_1, edge1Inclusive) && !wsOut(wsL4_2, edge2Inclusive);
    wire wsL2 = (wsX >= wsBbStart + 2) && !wsOut(wsL2_0, edge0Inclusive) && !wsOut(wsL2_1, edge1Inclusive) && !wsOut(wsL2_2, edge2Inclusive);
    // (D) moving LEFT through outside pixels (SEARCH_RIGHT_EDGE): x-1 .. x-k+1 are outside when an edge whose sum
    // does not rise along x (incX <= 0) is outside at x-k+1; and x-k >= bbStart
    wire wsFall0 = w0IncX[ATTRIBUTE_SIZE - 1] || (w0IncX == 0);
    wire wsFall1 = w1IncX[ATTRIBUTE_SIZE - 1] || (w1IncX == 0);
    wire wsFall2 = w2IncX[ATTRIBUTE_SIZE - 1] || (w2IncX == 0);
    wire wsS8 = (wsX >= wsBbStart + 8) && ((wsFall0 && wsOut(regW0 - wsI7_0, edge0Inclusive))
                                        || (wsFall1 && wsOut(regW1 - wsI7_1, edge1Inclusive))
                                        || (wsFall2 && wsOut(regW2 - wsI7_2, edge2Inclusive)));
    wire wsS4 = (wsX >= wsBbStart + 4) && ((wsFall0 && wsOut(regW0 - wsI3_0, edge0Inclusive))
                                        || (wsFall1 && wsOut(regW1 - wsI3_1, edge1Inclusive))
                                        || (wsFall2 && wsOut(regW2 - wsI3_2, edge2Inclusive)));
    wire wsS2 = (wsX >= wsBbStart + 2) && ((wsFall0 && wsOut(regW0M, edge0Inclusive))
                                        || (wsFall1 && wsOut(regW1M, edge1Inclusive))
                                        || (wsFall2 && wsOut(regW2M, edge2Inclusive)));
    // (D) at an outside x, an edge that does not rise is outside: nothing of this row lies to the right of x
    wire wsRightOf = (wsFall0 && wsOut(regW0, edge0Inclusive)) || (wsFall1 && wsOut(regW1, edge1Inclusive))
                  || (wsFall2 && wsOut(regW2, edge2Inclusive));
    // the searches' steps of 8 from the registered sums (ws8F = W at x+7, ws8B = W at x-7)
    reg  [ATTRIBUTE_SIZE - 1 : 0]   ws8F0, ws8F1, ws8F2, ws8B0, ws8B1, ws8B2;
    reg  [ATTRIBUTE_SIZE - 1 : 0]   ws8F0S, ws8F1S, ws8F2S, ws8B0S, ws8B1S, ws8B2S;
    wire ws8R = (wsX + 8 <= wsBbEnd) && ((wsRise0 && wsOut(ws8F0, edge0Inclusive)) || (wsRise1 && wsOut(ws8F1, edge1Inclusive))
                                      || (wsRise2 && wsOut(ws8F2, edge2Inclusive)));
    wire ws8S = (wsX >= wsBbStart + 8) && ((wsFall0 && wsOut(ws8B0, edge0Inclusive)) || (wsFall1 && wsOut(ws8B1, edge1Inclusive))
                                        || (wsFall2 && wsOut(ws8B2, edge2Inclusive)));
    wire [1 : 0] wsShS = ws8S ? 2'd3 : 2'd0;
    wire [1 : 0] wsShR = ws8R ? 2'd3 : 2'd0;
    wire [1 : 0] wsShL = 2'd0;
    reg  [1 : 0] wsSh;   // the step of this beat (set with rrCmd)

    // Edge walker variables
    reg  [ 5 : 0] edgeWalkingState;

    always @(posedge clk)
    begin
        if (reset)
        begin
            m_rr_tlast <= 0;
            m_rr_tvalid <= 0;
            m_rr_tkeep <= ~0;
            rasterizerRunning <= 0;
            rasterizerState <= RASTERIZER_WAITFORCOMMAND;
        end
        else
        begin
            case (rasterizerState)
            RASTERIZER_WAITFORCOMMAND:
            begin
                if (m_rr_tready)
                begin
                    m_rr_tvalid <= 0;
                    m_rr_tpixel <= 0;
                    m_rr_tkeep <= ~0;
                    m_rr_tlast <= 0;
                    rasterizerRunning <= 0;
                    if (startRendering)
                    begin
                        lineBBStart <= yOffset - bbStart[BB_Y_POS +: Y_BIT_WIDTH];
                        rasterizerRunning <= 1;
                        rasterizerState <= RASTERIZER_INIT;
                        m_rr_tcmd <= RR_CMD_INIT;
                    end
                end
            end
            RASTERIZER_INIT:
            begin
                x <= bbStart[BB_X_POS +: X_BIT_WIDTH];

                regW0 <= w0;
                regW1 <= w1;
                regW2 <= w2;
                regW0M <= w0 - $signed(w0IncX);
                regW1M <= w1 - $signed(w1IncX);
                regW2M <= w2 - $signed(w2IncX);
                regW0P <= w0 + $signed(w0IncX);
                regW1P <= w1 + $signed(w1IncX);
                regW2P <= w2 + $signed(w2IncX);
                ws8F0 <= w0 + (($signed(w0IncX) <<< 3) - $signed(w0IncX));
                ws8B0 <= w0 - (($signed(w0IncX) <<< 3) - $signed(w0IncX));
                ws8F1 <= w1 + (($signed(w1IncX) <<< 3) - $signed(w1IncX));
                ws8B1 <= w1 - (($signed(w1IncX) <<< 3) - $signed(w1IncX));
                ws8F2 <= w2 + (($signed(w2IncX) <<< 3) - $signed(w2IncX));
                ws8B2 <= w2 - (($signed(w2IncX) <<< 3) - $signed(w2IncX));
                wsI3_0 <= ($signed(w0IncX) <<< 1) + $signed(w0IncX);
                wsI3_1 <= ($signed(w1IncX) <<< 1) + $signed(w1IncX);
                wsI3_2 <= ($signed(w2IncX) <<< 1) + $signed(w2IncX);
                wsI7_0 <= ($signed(w0IncX) <<< 3) - $signed(w0IncX);
                wsI7_1 <= ($signed(w1IncX) <<< 3) - $signed(w1IncX);
                wsI7_2 <= ($signed(w2IncX) <<< 3) - $signed(w2IncX);

                edge0Inclusive <= ($signed(w0IncX) > 0) || (($signed(w0IncX) == 0) && ($signed(w0IncY) > 0));
                edge1Inclusive <= ($signed(w1IncX) > 0) || (($signed(w1IncX) == 0) && ($signed(w1IncY) > 0));
                edge2Inclusive <= ($signed(w2IncX) > 0) || (($signed(w2IncX) == 0) && ($signed(w2IncY) > 0));

                if (LINE_MODE)
                begin
                    // Shift the triangle to the current framebuffer line. Everything can be calculated in software if this implementation
                    // takes too much logic. It can be completely discarded, when the framebuffer is big enough to contain the whole screen. This is only 
                    // required in the line mode, to handle the offsets in y direction when rendering a new line.
                    // Check if the current line offset is above the bounding box. Means, the bounding box starts in this line or in lines after this line.
                    // In any case, set the current yScreen coord to the bounding box start position. If the bounding box start position is in this
                    // line, then everything is fine. If not, then yScreen will be below yScreenEnd and the rendering of the current triangle is discarded
                    // for this line.
                    if (yOffset <= bbStart[BB_Y_POS +: Y_BIT_WIDTH])
                    begin
                        yScreen <= bbStart[BB_Y_POS +: Y_BIT_WIDTH];
                        y <= bbStart[BB_Y_POS +: Y_BIT_WIDTH] - yOffset;
                    end
                    else
                    begin
                        yScreen <= yOffset;
                        y <= 0;
                    end

                    // Check if the bounding box ends in this line. If not, clamp the bounding box end to the end of the current line.
                    // If the bounding box end in this line, or in a previous line, just set yScreenEnd to the end of the bounding box.
                    // The the condition occurs that yScreenEnd is smaller than yScreen which results in discarding the triangle for this line.
                    if ((yOffset + yResolution) <= bbEnd[BB_Y_POS +: Y_BIT_WIDTH])
                    begin
                        yScreenEnd <= yOffset + yResolution;
                    end
                    else
                    begin
                        yScreenEnd <= bbEnd[BB_Y_POS +: Y_BIT_WIDTH];
                    end
                end
                else
                begin
                    yScreen <= bbStart[BB_Y_POS +: Y_BIT_WIDTH];
                    y <= bbStart[BB_Y_POS +: Y_BIT_WIDTH];
                    yScreenEnd <= bbEnd[BB_Y_POS +: Y_BIT_WIDTH];
                end

                // Start rasterization
                m_rr_tvalid <= 1;
                m_rr_tcmd <= RR_CMD_INIT;
                edgeWalkingState <= RASTERIZER_EDGEWALKER_INIT;
                rasterizerState <= RASTERIZER_TEST;
            end
            RASTERIZER_TEST:
            begin : rasterization
                reg [RR_CMD_SIZE - 1 : 0] rrCmd;
                rrCmd = RR_CMD_NOP;
                wsSh = 2'd0;
                // A rasterization cycle is only executed if the shader is free. Otherwise the rasterizer will stall
                if (m_rr_tready)
                begin
                    if ((yScreen < yScreenEnd) && 
                        (y < yResolution)) // Check that the index never exceeds the borders of the view port
                    begin
                        case (edgeWalkingState)
                        RASTERIZER_EDGEWALKER_INIT:
                        begin
                            // Just initialize the edge walker. No increments or so. This state is only used, when the edge walker is aborted and needs to be reinitialized for the next line.
                            rrCmd = RR_CMD_PUSH;
                            edgeWalkingState <= RASTERIZER_EDGEWALKER_SEARCH_LEFT_EDGE;
                            m_rr_tpixel <= 0;
                        end
                        RASTERIZER_EDGEWALKER_SEARCH_LEFT_EDGE:
                        begin
                            m_rr_tpixel <= 0;   // (B) leaves a 1 behind; the stock walker relied on the exit beat's 0
                            if (isInTriangleAndInBounds)
                            begin
                                rrCmd = RR_CMD_PUSH | RR_CMD_X_INC;
                                m_rr_tpixel <= 1; // To prevent, that the first pixel of the triangle is skipped
                                edgeWalkingState <= RASTERIZER_EDGEWALKER_WALK;
                            end
                            else if (x == bbEnd[BB_X_POS +: X_BIT_WIDTH])
                            begin
                                // Maybe the bounding box was not fitting perfectly and we are still above the triangle.
                                rrCmd = RR_CMD_X_DEC;
                                // Reuse the walking state. This will to a y increment and the other stuff required.
                                edgeWalkingState <= RASTERIZER_EDGEWALKER_SEARCH_RIGHT_EDGE;
                            end
                            else
                            begin
                                // Keep searching
                                rrCmd = RR_CMD_X_INC;
                                wsSh = wsShR;
                            end
                        end
                        RASTERIZER_EDGEWALKER_SEARCH_RIGHT_EDGE:
                        begin
                            m_rr_tpixel <= 0;
                            if (isInTriangleAndInBounds && !laLeftIn)
                            begin
                                // the row's rightmost inside pixel is also its first: the fragment, now
                                rrCmd = RR_CMD_PUSH | RR_CMD_X_INC;
                                m_rr_tpixel <= 1;
                                edgeWalkingState <= RASTERIZER_EDGEWALKER_WALK;
                            end
                            else if (isInTriangleAndInBounds)
                            begin
                                rrCmd = RR_CMD_X_DEC;
                                wsSh = wsShL;
                                edgeWalkingState <= RASTERIZER_EDGEWALKER_WALK_OUT;
                            end
                            else
                            if (isInTriangleAndInBounds)
                            begin
                                rrCmd = RR_CMD_X_DEC;
                                edgeWalkingState <= RASTERIZER_EDGEWALKER_WALK_OUT;
                            end
                            else if (x == bbStart[BB_X_POS +: X_BIT_WIDTH])
                            begin
                                // No edge found. Now skip this line.
                                rrCmd = RR_CMD_PUSH;
                                edgeWalkingState <= RASTERIZER_EDGEWALKER_YINC;
                            end
                            else
                            begin
                                // Keep searching
                                rrCmd = RR_CMD_X_DEC;
                                wsSh = wsShS;
                            end
                        end
                        RASTERIZER_EDGEWALKER_WALK_OUT:
                        begin
                            m_rr_tpixel <= 0;
                            if (isInTriangleAndInBounds && !laLeftIn)
                            begin
                                // (A) x is the line's first fragment: the SEARCH_LEFT_EDGE hit, two beats early
                                rrCmd = RR_CMD_PUSH | RR_CMD_X_INC;
                                m_rr_tpixel <= 1;
                                edgeWalkingState <= RASTERIZER_EDGEWALKER_WALK;
                            end
                            else
                            if (isInTriangleAndInBounds)
                            begin
                                // Pixel Decrement
                                rrCmd = RR_CMD_X_DEC;
                                wsSh = wsShL;
                            end
                            else if (wsRightOf)
                            begin
                                // (D) the row lies to the LEFT of x (or nowhere): search leftwards at once instead of
                                // sweeping right to bbEnd and back
                                if (x == bbStart[BB_X_POS +: X_BIT_WIDTH])
                                begin
                                    rrCmd = RR_CMD_PUSH;
                                    edgeWalkingState <= RASTERIZER_EDGEWALKER_YINC;
                                end
                                else
                                begin
                                    rrCmd = RR_CMD_X_DEC;
                                    wsSh = wsShS;
                                    edgeWalkingState <= RASTERIZER_EDGEWALKER_SEARCH_RIGHT_EDGE;
                                end
                            end
                            else
                            begin
                                // Pixel Increment
                                // Do it directly. Because we are already outside and only. With a increment we have the 
                                // chance to save one clock cycle. Otherwise we would lose it in the SEARCH_EDGE state.
                                rrCmd = RR_CMD_X_INC;
                                edgeWalkingState <= RASTERIZER_EDGEWALKER_SEARCH_LEFT_EDGE;
                            end
                        end
                        RASTERIZER_EDGEWALKER_YINC:
                        begin
                            m_rr_tpixel <= 0;
                            // Line Increment
                            rrCmd = RR_CMD_Y_INC;
                            edgeWalkingState <= RASTERIZER_EDGEWALKER_WALK_OUT;
                        end
                        RASTERIZER_EDGEWALKER_WALK:
                        begin
                            // Render pixels
                            if (isInTriangleAndInBounds && !laRightIn)
                            begin
                                // (B) x is the line's last fragment: emit it with the merged line change
                                rrCmd = RR_CMD_POP | RR_CMD_Y_INC;
                                edgeWalkingState <= RASTERIZER_EDGEWALKER_WALK_OUT;
                            end
                            else
                            if (!isInTriangleAndInBounds)
                            begin
                                // BigMig: restore the line start and step to the next line in one beat
                                rrCmd = RR_CMD_POP | RR_CMD_Y_INC;
                                edgeWalkingState <= RASTERIZER_EDGEWALKER_WALK_OUT;
                            end
                            else
                            begin
                                // Pixel Increment
                                rrCmd = RR_CMD_X_INC;
                            end
                            m_rr_tpixel <= isInTriangleAndInBounds;
                        end
                        endcase

                        /* verilator lint_off WIDTH */
                        // Check that the index never exceeds the borders of the view port
                        if (x < xResolution)
                        begin
                            m_rr_tindex <= (((yResolution - 1) - y) * xResolution) + x;
                        end
                        /* verilator lint_on WIDTH */
                        
                        // Arguments for the shader
                        m_rr_tbbx <= (x - bbStart[BB_X_POS +: X_BIT_WIDTH]);
                        m_rr_tbby <= (yScreen - bbStart[BB_Y_POS +: Y_BIT_WIDTH]);
                        m_rr_tspx <= x;
                        m_rr_tspy <= yScreen;

                        rrCmd[7:6] = wsSh;   // the beat carries its step to the interpolators
                        m_rr_tcmd <= RR_CMD_NOP;
                        if (rrCmd & RR_CMD_X_INC)
                        begin
                            x <= x + 1;

                            regW0 <= regW0 + $signed(w0IncX);
                            regW1 <= regW1 + $signed(w1IncX);
                            regW2 <= regW2 + $signed(w2IncX);

                            m_rr_tcmd <= rrCmd;
                            m_rr_tvalid <= 1;
                        end
                        if (rrCmd & RR_CMD_X_DEC)
                        begin
                            x <= x - 1;

                            regW0 <= regW0 - $signed(w0IncX);
                            regW1 <= regW1 - $signed(w1IncX);
                            regW2 <= regW2 - $signed(w2IncX);

                            m_rr_tcmd <= rrCmd;
                            m_rr_tvalid <= 1;
                        end
                        if (rrCmd & RR_CMD_Y_INC)
                        begin
                            y <= y + 1;
                            yScreen <= yScreen + 1;

                            regW0 <= regW0 + $signed(w0IncY);
                            regW1 <= regW1 + $signed(w1IncY);
                            regW2 <= regW2 + $signed(w2IncY);

                            m_rr_tcmd <= rrCmd;
                            m_rr_tvalid <= 1;
                        end
                        if (rrCmd & RR_CMD_PUSH)
                        begin
                            xStack <= x;

                            regW0Stack <= regW0;
                            regW1Stack <= regW1;
                            regW2Stack <= regW2;

                            m_rr_tcmd <= rrCmd;
                            m_rr_tvalid <= 1;
                        end
                        if (rrCmd & RR_CMD_POP)
                        begin
                            x <= xStack;

                            regW0 <= regW0Stack;
                            regW1 <= regW1Stack;
                            regW2 <= regW2Stack;

                            m_rr_tcmd <= rrCmd;
                            m_rr_tvalid <= 1;
                        end
                        if ((rrCmd & RR_CMD_POP) && (rrCmd & RR_CMD_Y_INC))
                        begin
                            // BigMig: the merged step -- the stacked line start, one line down
                            regW0 <= regW0Stack + $signed(w0IncY);
                            regW1 <= regW1Stack + $signed(w1IncY);
                            regW2 <= regW2Stack + $signed(w2IncY);
                        end
                        // the look-ahead sums follow every step (the last assignment wins, as above)
                        if (rrCmd & RR_CMD_X_INC)
                        begin
                            regW0M <= regW0;  regW1M <= regW1;  regW2M <= regW2;
                            regW0P <= regW0P + $signed(w0IncX);
                            regW1P <= regW1P + $signed(w1IncX);
                            regW2P <= regW2P + $signed(w2IncX);
                        end
                        if (rrCmd & RR_CMD_X_DEC)
                        begin
                            regW0M <= regW0M - $signed(w0IncX);
                            regW1M <= regW1M - $signed(w1IncX);
                            regW2M <= regW2M - $signed(w2IncX);
                            regW0P <= regW0;  regW1P <= regW1;  regW2P <= regW2;
                        end
                        if (rrCmd & RR_CMD_Y_INC)
                        begin
                            regW0M <= regW0M + $signed(w0IncY);
                            regW1M <= regW1M + $signed(w1IncY);
                            regW2M <= regW2M + $signed(w2IncY);
                            regW0P <= regW0P + $signed(w0IncY);
                            regW1P <= regW1P + $signed(w1IncY);
                            regW2P <= regW2P + $signed(w2IncY);
                        end
                        if (rrCmd & RR_CMD_PUSH)
                        begin
                            regW0MStack <= regW0M;  regW1MStack <= regW1M;  regW2MStack <= regW2M;
                            regW0PStack <= regW0P;  regW1PStack <= regW1P;  regW2PStack <= regW2P;
                        end
                        if (rrCmd & RR_CMD_POP)
                        begin
                            regW0M <= regW0MStack;  regW1M <= regW1MStack;  regW2M <= regW2MStack;
                            regW0P <= regW0PStack;  regW1P <= regW1PStack;  regW2P <= regW2PStack;
                        end
                        if ((rrCmd & RR_CMD_POP) && (rrCmd & RR_CMD_Y_INC))
                        begin
                            regW0M <= regW0MStack + $signed(w0IncY);
                            regW1M <= regW1MStack + $signed(w1IncY);
                            regW2M <= regW2MStack + $signed(w2IncY);
                            regW0P <= regW0PStack + $signed(w0IncY);
                            regW1P <= regW1PStack + $signed(w1IncY);
                            regW2P <= regW2PStack + $signed(w2IncY);
                        end
                        // BigMig: the x+7 / x-7 sums follow every command like the x+-1 ones; a step of 8 (only ever on a
                        // lone X_INC / X_DEC beat) moves every sum by inc << 3 and overrides the single-pixel updates above
                        if (rrCmd & RR_CMD_X_INC)
                        begin
                            ws8F0 <= ws8F0 + $signed(w0IncX);  ws8B0 <= ws8B0 + $signed(w0IncX);
                            ws8F1 <= ws8F1 + $signed(w1IncX);  ws8B1 <= ws8B1 + $signed(w1IncX);
                            ws8F2 <= ws8F2 + $signed(w2IncX);  ws8B2 <= ws8B2 + $signed(w2IncX);
                        end
                        if (rrCmd & RR_CMD_X_DEC)
                        begin
                            ws8F0 <= ws8F0 - $signed(w0IncX);  ws8B0 <= ws8B0 - $signed(w0IncX);
                            ws8F1 <= ws8F1 - $signed(w1IncX);  ws8B1 <= ws8B1 - $signed(w1IncX);
                            ws8F2 <= ws8F2 - $signed(w2IncX);  ws8B2 <= ws8B2 - $signed(w2IncX);
                        end
                        if (rrCmd & RR_CMD_Y_INC)
                        begin
                            ws8F0 <= ws8F0 + $signed(w0IncY);  ws8B0 <= ws8B0 + $signed(w0IncY);
                            ws8F1 <= ws8F1 + $signed(w1IncY);  ws8B1 <= ws8B1 + $signed(w1IncY);
                            ws8F2 <= ws8F2 + $signed(w2IncY);  ws8B2 <= ws8B2 + $signed(w2IncY);
                        end
                        if (rrCmd & RR_CMD_PUSH)
                        begin
                            ws8F0S <= ws8F0;  ws8B0S <= ws8B0;
                            ws8F1S <= ws8F1;  ws8B1S <= ws8B1;
                            ws8F2S <= ws8F2;  ws8B2S <= ws8B2;
                        end
                        if (rrCmd & RR_CMD_POP)
                        begin
                            ws8F0 <= ws8F0S;  ws8B0 <= ws8B0S;
                            ws8F1 <= ws8F1S;  ws8B1 <= ws8B1S;
                            ws8F2 <= ws8F2S;  ws8B2 <= ws8B2S;
                        end
                        if ((rrCmd & RR_CMD_POP) && (rrCmd & RR_CMD_Y_INC))
                        begin
                            ws8F0 <= ws8F0S + $signed(w0IncY);  ws8B0 <= ws8B0S + $signed(w0IncY);
                            ws8F1 <= ws8F1S + $signed(w1IncY);  ws8B1 <= ws8B1S + $signed(w1IncY);
                            ws8F2 <= ws8F2S + $signed(w2IncY);  ws8B2 <= ws8B2S + $signed(w2IncY);
                        end
                        if (wsSh != 0)
                        begin
                            if (rrCmd & RR_CMD_X_INC)
                            begin
                                x <= x + 8;
                                regW0 <= regW0 + ($signed(w0IncX) <<< 3);  regW0M <= regW0M + ($signed(w0IncX) <<< 3);
                                regW0P <= regW0P + ($signed(w0IncX) <<< 3);  ws8F0 <= ws8F0 + ($signed(w0IncX) <<< 3);  ws8B0 <= ws8B0 + ($signed(w0IncX) <<< 3);
                                regW1 <= regW1 + ($signed(w1IncX) <<< 3);  regW1M <= regW1M + ($signed(w1IncX) <<< 3);
                                regW1P <= regW1P + ($signed(w1IncX) <<< 3);  ws8F1 <= ws8F1 + ($signed(w1IncX) <<< 3);  ws8B1 <= ws8B1 + ($signed(w1IncX) <<< 3);
                                regW2 <= regW2 + ($signed(w2IncX) <<< 3);  regW2M <= regW2M + ($signed(w2IncX) <<< 3);
                                regW2P <= regW2P + ($signed(w2IncX) <<< 3);  ws8F2 <= ws8F2 + ($signed(w2IncX) <<< 3);  ws8B2 <= ws8B2 + ($signed(w2IncX) <<< 3);
                            end
                            else
                            begin
                                x <= x - 8;
                                regW0 <= regW0 - ($signed(w0IncX) <<< 3);  regW0M <= regW0M - ($signed(w0IncX) <<< 3);
                                regW0P <= regW0P - ($signed(w0IncX) <<< 3);  ws8F0 <= ws8F0 - ($signed(w0IncX) <<< 3);  ws8B0 <= ws8B0 - ($signed(w0IncX) <<< 3);
                                regW1 <= regW1 - ($signed(w1IncX) <<< 3);  regW1M <= regW1M - ($signed(w1IncX) <<< 3);
                                regW1P <= regW1P - ($signed(w1IncX) <<< 3);  ws8F1 <= ws8F1 - ($signed(w1IncX) <<< 3);  ws8B1 <= ws8B1 - ($signed(w1IncX) <<< 3);
                                regW2 <= regW2 - ($signed(w2IncX) <<< 3);  regW2M <= regW2M - ($signed(w2IncX) <<< 3);
                                regW2P <= regW2P - ($signed(w2IncX) <<< 3);  ws8F2 <= ws8F2 - ($signed(w2IncX) <<< 3);  ws8B2 <= ws8B2 - ($signed(w2IncX) <<< 3);
                            end
                        end
                    end
                    else
                    begin
                        // Now the edge walker is below the triangle. No Triangle hit is expected anymore.
                        // That means, the edge walking is aborted.
                        m_rr_tpixel <= 1;
                        m_rr_tkeep <= 0;
                        m_rr_tlast <= 1;
                        m_rr_tvalid <= 1;
                        m_rr_tcmd <= RR_CMD_NOP;
                        rasterizerState <= RASTERIZER_WAITFORCOMMAND;
                    end
                end
            end
            endcase 
        end
    end
endmodule
