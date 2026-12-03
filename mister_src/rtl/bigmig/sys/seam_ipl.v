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

// REG_IPL readback: tear-proof crossing of Paula's active-low IPL and the m68k reset line
//
// readdata: bit4 blitter busy, bit3 m68k reset-line view (low = reset), bits[2:0] IPL, active low.
// IPL is snapshotted in one 28 MHz register and published only when two consecutive AXI samples
// agree (IPL changes are not unit-distance, so Gray coding does not apply).  epoch_gray counts
// reset assertions, Gray-coded so a per-bit sync is safe.  irq is a level, set when the published
// {reset_n, IPL} changes and cleared by a REG_IPL read; set wins over a coinciding read.

module seam_ipl
(
    input             clk,             // AXI / h2f clock
    input             reset_n,

    output     [7:0]  readdata,        // REG_IPL low byte
    output     [7:0]  epoch_gray,      // reset-assertion epoch (Gray)

    input             rd_clear,        // one pulse per served REG_IPL read (AXI domain)
    output reg        irq,             // level: {reset_n, IPL} changed since the last read

    input             sync_clk,        // 28 MHz Amiga chip-bus clock
    input      [2:0]  ipl_n,           // Paula IPL, active low
    input             blt_busy,        // blitter busy (sync_clk) -> readdata bit4
    input             chip_reset_n     // composite m68k reset-line view
);

    // ---- source (28 MHz) domain: coherent snapshot -------------------------
    reg  [2:0] ipl_src   = 3'b111;
    reg        rst_src   = 1'b1;
    reg        rst_src_d = 1'b1;

    always @(posedge sync_clk or negedge reset_n) begin
        if (!reset_n) begin
            ipl_src <= 3'b111;
            rst_src <= 1'b1;
        end else begin
            ipl_src <= ipl_n;
            rst_src <= chip_reset_n;
        end
    end

    // ---- reset epoch: count reset ASSERTIONS, publish as gray ---------------
    reg  [7:0] epoch_bin  = 8'd0;
    reg  [7:0] epoch_gs   = 8'd0;

    always @(posedge sync_clk or negedge reset_n) begin
        if (!reset_n) begin
            rst_src_d <= 1'b1;
            epoch_bin <= 8'd0;
            epoch_gs  <= 8'd0;
        end else begin
            rst_src_d <= rst_src;
            if (rst_src_d && !rst_src) begin           // falling edge = asserted
                epoch_bin <= epoch_bin + 8'd1;
                epoch_gs  <= (epoch_bin + 8'd1) ^ ((epoch_bin + 8'd1) >> 1);
            end
        end
    end

    // ---- AXI domain: 2-FF sync, then the stability filter. Keep the chain atomic against retiming and duplication.
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS; -name DONT_MERGE_REGISTER ON; -name PRESERVE_REGISTER ON" *)
    reg  [2:0] ipl_m1 = 3'b111;
    (* altera_attribute = "-name DONT_MERGE_REGISTER ON; -name PRESERVE_REGISTER ON" *)
    reg  [2:0] ipl_m2 = 3'b111;
    (* altera_attribute = "-name DONT_MERGE_REGISTER ON; -name PRESERVE_REGISTER ON" *)
    reg  [2:0] ipl_m3 = 3'b111;
    reg  [2:0] ipl_pub = 3'b111;

    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS; -name DONT_MERGE_REGISTER ON; -name PRESERVE_REGISTER ON" *)
    reg        rst_m1 = 1'b1;
    (* altera_attribute = "-name DONT_MERGE_REGISTER ON; -name PRESERVE_REGISTER ON" *)
    reg        rst_m2 = 1'b1;

    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS; -name DONT_MERGE_REGISTER ON; -name PRESERVE_REGISTER ON" *)
    reg  [7:0] eg_m1 = 8'd0;
    (* altera_attribute = "-name DONT_MERGE_REGISTER ON; -name PRESERVE_REGISTER ON" *)
    reg  [7:0] eg_m2 = 8'd0;

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            ipl_m1 <= 3'b111; ipl_m2 <= 3'b111; ipl_m3 <= 3'b111; ipl_pub <= 3'b111;
            rst_m1 <= 1'b1;   rst_m2 <= 1'b1;
            eg_m1  <= 8'd0;   eg_m2  <= 8'd0;
        end else begin
            ipl_m1 <= ipl_src;
            ipl_m2 <= ipl_m1;
            ipl_m3 <= ipl_m2;
            if (ipl_m2 == ipl_m3) ipl_pub <= ipl_m2;   // two equal samples
            rst_m1 <= rst_src;
            rst_m2 <= rst_m1;
            eg_m1  <= epoch_gs;
            eg_m2  <= eg_m1;
        end
    end

    // blitter busy: advisory, a sample one clock late is harmless
    reg blt_m1 = 1'b0, blt_m2 = 1'b0, blt_m3 = 1'b0;
    always @(posedge clk) begin blt_m1 <= blt_busy; blt_m2 <= blt_m1; blt_m3 <= blt_m2; end
    assign readdata   = {3'b000, blt_m3, rst_m2, ipl_pub};
    assign epoch_gray = eg_m2;

    // ---- the IPL interrupt: a level latch on the PUBLISHED view -------------
    // view_q lags the published view by one AXI clock; a difference is a publication.
    wire [3:0] view   = {rst_m2, ipl_pub};
    reg  [3:0] view_q = 4'b1111;

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            view_q  <= 4'b1111;
            irq     <= 1'b0;
        end else begin
            view_q <= view;
            if (view != view_q) begin
                irq     <= 1'b1;
            end else if (rd_clear) begin
                irq     <= 1'b0;
            end
        end
    end

endmodule
