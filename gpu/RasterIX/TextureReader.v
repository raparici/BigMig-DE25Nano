// RasterIX
// https://github.com/ToNi3141/RasterIX
// Copyright (c) 2026 ToNi3141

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

// Modified by Ruben Aparicio (@raparici), 2026, for BigMig on the DE25-Nano: the quad texture cache and its options.

// Texture reader which reads a texture from the memory.
// It implements a MMU for translating virtual texture addresses to physical memory addresses.
// It implements a cache to optimize performance
// Pipelined: yes
// Depth: heavily depends on cache hits and memory latency
module TextureReader #(
    parameter DATA_WIDTH = 32,
    parameter TEXEL_WIDTH = 16,

    parameter ID_WIDTH = 4,
    parameter ADDR_WIDTH = 32,
    parameter PAGE_SIZE = 2048,
    parameter CACHE_SIZE = 1024,
    // BigMig: the quad cache (TexQuadCache) keeps its tags in registers (0) or block RAM (1)
    parameter TAG_RAM = 0,
    // BigMig: the quad cache keeps its lines across texture binds (1): each tag carries the bound texture's first page's
    // physical address, and the cache is flushed by `flush` (bm_gpu_top: every accepted doorbell) instead of by every
    // page-table word (0, RasterIX's way). Correct because a texture's memory never changes inside a submission and a
    // page belongs to one texture at a time.  Needs TAG_RAM 1 for its cost (the tags grow by 20 bits).
    parameter KEEP = 0,
    // BigMig: the quad cache's run-ahead and fills in flight -- TexQuadCache's command queue (lg, 5 = 32 commands) and
    // CREDITS (0 = the G2_CREDITS macro, 8)
    parameter QC_CMDQ_LG = 5,
    parameter QC_CREDITS = 0,

    parameter STREAM_WIDTH = 32,
    parameter TEX_ADDR_WIDTH = 17,
    parameter BYTE_ADDR_WIDTH = TEX_ADDR_WIDTH + 1,
    parameter FIFO_DEPTH_LG = 5 // Maximum number of texel requests
)
(
    input  wire                             aclk,
    input  wire                             resetn,
    input  wire                             flush,      // KEEP: clear the cache (unused otherwise)
    input  wire                             enable,
    input  wire                             nearest,

    // Texture read address channel
    input  wire                             s_tr_valid,
    output wire                             s_tr_ready,
    input  wire [TEX_ADDR_WIDTH - 1 : 0]    s_tr_addr_00,
    input  wire [TEX_ADDR_WIDTH - 1 : 0]    s_tr_addr_01,
    input  wire [TEX_ADDR_WIDTH - 1 : 0]    s_tr_addr_10,
    input  wire [TEX_ADDR_WIDTH - 1 : 0]    s_tr_addr_11,

    // Texture read texel channel
    output wire                             m_tr_valid,
    input  wire                             m_tr_ready,
    output wire [TEXEL_WIDTH - 1 : 0]       m_tr_texel_00,
    output wire [TEXEL_WIDTH - 1 : 0]       m_tr_texel_01,
    output wire [TEXEL_WIDTH - 1 : 0]       m_tr_texel_10,
    output wire [TEXEL_WIDTH - 1 : 0]       m_tr_texel_11,

    // Page table interface
    input  wire                             s_axis_tvalid,
    output wire                             s_axis_tready,
    input  wire                             s_axis_tlast,
    input  wire [STREAM_WIDTH - 1 : 0]      s_axis_tdata,

    // AXI memory interface
    output wire [ID_WIDTH - 1 : 0]          m_axi_arid,
    output wire [ADDR_WIDTH - 1 : 0]        m_axi_araddr,
    output wire [ 7 : 0]                    m_axi_arlen,
    output wire [ 2 : 0]                    m_axi_arsize,
    output wire [ 1 : 0]                    m_axi_arburst,
    output wire                             m_axi_arlock,
    output wire [ 3 : 0]                    m_axi_arcache,
    output wire [ 2 : 0]                    m_axi_arprot,
    output wire                             m_axi_arvalid,
    input  wire                             m_axi_arready,

    input  wire [ID_WIDTH - 1 : 0]          m_axi_rid,
    input  wire [DATA_WIDTH - 1 : 0]        m_axi_rdata,
    input  wire [ 1 : 0]                    m_axi_rresp,
    input  wire                             m_axi_rlast,
    input  wire                             m_axi_rvalid,
    output wire                             m_axi_rready
);
    wire [ 1 : 0]                   ttcmTexelPos;
    wire [BYTE_ADDR_WIDTH - 1 : 0]  ttcmAddr;
    wire                            ttcmCmd;
    wire                            ttcmValid;
    wire                            ttcmReady;
    // BigMig: the quad cache replaces the controller, the broadcast, the direct-mapped cache and the context
    wire [ 3 : 0]                   qcUsed;
    wire [ID_WIDTH - 1 : 0]         cacheAxiId;
    wire [BYTE_ADDR_WIDTH - 1 : 0]  cacheAxiAddr;
    wire [ 7 : 0]                   cacheAxiLen;
    wire [ 2 : 0]                   cacheAxiSize;
    wire [ 1 : 0]                   cacheAxiBurst;
    wire                            cacheAxiLock;
    wire [ 3 : 0]                   cacheAxiCache;
    wire [ 2 : 0]                   cacheAxiProt;
    wire                            cacheAxiValid;
    wire                            cacheAxiReady;
`ifndef G2_CREDITS
`define G2_CREDITS 8
`endif
    // KEEP: the bound texture's identity = its page table's first word (page 0's physical address), taken as the
    // table streams in (the parser streams it only with no fragment in the pipeline, so the cache is idle)
    localparam PG_LG    = $clog2(PAGE_SIZE);
    localparam TEXID_W  = (KEEP != 0) ? (ADDR_WIDTH - PG_LG) : 0;
    localparam TID_W1   = (TEXID_W > 0) ? TEXID_W : 1;
    wire [TID_W1 - 1 : 0]           qcTexId;
    wire                            qcInvalidate;
    generate
        if (KEEP != 0)
        begin : g_keep
            reg  [TID_W1 - 1 : 0]   texId;
            reg                     ptFirst;            // the next page-table word is page 0's
            always @(posedge aclk)
            begin
                if (!resetn)
                begin
                    texId <= 0;
                    ptFirst <= 1'b1;
                end
                else if (s_axis_tvalid)
                begin
                    if (ptFirst) texId <= s_axis_tdata[PG_LG +: TID_W1];
                    ptFirst <= s_axis_tlast;
                end
            end
            assign qcTexId = texId;
            assign qcInvalidate = flush;
        end
        else
        begin : g_nokeep
            assign qcTexId = 1'b0;
            assign qcInvalidate = s_axis_tvalid;        // as soon as a new page table is set (RasterIX's rule)
        end
    endgenerate
    TexQuadCache #(
        .TEXEL_WIDTH(TEXEL_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .ID_WIDTH(ID_WIDTH),
        .TEX_ADDR_WIDTH(TEX_ADDR_WIDTH),
        .ADDR_WIDTH(BYTE_ADDR_WIDTH),
        .CACHE_SIZE(CACHE_SIZE),
        .CREDITS((QC_CREDITS != 0) ? QC_CREDITS : `G2_CREDITS),
        .CMDQ_LG(QC_CMDQ_LG),
        .TAG_RAM(TAG_RAM),
        .TEXID_W(TEXID_W)
    ) texQuadCache_inst (
        .aclk(aclk),
        .resetn(resetn),
        .invalidate(qcInvalidate),
        .tex_id(qcTexId),
        .enable(enable),
        .nearest(nearest),
        .s_tr_valid(s_tr_valid),
        .s_tr_ready(s_tr_ready),
        .s_tr_addr_00(s_tr_addr_00),
        .s_tr_addr_01(s_tr_addr_01),
        .s_tr_addr_10(s_tr_addr_10),
        .s_tr_addr_11(s_tr_addr_11),
        .m_tr_valid(m_tr_valid),
        .m_tr_ready(m_tr_ready),
        .m_tr_texel_00(m_tr_texel_00),
        .m_tr_texel_01(m_tr_texel_01),
        .m_tr_texel_10(m_tr_texel_10),
        .m_tr_texel_11(m_tr_texel_11),
        .m_tr_used(qcUsed),
        .m_axi_arid(cacheAxiId),
        .m_axi_araddr(cacheAxiAddr),
        .m_axi_arlen(cacheAxiLen),
        .m_axi_arsize(cacheAxiSize),
        .m_axi_arburst(cacheAxiBurst),
        .m_axi_arlock(cacheAxiLock),
        .m_axi_arcache(cacheAxiCache),
        .m_axi_arprot(cacheAxiProt),
        .m_axi_arvalid(cacheAxiValid),
        .m_axi_arready(cacheAxiReady),
        .m_axi_rid(m_axi_rid),
        .m_axi_rdata(m_axi_rdata),
        .m_axi_rresp(m_axi_rresp),
        .m_axi_rlast(m_axi_rlast),
        .m_axi_rvalid(m_axi_rvalid),
        .m_axi_rready(m_axi_rready)
    );
    TextureMMU #(
        .TEX_ADDR_WIDTH(BYTE_ADDR_WIDTH),
        .PAGE_SIZE(PAGE_SIZE),
        .ID_WIDTH(ID_WIDTH),
        .ADDR_WIDTH(ADDR_WIDTH)
    ) textureMMU_inst (
        .aclk(aclk),
        .resetn(resetn),

        .s_axis_tvalid(s_axis_tvalid),
        .s_axis_tready(s_axis_tready),
        .s_axis_tlast(s_axis_tlast),
        .s_axis_tdata(s_axis_tdata),

        .s_axi_araddr(cacheAxiAddr),
        .s_axi_arid(cacheAxiId),
        .s_axi_arlen(cacheAxiLen),
        .s_axi_arsize(cacheAxiSize),
        .s_axi_arburst(cacheAxiBurst),
        .s_axi_arlock(cacheAxiLock),
        .s_axi_arcache(cacheAxiCache),
        .s_axi_arprot(cacheAxiProt),
        .s_axi_arvalid(cacheAxiValid),
        .s_axi_arready(cacheAxiReady),

        .m_axi_arid(m_axi_arid),
        .m_axi_araddr(m_axi_araddr),
        .m_axi_arlen(m_axi_arlen),
        .m_axi_arsize(m_axi_arsize),
        .m_axi_arburst(m_axi_arburst),
        .m_axi_arlock(m_axi_arlock),
        .m_axi_arcache(m_axi_arcache),
        .m_axi_arprot(m_axi_arprot),
        .m_axi_arvalid(m_axi_arvalid),
        .m_axi_arready(m_axi_arready)
    );



endmodule 