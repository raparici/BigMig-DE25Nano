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

// Copyright 2026 Ruben Aparicio (@raparici) -- modifications (BigMig on the DE25-Nano).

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

// RegisterBankDB: a double-buffered variant of RasterIX's RegisterBank
// Derived from RasterIX's RegisterBank (https://github.com/ToNi3141/RasterIX, Copyright (c) ToNi3141, GPL-3.0).
//
// RegisterBank has one copy of the triangle parameters: the command parser may stream the next
// triangle only after the rasterizer has finished the current one, so the 39/48-word load is never
// overlapped with the walk. Here the stream is written into a shadow copy while the rasterizer
// and the attribute interpolator keep reading the active copy. The shadow is copied into the active
// copy in one clock, and the rasterizer started, once
//   - the shadow holds a whole triangle (its tlast was written),
//   - the consumers are done with the active copy (active_free: the rasterizer is idle and no fragment
//     of the old triangle is left in the attribute interpolator), and
//   - the previous start was acknowledged (registers_updated is low).
// `transferred` pulses in that clock. The command parser uses it to accept the next triangle: it holds
// at most one triangle in flight to the shadow (CommandParser, TRIANGLE_DOUBLE_BUFFER), so the shadow
// is never written while it is full and needs no backpressure (the stream has no tready, as before).
module RegisterBankDB
#(
    parameter BANK_SIZE = 8,
    parameter CMD_STREAM_WIDTH = 32,
    parameter COMPRESSED = 1,
    parameter BANK_REG_WIDTH = 32,
    parameter INDEX_WIDTH = $clog2(BANK_SIZE)
)
(
    input  wire                             aclk,
    input  wire                             resetn,

    input  wire                             s_axis_tvalid,
    input  wire                             s_axis_tlast,
    input  wire [CMD_STREAM_WIDTH - 1 : 0]  s_axis_tdata,
    input  wire [INDEX_WIDTH - 1 : 0]       s_axis_tuser,

    output wire [(BANK_SIZE * BANK_REG_WIDTH) - 1 : 0] registers,

    output reg                              registers_updated,
    input  wire                             update_acknowledged,

    input  wire                             active_free,
    output wire                             transferred,
    output wire                             shadow_full
);
    localparam REGISTERS_PER_STREAM_BEAT = CMD_STREAM_WIDTH / BANK_REG_WIDTH;

    reg [BANK_REG_WIDTH - 1 : 0] shadowMem [0 : BANK_SIZE - 1];
    reg [BANK_REG_WIDTH - 1 : 0] activeMem [0 : BANK_SIZE - 1];
    reg [INDEX_WIDTH - 1 : 0] registerIndex;
    reg shadowFull;

    assign shadow_full = shadowFull;
    assign transferred = shadowFull && active_free && !registers_updated;

    always @(posedge aclk)
    begin : Copy
        integer i;
        if (!resetn)
        begin
            registerIndex <= 0;
            shadowFull <= 0;
            registers_updated <= 0;
        end
        else
        begin
            if (update_acknowledged)
            begin
                registers_updated <= 0;
            end

            if (s_axis_tvalid)
            begin
                if (COMPRESSED)
                begin
                    for (i = 0; i < REGISTERS_PER_STREAM_BEAT; i = i + 1)
                    begin : g_q17_1
                        shadowMem[registerIndex + s_axis_tuser + i[0 +: INDEX_WIDTH]] <= s_axis_tdata[BANK_REG_WIDTH * i +: BANK_REG_WIDTH];
                    end
                    registerIndex <= registerIndex + REGISTERS_PER_STREAM_BEAT[0 +: INDEX_WIDTH];
                end
                else
                begin
                    shadowMem[registerIndex + s_axis_tuser] <= s_axis_tdata[0 +: BANK_REG_WIDTH];
                    registerIndex <= registerIndex + 1;
                end

                if (s_axis_tlast)
                begin
                    shadowFull <= 1;
                    registerIndex <= 0;
                end
            end

            if (transferred)
            begin
                for (i = 0; i < BANK_SIZE; i = i + 1)
                begin : g_q17_2
                    activeMem[i] <= shadowMem[i];
                end
                shadowFull <= 0;
                registers_updated <= 1;
            end
        end
    end

    generate
        genvar i;
        for(i = 0; i < BANK_SIZE; i = i + 1)
        begin : g_q17_3
            assign registers[i * BANK_REG_WIDTH +: BANK_REG_WIDTH] = activeMem[i];
        end
    endgenerate

endmodule
