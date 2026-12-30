//============================================================================
//  golden_top.v -- the BigMig core's top level on the Terasic DE25-Nano (Agilex 5 SoC).
//
//  Copyright (C) 2026 Ruben Aparicio (@raparici)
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
//
//----------------------------------------------------------------------------
//  The board-level shell around the MiSTer `emu` (emu_bigmig.sv: the Minimig chipset, its RTG card and the Emu68
//  chip seam). Much of it follows MiSTer's sys_top.v (Template_MiSTer, (c) Alexey Melnikov / Sorgelig, GPL): the HPS
//  command transport on gp_out / gp_in, the video-mode and filter commands, the aspect-ratio window, the OSD after the
//  scaler, the audio path, the core-reset handshake. The DE25's own parts:
//    - the HPS bridges (Platform Designer system qsys_top_min_bigmig): lwh2f serves the register window de25_lw_regs,
//      h2f carries the Emu68 chip seam and the GPU's registers, f2h the GPU's and the chip mirror's memory traffic,
//      fb_ram the scaler's;
//    - ascal's buffer on the fabric LPDDR4B, the fabric GPU, the chip-RAM mirror, the scan-out readback, the HDMI raster;
//    - the ADV7513 is programmed from the fabric (de25_board_i2c); the HDMI pixel clock is a fixed 148.5 MHz (AV_PLL).
//  The pin names are the board's (the project's .qsf assigns them).
//============================================================================

module golden_top
(
	// clocks (50 MHz oscillators)
	input         CLOCK0_50,
	input         CLOCK1_50,
	input         CLOCK2_50,

	// board buttons (active low), switches, LEDs
	input   [1:0] KEY,
	input   [3:0] SW,
	output  [7:0] LED,

	// the 16-bit SDR SDRAM (the Amiga's chip RAM)
	output        DRAM_CLK,
	output        DRAM_CKE,
	output [12:0] DRAM_ADDR,
	output  [1:0] DRAM_BA,
	inout  [15:0] DRAM_DQ,
	output        DRAM_LDQM,
	output        DRAM_UDQM,
	output  [1:0] DRAM_CS_n,
	output        DRAM_WE_n,
	output        DRAM_CAS_n,
	output        DRAM_RAS_n,

	// LPDDR4 A: the HPS's memory (its EMIF lives in the Platform Designer system)
	input         LPDDR4A_REFCLK_p,
	output        LPDDR4A_CS_n,
	output  [5:0] LPDDR4A_CA,
	output        LPDDR4A_CK,
	output        LPDDR4A_CKE,
	output        LPDDR4A_CK_n,
	inout   [3:0] LPDDR4A_DM,
	inout  [31:0] LPDDR4A_DQ,
	inout   [3:0] LPDDR4A_DQS,
	inout   [3:0] LPDDR4A_DQS_n,
	output        LPDDR4A_RESET_n,
	input         LPDDR4A_RZQ,

	// LPDDR4 B: the fabric's own memory (bm25_lpddr4b: ascal's buffer)
	input         LPDDR4B_REFCLK_p,
	output        LPDDR4B_CS_n,
	output  [5:0] LPDDR4B_CA,
	output        LPDDR4B_CK,
	output        LPDDR4B_CKE,
	output        LPDDR4B_CK_n,
	inout   [3:0] LPDDR4B_DM,
	inout  [31:0] LPDDR4B_DQ,
	inout   [3:0] LPDDR4B_DQS,
	inout   [3:0] LPDDR4B_DQS_n,
	output        LPDDR4B_RESET_n,
	input         LPDDR4B_RZQ,

	// the ADV7513 HDMI transmitter: video, I2S audio, its I2C and interrupt
	inout         HDMI_LRCLK,
	inout         HDMI_MCLK,
	inout         HDMI_SCLK,
	output        HDMI_TX_CLK,
	output        HDMI_TX_HS,
	output        HDMI_TX_VS,
	output [23:0] HDMI_TX_D,
	output        HDMI_TX_DE,
	inout         HDMI_I2C_SCL,
	inout         HDMI_I2C_SDA,
	input         HDMI_TX_INT,
	inout         HDMI_I2S,

	// the FPGA's USB-serial channel (a listen-only tap of the Amiga's serial TXD)
	output        FPGA_UART_TX,
	input         FPGA_UART_RX,

	// ADC, GPIO headers (unused by BigMig)
	output        ADC_SCK,
	input         ADC_SDO,
	output        ADC_SDI,
	output        ADC_CS_n,
	inout  [35:0] GPIO0_D,
	inout  [35:0] GPIO1_D,

	// the HPS's dedicated I/O (Ethernet, SD card, console UART, USB, I2C, G-sensor, key, LED)
	input         HPS_CLK_25,
	output        HPS_ENET_MDC,
	inout         HPS_ENET_MDIO,
	input         HPS_ENET_RX_CLK,
	input         HPS_ENET_RX_CTL,
	input   [3:0] HPS_ENET_RX_DATA,
	output        HPS_ENET_TX_CLK,
	output        HPS_ENET_TX_CTL,
	output  [3:0] HPS_ENET_TX_DATA,
	inout         HPS_GSENSOR_I2C_EN,
	inout         HPS_GSENSOR_INT,
	inout         HPS_I2C_SCL,
	inout         HPS_I2C_SDA,
	inout         HPS_KEY,
	inout         HPS_LED,
	output        HPS_SD_CLK,
	inout         HPS_SD_CMD,
	inout   [3:0] HPS_SD_DATA,
	input         HPS_UART_RX,
	output        HPS_UART_TX,
	input         HPS_USB_CLK,
	inout   [7:0] HPS_USB_DATA,
	input         HPS_USB_DIR,
	input         HPS_USB_NXT,
	output        HPS_USB_STP,

	// fan alert (read back through de25_board_i2c's fan_status)
	input         FAN_ALERT_n
);

//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//  Nets (each declared above its first use: Quartus Pro drops the driver of a net declared after it is used)
//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////

// clocks and resets: system_clk_100_internal (pll_inst, from CLOCK2_50) clocks the HPS bridges and everything on
// them; ninit_done is the device's "initialisation not done" (user_rst_clkgate in the Platform Designer system)
wire                   system_clk_50;
wire                   system_clk_100_internal;
wire                   ninit_done;
wire                   system_reset_n;
// the board's LEDs (a heartbeat + the LW window's LED register), switches and buttons
wire [7:0]             fpga_led_pio;
wire [3:0]             fpga_dipsw_pio;
wire [1:0]             fpga_button_pio;
wire [1:0]             fpga_debounced_buttons;
wire [6:0]             fpga_led_internal;
wire                   heartbeat_led;
reg  [24:0]            heartbeat_count;

// the two general-purpose word pairs of the LW register window (de25_lw_regs): mailbox_gp_out / mailbox_gp_in are
// MiSTer's gp_out / gp_in (the HPS command transport below); fbcfg_gp_out / fbcfg_gp_in the scaler's set-up word
// (written by mister-fb) and the read-back selected by its low bits
wire [31:0]            mailbox_gp_out;
wire [31:0]            mailbox_gp_in;
wire [31:0]            fbcfg_gp_out;
wire [31:0]            fbcfg_gp_in;
// the fan controller's read-back: de25_board_i2c serves the AMC6821 on the board I2C bus, de25_lw_regs at LW 0x1_0480
wire [511:0]           fan_dump;
wire [31:0]            fan_status;
// the board I2C services' HPS side: the passthrough and the watchdog (de25_lw_regs, LW clock)
wire                   i2c_pt_req_tgl, i2c_pt_done_tgl, i2c_wd_kick_tgl;
wire [31:0]            i2c_pt_cmd, i2c_wd_cfg;
wire [9:0]             i2c_pt_result;
wire [24:0]            i2c_wd_act0, i2c_wd_act1, i2c_wd_act2;
// the scaler's DMA base is a constant (the block Linux reserves for ascal and Main's framebuffer), never the fbcfg GPO:
// a write to the GPO's read-back selector must not move live DMA
`define BM25_FB_BASE 32'h9b800000
wire [31:0]            fb_base     = `BM25_FB_BASE;
// ascal's memory traffic waits until the host has programmed exactly that base (fb_valid); only the system reset clears it
reg fb_valid;
always @(posedge system_clk_100_internal or negedge system_reset_n) begin
    if (!system_reset_n) fb_valid <= 1'b0;
    else if (fbcfg_gp_out == `BM25_FB_BASE) fb_valid <= 1'b1;
end

// fb_ram: the Platform Designer system's Avalon slave in front of the HPS f2sdram port (fb_bridge, 128-bit)
wire [31:0]            fb_ram_address;
wire [15:0]            fb_ram_byteenable;
wire [4:0]             fb_ram_burstcount;
wire [127:0]           fb_ram_writedata;
wire [127:0]           fb_ram_readdata;
wire                   fb_ram_readdatavalid;
wire                   fb_ram_write;
wire                   fb_ram_read;
wire                   fb_ram_waitrequest;

// ascal's own Avalon side, before de25_fbram_alsa shares fb_ram with the ALSA player; the player's descriptor
wire [31:0]            asc_address;
wire [4:0]             asc_burstcount;
wire [127:0]           asc_writedata;
wire [15:0]            asc_byteenable;
wire                   asc_read, asc_write, asc_waitrequest, asc_readdatavalid;
// the router's HPS side, into bm25_fb_prefetch; the asc_* nets above are the prefetcher's downstream side
wire [31:0]            pf_u_address;
wire [4:0]             pf_u_burstcount;
wire [127:0]           pf_u_writedata, pf_u_readdata;
wire [15:0]            pf_u_byteenable;
wire                   pf_u_read, pf_u_write, pf_u_waitrequest, pf_u_readdatavalid;
wire [60:0]            alsa_info;
wire [31:0]            alsa_status;

// ascal's buffer on the fabric LPDDR4B: ascal's own master (before bm25_ascal_route), the LPDDR4B side (router ->
// bm25_lp4b_arb <- the LW window -> bm25_avl2axi256 -> the EMIF) and the status words the LW block reads
wire [127:0]           ascal_avl_writedata, ascal_avl_readdata;
wire [15:0]            ascal_avl_byteenable;
wire                   ascal_avl_read, ascal_avl_write, ascal_avl_waitrequest, ascal_avl_readdatavalid;
wire                   asc_rst_n;                    // ascal's reset_na: a register in the 100 MHz domain
wire                   ascal_avl_fb_rd;              // ascal's o_avl_fb_rd: a framebuffer read (bm25_ascal_route .fb_rd)
wire [28:0]            rt_h_byteoff;
wire [29:0]            lp_a_address, lp_w_address, lp_s_address;
wire [4:0]             lp_a_burstcount, lp_w_burstcount, lp_s_burstcount;
wire                   lp_a_read, lp_a_write, lp_a_waitrequest, lp_a_readdatavalid;
wire                   lp_w_read, lp_w_write, lp_w_waitrequest, lp_w_readdatavalid;
wire                   lp_s_read, lp_s_write, lp_s_waitrequest, lp_s_readdatavalid;
wire [127:0]           lp_a_writedata, lp_w_writedata, lp_s_writedata, lp_s_readdata, lp_readdata;
wire [15:0]            lp_a_byteenable, lp_w_byteenable, lp_s_byteenable;
wire [29:0]            lp_awaddr, lp_araddr;
wire [7:0]             lp_awlen, lp_arlen;
wire                   lp_awvalid, lp_awready, lp_wlast, lp_wvalid, lp_wready, lp_bvalid, lp_bready;
wire                   lp_arvalid, lp_arready, lp_rlast, lp_rvalid, lp_rready;
wire [255:0]           lp_wdata, lp_rdata;
wire [31:0]            lp_wstrb;
wire [1:0]             lp_bresp, lp_rresp;
wire [7:0]             lp_wr_issued, lp_wr_done;     // the LW window's write tickets (bm25_lp4b_win)
wire                   lp_ready, lp_own_on_l;
wire                   lp_win_read, lp_win_write, lp_win_done;
wire [25:2]            lp_win_addr;
wire [31:0]            lp_win_wdata, lp_win_rdata;
wire [3:0]             lp_win_wstrb;

// ascal's output and its Avalon side
wire                   core_hs;            // the core's HSync (into the scanlines stage and ascal)
wire [7:0]             ascal_r, ascal_g, ascal_b;
wire                   ascal_hs, ascal_vs, ascal_de;
wire                   ascal_brd;          // ascal's border flag (shadowmask.brd_in)
wire                   ascal_dbg_avl_fb_ena;   // ascal's framebuffer mode (fbcfg selector 2 bit 24, read by Main)
wire [24:0]            avl_address;        // ascal's address in 16-byte units (N_AW 25: 512 MB from fb_base)
wire [7:0]             avl_burstcount;     // ascal's burst length in beats (fb_ram takes [4:0])

//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//  Clocks, resets, board LEDs
//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
assign                 system_reset_n = ~ninit_done;
assign                 system_clk_50  = CLOCK2_50;

assign                 LED             = fpga_led_pio;
assign                 fpga_dipsw_pio  = SW;
assign                 fpga_button_pio = KEY;
assign                 heartbeat_led   = ~heartbeat_count[24];
assign                 fpga_led_pio    = {heartbeat_led, fpga_led_internal};

// the 100 MHz bridge clock (ip/pll: an IOPLL from CLOCK2_50, held in reset until the device is initialised)
pll pll_inst
(
	.refclk(system_clk_50),
	.locked(),
	.rst(ninit_done),
	.outclk_0(system_clk_100_internal)
);

// the GPU's own clock, 180 MHz (bm25_gpu_pll: refclk 50 MHz, VCO 2700 MHz fixed, N 1, M 54, C 15), from CLOCK2_50 like
// pll_inst and pinned to the HVIO PLL IOPLL_X106_Y53_N346 (in the .qsf): a PLL in the HPS DDR's IO96B bank changes the
// HPS IO hash, and the SDM refuses the core. It clocks the GPU, its memory bridge and the HPS's fpga2hps port, so the
// HPS does the crossing into DDR; only the register port crosses in the fabric (bm_gpu_top, clk_h = the h2f's 100 MHz).
// f2h_rst: the system reset or the PLL not locked. The two bounds the clock enters: bm_gpu_regs' handshake,
// 5 clk_h + 4 clk_g = 72.2 ns < 17 clk_g = 94.4 ns (sound below ~260 MHz), and bigmig_core.sdc's 10 ns set_net_delay on
// the held bundles < 2 clk_g = 11.1 ns (sound below 200 MHz: the binding one).
// Declared here, before soc_inst uses them: Quartus Pro drops the driver of a wire declared after its first use.
wire clk_gpu, gpu_locked;
wire f2h_rst = ninit_done | ~gpu_locked;
bm25_gpu_pll u_gpu_pll (
.refclk   (CLOCK2_50),
	.rst(ninit_done),
.locked   (gpu_locked),
.outclk_0 (clk_gpu)
);

// the LW bridge's AXI4 master (qsys `lwh2f`: 29-bit address, 32-bit data), served by de25_lw_regs below
wire [3:0]             lwh2f_awid,   lwh2f_arid,   lwh2f_bid,   lwh2f_rid;
wire [28:0]            lwh2f_awaddr, lwh2f_araddr;
wire [7:0]             lwh2f_awlen,  lwh2f_arlen;
wire [2:0]             lwh2f_awsize, lwh2f_arsize;
wire [1:0]             lwh2f_awburst,lwh2f_arburst;
wire                   lwh2f_awlock, lwh2f_arlock;
wire [3:0]             lwh2f_awcache,lwh2f_arcache;
wire [2:0]             lwh2f_awprot, lwh2f_arprot;
wire                   lwh2f_awvalid,lwh2f_awready;
wire [31:0]            lwh2f_wdata,  lwh2f_rdata;
wire [3:0]             lwh2f_wstrb;
wire                   lwh2f_wlast,  lwh2f_wvalid, lwh2f_wready;
wire [1:0]             lwh2f_bresp,  lwh2f_rresp;
wire                   lwh2f_bvalid, lwh2f_bready;
wire                   lwh2f_arvalid,lwh2f_arready;
wire                   lwh2f_rlast,  lwh2f_rvalid, lwh2f_rready;

wire         f2h_awready, f2h_wready, f2h_bvalid, f2h_arready, f2h_rlast, f2h_rvalid;
wire [4:0]   f2h_bid, f2h_rid;
wire [1:0]   f2h_bresp, f2h_rresp;
wire [255:0] f2h_rdata;
wire [7:0]   f2h_buser, f2h_ruser;
// The fpga2hps port's outputs must have a load, or synthesis disconnects the HPS's MPFE atom from them and the fit
// fails (Error 129015). A noprune register folding them all is that load.
(* noprune *) reg f2h_keep;
always @(posedge clk_gpu)          // the port's own clock
    f2h_keep <=^{f2h_awready, f2h_wready, f2h_bvalid, f2h_arready, f2h_rlast,
                  f2h_rvalid, f2h_bid, f2h_rid, f2h_bresp, f2h_rresp,
                  f2h_rdata, f2h_buser, f2h_ruser};


// the HPS h2f AXI4 master (qsys `h2f`: 128-bit data, 38-bit address, 4-bit IDs) and the seam's AXI4-Lite side
wire [3:0]             h2f_awid,   h2f_arid,   h2f_bid,   h2f_rid;
wire [37:0]            h2f_awaddr, h2f_araddr;
wire [7:0]             h2f_awlen,  h2f_arlen;
wire [2:0]             h2f_awsize, h2f_arsize;
wire [1:0]             h2f_awburst,h2f_arburst;
wire                   h2f_awlock, h2f_arlock;
wire [3:0]             h2f_awcache,h2f_arcache;
wire [2:0]             h2f_awprot, h2f_arprot;
wire                   h2f_awvalid,h2f_awready;
wire [127:0]           h2f_wdata,  h2f_rdata;
wire [15:0]            h2f_wstrb;
wire                   h2f_wlast,  h2f_wvalid, h2f_wready;
wire [1:0]             h2f_bresp,  h2f_rresp;
wire                   h2f_bvalid, h2f_bready;
wire                   h2f_arvalid,h2f_arready;
wire                   h2f_rlast,  h2f_rvalid, h2f_rready;

wire [24:0]            seam_awaddr, seam_araddr;
wire [2:0]             seam_awprot, seam_arprot, seam_arsize;
wire                   seam_awvalid, seam_awready, seam_wvalid, seam_wready;
wire [31:0]            seam_wdata, seam_rdata;
wire [3:0]             seam_wstrb;
wire [1:0]             seam_bresp, seam_rresp;
wire                   seam_bvalid, seam_bready, seam_arvalid, seam_arready;
wire                   seam_rvalid, seam_rready;
wire                   seam_ipl_irq;  // the seam's IPL interrupt (level, h2f clock domain) -> f2h_irq1_in[0]
wire                   seam_rstn;     // system_reset_n, synchronised to system_clk_100_internal
wire                   hps_h2f_reset; // the HPS's h2f_reset, high while the HPS is in reset
// the seam's read channel through u_vsphase to the emu: the scan-out readback answers its own page (seam offset
// 0x400000) and passes everything else through; writes go straight to the emu
wire [24:0]            sx_araddr;
wire [2:0]             sx_arprot, sx_arsize;
wire                   sx_arvalid, sx_arready, sx_rvalid, sx_rready;
wire [31:0]            sx_rdata;
wire [1:0]             sx_rresp;
wire [31:0]            vsp_fb_base;   // ascal's o_fb_base, staged in avl_clk by u_vsphase

// the fabric GPU: the adapter's lite side before h2f_lite_gpu_demux splits it between the seam and the GPU's registers
// (h2f offset 0x0200_0000, PA 0x42000000, 4 KB mirrored over 32 MB), the GPU's register port, its Avalon memory port
// and the f2h master it becomes (bm25_gpu_avl2axi, the f2h_m_* nets)
wire [25:0]            h2f_l_awaddr, h2f_l_araddr;
wire [2:0]             h2f_l_awprot, h2f_l_arprot, h2f_l_arsize;
wire                   h2f_l_awvalid, h2f_l_awready, h2f_l_wvalid, h2f_l_wready;
wire [31:0]            h2f_l_wdata, h2f_l_rdata;
wire [3:0]             h2f_l_wstrb;
wire [1:0]             h2f_l_bresp, h2f_l_rresp;
wire                   h2f_l_bvalid, h2f_l_bready, h2f_l_arvalid, h2f_l_arready, h2f_l_rvalid, h2f_l_rready;
wire [11:0]            gpu_l_awaddr, gpu_l_araddr;
wire                   gpu_l_awvalid, gpu_l_awready, gpu_l_wvalid, gpu_l_wready;
wire [31:0]            gpu_l_wdata, gpu_l_rdata;
wire [1:0]             gpu_l_bresp, gpu_l_rresp;
wire                   gpu_l_bvalid, gpu_l_bready, gpu_l_arvalid, gpu_l_arready, gpu_l_rvalid, gpu_l_rready;
wire [28:0]            gpu_avl_address;
wire [7:0]             gpu_avl_burstcount, gpu_avl_byteenable;
wire [63:0]            gpu_avl_readdata, gpu_avl_writedata;
wire                   gpu_avl_waitrequest, gpu_avl_readdatavalid, gpu_avl_read, gpu_avl_write;
wire                   gpu_mem_wrp;
wire                   gpu_mem_coh;   // the GPU's MEMATTR.COH: selects the F2H attributes (below)
wire [31:0]            f2h_m_awaddr, f2h_m_araddr;
wire [7:0]             f2h_m_awlen, f2h_m_arlen;
wire                   f2h_m_awvalid, f2h_m_arvalid, f2h_m_wvalid, f2h_m_wlast;
wire [255:0]           f2h_m_wdata;
wire [31:0]            f2h_m_wstrb;
wire [2:0]             f2h_m_awsize, f2h_m_arsize;
wire                   f2h_m_rready;
// the fpga2hps write channels are shared by the GPU's bridge (f2h_m_*, AWID 0) and the chip-RAM mirror (cm_m_*,
// AWID 1) through bm25_f2h_wr_arb; f2h_p_* is what the port gets, f2h_g_* the GPU's readies. B is routed by BID;
// reads are the GPU's alone.
wire [4:0]             f2h_p_awid;
wire [31:0]            f2h_p_awaddr;
wire [7:0]             f2h_p_awlen;
wire [2:0]             f2h_p_awsize;
wire [3:0]             f2h_p_awcache;
wire [1:0]             f2h_p_awdomain;
wire                   f2h_p_awvalid, f2h_p_wvalid, f2h_p_wlast;
wire [255:0]           f2h_p_wdata;
wire [31:0]            f2h_p_wstrb;
wire                   f2h_g_awready, f2h_g_wready;
wire [31:0]            cm_m_awaddr;
wire                   cm_m_awvalid, cm_m_awready, cm_m_wvalid, cm_m_wready;
wire [255:0]           cm_m_wdata;
wire [31:0]            cm_m_wstrb;
// the emu's commit tap (its DDRAM_* ports) and the seam's read channel between the GPU demux (seam_ar*/seam_r*) and
// u_vsphase (cm_ar*/cm_r*): bm25_chipmirror answers its control page and holds the fenced reads there
wire                   cm_clk, cm_we;
wire [28:0]            cm_addr;
wire [63:0]            cm_din;
wire [7:0]             cm_be, cm_lvl;
wire [24:0]            cm_araddr;
wire [2:0]             cm_arprot, cm_arsize;
wire                   cm_arvalid, cm_arready, cm_rvalid, cm_rready;
wire [31:0]            cm_rdata;
wire [1:0]             cm_rresp;

// qsys_top_min_bigmig: the HPS and its bridges. hps2fpga and lwhps2fpga run on clk_100 = system_clk_100_internal with
// rst_in, inside the system; fpga2hps on its own exported clock (f2h_clk).
qsys_top_min_bigmig soc_inst (
	.clk_100_clk(system_clk_100_internal),
	.reset_reset_n(system_reset_n),
	.ninit_done_ninit_done(ninit_done),
	.h2f_reset_reset(hps_h2f_reset),
	// the fpga2hps port's clock and reset, exported: the GPU's clock
	.f2h_clk_clk(clk_gpu),
	.f2h_rst_reset(f2h_rst),
	// FPGA-to-HPS interrupts: bit 0 = the seam's IPL interrupt (a level from the 100 MHz bridge domain; the HPS samples
	// it asynchronously, as a GIC SPI input does)
	.f2h_irq1_in_irq({31'd0, seam_ipl_irq}),
	// the LW bridge (de25_lw_regs below)
	.lwh2f_awid(lwh2f_awid),
	.lwh2f_awaddr(lwh2f_awaddr),
	.lwh2f_awlen(lwh2f_awlen),
	.lwh2f_awsize(lwh2f_awsize),
	.lwh2f_awburst(lwh2f_awburst),
	.lwh2f_awlock(lwh2f_awlock),
	.lwh2f_awcache(lwh2f_awcache),
	.lwh2f_awprot(lwh2f_awprot),
	.lwh2f_awvalid(lwh2f_awvalid),
	.lwh2f_awready(lwh2f_awready),
	.lwh2f_wdata(lwh2f_wdata),
	.lwh2f_wstrb(lwh2f_wstrb),
	.lwh2f_wlast(lwh2f_wlast),
	.lwh2f_wvalid(lwh2f_wvalid),
	.lwh2f_wready(lwh2f_wready),
	.lwh2f_bid(lwh2f_bid),
	.lwh2f_bresp(lwh2f_bresp),
	.lwh2f_bvalid(lwh2f_bvalid),
	.lwh2f_bready(lwh2f_bready),
	.lwh2f_arid(lwh2f_arid),
	.lwh2f_araddr(lwh2f_araddr),
	.lwh2f_arlen(lwh2f_arlen),
	.lwh2f_arsize(lwh2f_arsize),
	.lwh2f_arburst(lwh2f_arburst),
	.lwh2f_arlock(lwh2f_arlock),
	.lwh2f_arcache(lwh2f_arcache),
	.lwh2f_arprot(lwh2f_arprot),
	.lwh2f_arvalid(lwh2f_arvalid),
	.lwh2f_arready(lwh2f_arready),
	.lwh2f_rid(lwh2f_rid),
	.lwh2f_rdata(lwh2f_rdata),
	.lwh2f_rresp(lwh2f_rresp),
	.lwh2f_rlast(lwh2f_rlast),
	.lwh2f_rvalid(lwh2f_rvalid),
	.lwh2f_rready(lwh2f_rready),
	// the fpga2hps (F2H) ACE5-Lite port. The HPS needs it connected; its outputs keep a load (f2h_keep above).
	// Driven by the GPU's memory bridge (bm25_gpu_avl2axi) and, for writes, the chip-RAM mirror (bm25_f2h_wr_arb).
	// INCR, 32-byte beats both ways (AxSIZE 5: this bridge does not do narrow bursts as AXI defines them); AxPROT
	// non-secure data. GPU: AxDOMAIN non-shareable, AxSNOOP ReadNoSnoop/WriteNoSnoop, AxCACHE Normal non-cacheable
	// bufferable (the firmware cleans and invalidates the CPU's caches around the GPU's work); with MEMATTR (0x04C) bit 0
	// = gpu_mem_coh set: AxDOMAIN 10 (outer shareable), AxSNOOP 0000, AxCACHE 1111. Flip it only while the GPU is idle.
	// The chip-RAM mirror (AWID 1): AxCACHE 0010 Normal non-cacheable non-bufferable, AxDOMAIN 00.
	.f2h_axi_awid(f2h_p_awid),
	.f2h_axi_awaddr(f2h_p_awaddr),
	.f2h_axi_awdomain(f2h_p_awdomain),
	.f2h_axi_awsnoop(4'd0),
	.f2h_axi_awlen(f2h_p_awlen),
	.f2h_axi_awsize(f2h_p_awsize),
	.f2h_axi_arsize(f2h_m_arsize),
	.f2h_axi_awburst(2'd1),
	.f2h_axi_awlock(1'b0),
	.f2h_axi_awcache(f2h_p_awcache),
	.f2h_axi_awprot(3'b010),
	.f2h_axi_awqos(4'd0),
	.f2h_axi_awvalid(f2h_p_awvalid),
	.f2h_axi_awready(f2h_awready),
	.f2h_axi_wdata(f2h_p_wdata),
	.f2h_axi_wstrb(f2h_p_wstrb),
	.f2h_axi_wlast(f2h_p_wlast),
	.f2h_axi_wvalid(f2h_p_wvalid),
	.f2h_axi_wready(f2h_wready),
	.f2h_axi_awstashnid(11'd0),
	.f2h_axi_awstashniden(1'b0),
	.f2h_axi_awstashlpid(5'd0),
	.f2h_axi_awstashlpiden(1'b0),
	.f2h_axi_awatop(6'd0),
	.f2h_axi_bid(f2h_bid),
	.f2h_axi_bresp(f2h_bresp),
	.f2h_axi_bvalid(f2h_bvalid),
	.f2h_axi_bready(1'b1),
	.f2h_axi_arid(5'd0),
	.f2h_axi_araddr(f2h_m_araddr),
	.f2h_axi_ardomain(gpu_mem_coh ? 2'b10 : 2'd0),
	.f2h_axi_arsnoop(4'd0),
	.f2h_axi_arlen(f2h_m_arlen),
	.f2h_axi_arburst(2'd1),
	.f2h_axi_arlock(1'b0),
	.f2h_axi_arcache(gpu_mem_coh ? 4'b1111 : 4'b0011),
	.f2h_axi_arprot(3'b010),
	.f2h_axi_arqos(4'd0),
	.f2h_axi_arvalid(f2h_m_arvalid),
	.f2h_axi_arready(f2h_arready),
	.f2h_axi_rid(f2h_rid),
	.f2h_axi_rdata(f2h_rdata),
	.f2h_axi_rresp(f2h_rresp),
	.f2h_axi_rlast(f2h_rlast),
	.f2h_axi_rvalid(f2h_rvalid),
	.f2h_axi_rready(f2h_m_rready),
	.f2h_axi_aruser(8'd0),
	.f2h_axi_awuser(8'd0),
	.f2h_axi_arregion(4'd0),
	.f2h_axi_awregion(4'd0),
	.f2h_axi_wuser(8'd0),
	.f2h_axi_buser(f2h_buser),
	.f2h_axi_ruser(f2h_ruser),
	.fb_ram_address(fb_ram_address),
	.fb_ram_byteenable(fb_ram_byteenable),
	.fb_ram_burstcount(fb_ram_burstcount),
	.fb_ram_writedata(fb_ram_writedata),
	.fb_ram_readdata(fb_ram_readdata),
	.fb_ram_readdatavalid(fb_ram_readdatavalid),
	.fb_ram_write(fb_ram_write),
	.fb_ram_read(fb_ram_read),
	.fb_ram_waitrequest(fb_ram_waitrequest),
	.fb_ram_debugaccess(1'b0),

	// the HPS h2f AXI4 master (the Emu68 chip seam and the GPU's registers)
	.h2f_awid(h2f_awid),
	.h2f_awaddr(h2f_awaddr),
	.h2f_awlen(h2f_awlen),
	.h2f_awsize(h2f_awsize),
	.h2f_awburst(h2f_awburst),
	.h2f_awlock(h2f_awlock),
	.h2f_awcache(h2f_awcache),
	.h2f_awprot(h2f_awprot),
	.h2f_awvalid(h2f_awvalid),
	.h2f_awready(h2f_awready),
	.h2f_wdata(h2f_wdata),
	.h2f_wstrb(h2f_wstrb),
	.h2f_wlast(h2f_wlast),
	.h2f_wvalid(h2f_wvalid),
	.h2f_wready(h2f_wready),
	.h2f_bid(h2f_bid),
	.h2f_bresp(h2f_bresp),
	.h2f_bvalid(h2f_bvalid),
	.h2f_bready(h2f_bready),
	.h2f_arid(h2f_arid),
	.h2f_araddr(h2f_araddr),
	.h2f_arlen(h2f_arlen),
	.h2f_arsize(h2f_arsize),
	.h2f_arburst(h2f_arburst),
	.h2f_arlock(h2f_arlock),
	.h2f_arcache(h2f_arcache),
	.h2f_arprot(h2f_arprot),
	.h2f_arvalid(h2f_arvalid),
	.h2f_arready(h2f_arready),
	.h2f_rid(h2f_rid),
	.h2f_rdata(h2f_rdata),
	.h2f_rresp(h2f_rresp),
	.h2f_rlast(h2f_rlast),
	.h2f_rvalid(h2f_rvalid),
	.h2f_rready(h2f_rready),

	.hps_io_hps_osc_clk(HPS_CLK_25),
	.emif_hps_emif_mem_0_mem_cs(LPDDR4A_CS_n),
	.emif_hps_emif_mem_0_mem_ca(LPDDR4A_CA),
	.emif_hps_emif_mem_0_mem_cke(LPDDR4A_CKE),
	.emif_hps_emif_mem_0_mem_dq(LPDDR4A_DQ),
	.emif_hps_emif_mem_0_mem_dqs_t(LPDDR4A_DQS),
	.emif_hps_emif_mem_0_mem_dqs_c(LPDDR4A_DQS_n),
	.emif_hps_emif_mem_0_mem_dmi(LPDDR4A_DM),
	.emif_hps_emif_mem_ck_0_mem_ck_t(LPDDR4A_CK),
	.emif_hps_emif_mem_ck_0_mem_ck_c(LPDDR4A_CK_n),
	.emif_hps_emif_mem_reset_n_mem_reset_n(LPDDR4A_RESET_n),
	.emif_hps_emif_oct_0_oct_rzqin(LPDDR4A_RZQ),
	.emif_hps_emif_ref_clk_0_clk(LPDDR4A_REFCLK_p),
	.hps_io_emac0_tx_clk(HPS_ENET_TX_CLK),
	.hps_io_emac0_rx_clk(HPS_ENET_RX_CLK),
	.hps_io_emac0_tx_ctl(HPS_ENET_TX_CTL),
	.hps_io_emac0_rx_ctl(HPS_ENET_RX_CTL),
	.hps_io_emac0_txd0(HPS_ENET_TX_DATA[0]),
	.hps_io_emac0_txd1(HPS_ENET_TX_DATA[1]),
	.hps_io_emac0_rxd0(HPS_ENET_RX_DATA[0]),
	.hps_io_emac0_rxd1(HPS_ENET_RX_DATA[1]),
	.hps_io_emac0_txd2(HPS_ENET_TX_DATA[2]),
	.hps_io_emac0_txd3(HPS_ENET_TX_DATA[3]),
	.hps_io_emac0_rxd2(HPS_ENET_RX_DATA[2]),
	.hps_io_emac0_rxd3(HPS_ENET_RX_DATA[3]),
	.hps_io_mdio0_mdio(HPS_ENET_MDIO),
	.hps_io_mdio0_mdc(HPS_ENET_MDC),
	.hps_io_sdmmc_cclk(HPS_SD_CLK),
	.hps_io_sdmmc_cmd(HPS_SD_CMD),
	.hps_io_sdmmc_data0(HPS_SD_DATA[0]),
	.hps_io_sdmmc_data1(HPS_SD_DATA[1]),
	.hps_io_sdmmc_data2(HPS_SD_DATA[2]),
	.hps_io_sdmmc_data3(HPS_SD_DATA[3]),
	.hps_io_uart1_rx(HPS_UART_RX),
	.hps_io_uart1_tx(HPS_UART_TX),
	.hps_io_usb0_clk(HPS_USB_CLK),
	.hps_io_usb0_stp(HPS_USB_STP),
	.hps_io_usb0_dir(HPS_USB_DIR),
	.hps_io_usb0_nxt(HPS_USB_NXT),
	.hps_io_usb0_data0(HPS_USB_DATA[0]),
	.hps_io_usb0_data1(HPS_USB_DATA[1]),
	.hps_io_usb0_data2(HPS_USB_DATA[2]),
	.hps_io_usb0_data3(HPS_USB_DATA[3]),
	.hps_io_usb0_data4(HPS_USB_DATA[4]),
	.hps_io_usb0_data5(HPS_USB_DATA[5]),
	.hps_io_usb0_data6(HPS_USB_DATA[6]),
	.hps_io_usb0_data7(HPS_USB_DATA[7]),
	.hps_io_i2c1_sda(HPS_I2C_SDA),
	.hps_io_i2c1_scl(HPS_I2C_SCL),
	.hps_io_gpio28(HPS_GSENSOR_INT),
	.hps_io_gpio34(HPS_GSENSOR_I2C_EN),
	.hps_io_gpio40(HPS_KEY),
	.hps_io_gpio41(HPS_LED)
);

//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//  The LW register window (HPS 0x2000_0000 + offset): de25/de25_lw_regs.sv has the map. The board LED register drives
//  fpga_led_internal[2:0]; the button register reads the debounced KEYs.
//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
// the Amiga UART: the 16550 in de25_lw_regs (LW window 0x1_0300, a Linux ttyS) is cross-wired to the emu as the DE10's
// sys_top.v wires its HPS UART (emu RXD <- TXD, CTS <- RTS#, DSR <- DTR#; emu TXD/RTS/DTR -> RXD/CTS#/DSR# and DCD#).
// FPGA_UART_TX (the board's FPGA USB-serial channel) is a listen-only tap of the Amiga's TXD; the receive direction is
// not wired, so an unplugged FPGA_UART_RX cannot float into the emu.
wire amiga_uart_txd, amiga_uart_rxd, amiga_uart_rts_n, amiga_uart_cts_n;
wire amiga_uart_dtr_n, amiga_uart_dsr_n, amiga_uart_irq;
assign FPGA_UART_TX = amiga_uart_rxd;   // the emu's TXD (named from the 16550's side)

// the LW register window (de25/de25_lw_regs.sv): the sysid word, the PIOs, the mailbox and fbcfg gp pairs (gp_in gated
// by the core magic while gp_out[31] = 0, as upstream sys_top.v), the UART, ALSA, the LPDDR4B info block and window,
// the board I2C services
de25_lw_regs #(.ALSA_EN(1), .LP4B_WIN_EN(1), .FAN_EN(1), .MBOX_CORE_TYPE(8'hA4), .FBCFG_CORE_TYPE(8'hFB)) lw_regs (
	.clk(system_clk_100_internal),
	.reset_n(system_reset_n),
	.s_awid(lwh2f_awid),
	.s_awaddr(lwh2f_awaddr),
	.s_awlen(lwh2f_awlen),
	.s_awsize(lwh2f_awsize),
	.s_awburst(lwh2f_awburst),
	.s_awlock(lwh2f_awlock),
	.s_awcache(lwh2f_awcache),
	.s_awprot(lwh2f_awprot),
	.s_awvalid(lwh2f_awvalid),
	.s_awready(lwh2f_awready),
	.s_wdata(lwh2f_wdata),
	.s_wstrb(lwh2f_wstrb),
	.s_wlast(lwh2f_wlast),
	.s_wvalid(lwh2f_wvalid),
	.s_wready(lwh2f_wready),
	.s_bid(lwh2f_bid),
	.s_bresp(lwh2f_bresp),
	.s_bvalid(lwh2f_bvalid),
	.s_bready(lwh2f_bready),
	.s_arid(lwh2f_arid),
	.s_araddr(lwh2f_araddr),
	.s_arlen(lwh2f_arlen),
	.s_arsize(lwh2f_arsize),
	.s_arburst(lwh2f_arburst),
	.s_arlock(lwh2f_arlock),
	.s_arcache(lwh2f_arcache),
	.s_arprot(lwh2f_arprot),
	.s_arvalid(lwh2f_arvalid),
	.s_arready(lwh2f_arready),
	.s_rid(lwh2f_rid),
	.s_rdata(lwh2f_rdata),
	.s_rresp(lwh2f_rresp),
	.s_rlast(lwh2f_rlast),
	.s_rvalid(lwh2f_rvalid),
	.s_rready(lwh2f_rready),
	.mailbox_gp_out(mailbox_gp_out),
	.mailbox_gp_in(mailbox_gp_in),
	.fbcfg_gp_out(fbcfg_gp_out),
	.fbcfg_gp_in(fbcfg_gp_in),
	.led_in(fpga_led_internal),
	.led_out(fpga_led_internal),
	.dipsw_in(fpga_dipsw_pio),
.button_in      (fpga_debounced_buttons),   // [3:0] port <- [1:0] net
// the Amiga UART (16550 side)
.uart_txd       (amiga_uart_txd),
.uart_rxd       (amiga_uart_rxd),
.uart_rts_n     (amiga_uart_rts_n),
.uart_dtr_n     (amiga_uart_dtr_n),
.uart_cts_n     (amiga_uart_cts_n),
.uart_dsr_n     (amiga_uart_dsr_n),
.uart_dcd_n     (amiga_uart_dsr_n),         // DCD follows DSR, as on the DE10
.uart_irq       (amiga_uart_irq),           // unconnected: f2h_irq1_in[0] is the seam's IPL interrupt
// the ALSA player's descriptor (alsa_de25, below the scaler)
.alsa_info      (alsa_info),
.alsa_status    (alsa_status),
// the LPDDR4B window (bm25_lp4b_win, below the scaler) and the info block
.win_read       (lp_win_read),
.win_write      (lp_win_write),
.win_addr       (lp_win_addr),
.win_wdata      (lp_win_wdata),
.win_wstrb      (lp_win_wstrb),
.win_done       (lp_win_done),
.win_rdata      (lp_win_rdata),
.lp4b_base      (lp_own_on_l ? 32'h2400_0000 : fb_base),   // where the HPS reads ascal's buffer now
.fan_dump       (fan_dump),
.fan_status     (fan_status),
.pt_req_tgl     (i2c_pt_req_tgl),
.pt_cmd         (i2c_pt_cmd),
.pt_done_tgl    (i2c_pt_done_tgl),
.pt_result      (i2c_pt_result),
.wd_cfg         (i2c_wd_cfg),
.wd_kick_tgl    (i2c_wd_kick_tgl),
.wd_act0        (i2c_wd_act0),
.wd_act1        (i2c_wd_act1),
.wd_act2        (i2c_wd_act2)
);


//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//  The Emu68 chip seam's transport: HPS h2f AXI4 (128-bit, qsys `h2f`) -> h2f_axi4_to_lite -> the emu's h2f_*
//  AXI4-Lite ports (axi_seam_slave), all on system_clk_100_internal, the clock of hps2fpga. Reset: system_reset_n,
//  released through a 2-FF synchroniser so its deassertion is clean in the 100 MHz domain. Single-beat only.
//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
reg [1:0] seam_rst_sync;
always @(posedge system_clk_100_internal or negedge system_reset_n) begin
    if (!system_reset_n) seam_rst_sync <= 2'b00;
    else                 seam_rst_sync <= {seam_rst_sync[0], 1'b1};
end
assign seam_rstn = seam_rst_sync[1];

h2f_axi4_to_lite #(.LITE_ADDR_WIDTH(26)) u_h2f_axi4_to_lite (   // bit 25 selects the GPU's window
.aclk       (system_clk_100_internal),
.aresetn    (seam_rstn),
.s_awid     (h2f_awid),
.s_awaddr   (h2f_awaddr),
.s_awlen    (h2f_awlen),
.s_awsize   (h2f_awsize),
.s_awburst  (h2f_awburst),
.s_awlock   (h2f_awlock),
.s_awcache  (h2f_awcache),
.s_awprot   (h2f_awprot),
.s_awvalid  (h2f_awvalid),
.s_awready  (h2f_awready),
.s_wdata    (h2f_wdata),
.s_wstrb    (h2f_wstrb),
.s_wlast    (h2f_wlast),
.s_wvalid   (h2f_wvalid),
.s_wready   (h2f_wready),
.s_bid      (h2f_bid),
.s_bresp    (h2f_bresp),
.s_bvalid   (h2f_bvalid),
.s_bready   (h2f_bready),
.s_arid     (h2f_arid),
.s_araddr   (h2f_araddr),
.s_arlen    (h2f_arlen),
.s_arsize   (h2f_arsize),
.s_arburst  (h2f_arburst),
.s_arlock   (h2f_arlock),
.s_arcache  (h2f_arcache),
.s_arprot   (h2f_arprot),
.s_arvalid  (h2f_arvalid),
.s_arready  (h2f_arready),
.s_rid      (h2f_rid),
.s_rdata    (h2f_rdata),
.s_rresp    (h2f_rresp),
.s_rlast    (h2f_rlast),
.s_rvalid   (h2f_rvalid),
.s_rready   (h2f_rready),
.m_awaddr   (h2f_l_awaddr),
.m_awprot   (h2f_l_awprot),
.m_awvalid  (h2f_l_awvalid),
.m_awready  (h2f_l_awready),
.m_wdata    (h2f_l_wdata),
.m_wstrb    (h2f_l_wstrb),
.m_wvalid   (h2f_l_wvalid),
.m_wready   (h2f_l_wready),
.m_bresp    (h2f_l_bresp),
.m_bvalid   (h2f_l_bvalid),
.m_bready   (h2f_l_bready),
.m_araddr   (h2f_l_araddr),
.m_arsize   (h2f_l_arsize),
.m_arprot   (h2f_l_arprot),
.m_arvalid  (h2f_l_arvalid),
.m_arready  (h2f_l_arready),
.m_rdata    (h2f_l_rdata),
.m_rresp    (h2f_l_rresp),
.m_rvalid   (h2f_l_rvalid),
.m_rready   (h2f_l_rready)
);

//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//  The fabric GPU (gpu/bigmig: bm_gpu_top, two RasterIX units, one shared setup engine), from the DE10's BigMig.
//  Its registers: h2f_lite_gpu_demux on the adapter's lite side -- h2f offsets with bit 25 set (PA 0x42000000, 4 KB
//  mirrored over 32 MB) go to the GPU, everything else to the seam (the demux takes 30 bits: the adapter's 26,
//  zero-extended). Its memory: the Avalon port behind its L2 onto the fpga2hps port through bm25_gpu_avl2axi (4 KB
//  splits, Avalon's order kept, the fence waits for the B responses: mem_wr_pending). The GPU, its memory bridge and
//  the fpga2hps port run on clk_gpu, the register port on the h2f's 100 MHz (bm_gpu_top's clk_h / clk_g toggle
//  handshake). Constraints: bm25_gpu.sdc. Reset: the system reset, the HPS's own reset (h2f_reset: an HPS reset
//  stops the GPU's DMA) and the PLL's lock.
//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
h2f_lite_gpu_demux #(.A(30)) u_h2f_gpu_demux (
	.aclk(system_clk_100_internal), .aresetn(seam_rstn),
	.s_awaddr({4'd0, h2f_l_awaddr}), .s_awprot(h2f_l_awprot), .s_awvalid(h2f_l_awvalid), .s_awready(h2f_l_awready),
	.s_wdata(h2f_l_wdata), .s_wstrb(h2f_l_wstrb), .s_wvalid(h2f_l_wvalid), .s_wready(h2f_l_wready),
	.s_bresp(h2f_l_bresp), .s_bvalid(h2f_l_bvalid), .s_bready(h2f_l_bready),
	.s_araddr({4'd0, h2f_l_araddr}), .s_arsize(h2f_l_arsize), .s_arprot(h2f_l_arprot), .s_arvalid(h2f_l_arvalid),
	.s_arready(h2f_l_arready),
	.s_rdata(h2f_l_rdata), .s_rresp(h2f_l_rresp), .s_rvalid(h2f_l_rvalid), .s_rready(h2f_l_rready),
	.m0_awaddr(seam_awaddr), .m0_awprot(seam_awprot), .m0_awvalid(seam_awvalid), .m0_awready(seam_awready),
	.m0_wdata(seam_wdata), .m0_wstrb(seam_wstrb), .m0_wvalid(seam_wvalid), .m0_wready(seam_wready),
	.m0_bresp(seam_bresp), .m0_bvalid(seam_bvalid), .m0_bready(seam_bready),
	.m0_araddr(seam_araddr), .m0_arsize(seam_arsize), .m0_arprot(seam_arprot), .m0_arvalid(seam_arvalid),
	.m0_arready(seam_arready),
	.m0_rdata(seam_rdata), .m0_rresp(seam_rresp), .m0_rvalid(seam_rvalid), .m0_rready(seam_rready),
	.m1_awaddr(gpu_l_awaddr), .m1_awvalid(gpu_l_awvalid), .m1_awready(gpu_l_awready),
	.m1_wdata(gpu_l_wdata), .m1_wvalid(gpu_l_wvalid), .m1_wready(gpu_l_wready),
	.m1_bresp(gpu_l_bresp), .m1_bvalid(gpu_l_bvalid), .m1_bready(gpu_l_bready),
	.m1_araddr(gpu_l_araddr), .m1_arvalid(gpu_l_arvalid), .m1_arready(gpu_l_arready),
	.m1_rdata(gpu_l_rdata), .m1_rresp(gpu_l_rresp), .m1_rvalid(gpu_l_rvalid), .m1_rready(gpu_l_rready));

(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
reg [1:0] gpu_rst_sync;
always @(posedge clk_gpu or negedge system_reset_n) begin
    if (!system_reset_n) gpu_rst_sync <= 2'b00;
    else                 gpu_rst_sync <= {gpu_rst_sync[0], ~hps_h2f_reset & gpu_locked};
end
// the GPU's reset is held for 1024 clk_gpu cycles (5.7 us at 180 MHz, once per core load) after the synchroniser
// releases it: the Hyper-Retimer needs the reset asserted for extra clocks (the fit's Reset Sequence Requirement) or
// retimed registers start in a state the RTL never had. The counter has an asynchronous clear, so the retimer leaves it
// alone.
reg [10:0] gpu_rst_cnt;
always @(posedge clk_gpu or negedge system_reset_n) begin
    if (!system_reset_n)      gpu_rst_cnt <= 11'd0;
    else if (!gpu_rst_sync[1]) gpu_rst_cnt <= 11'd0;
    else if (!gpu_rst_cnt[10]) gpu_rst_cnt <= gpu_rst_cnt + 11'd1;
end
wire gpu_rstn = gpu_rst_cnt[10];

// the texture path: an 8 KB L1 (TexQuadCache) a unit with its tags in block RAM, and deeper run-ahead and read caps:
// TMU fragment FIFO and quad-cache command queue 128 (TMU_FIFO_LG / QC_CMDQ_LG 7), 16 line fills in flight
// (QC_CREDITS), 16 crossbar reads (UNIT_ISSUE), 16 at the adapter (NOUT), an L2 return queue of 32 (L2_RQ_LG 5)
bm_gpu_top #(.N(2), .UC_FILE("gpu/bigmig/bm_setup_ucode.hex"), .LUT_FILE("gpu/bigmig/bm_setup_lut.hex"),
	// LEAN_CNT 2: no RasterIX unit counters
	.LEAN_CNT(2), .SETUP_SHARED(1), .COLOR_SWAP(1), .CACHE_SIZE(8192), .CACHE_TAG_RAM(1),
	.TMU_FIFO_LG(7), .QC_CMDQ_LG(7), .QC_CREDITS(16), .UNIT_ISSUE(16), .NOUT(16), .L2_RQ_LG(5),
	.MEMATTR(1),                                           // MEMATTR: the F2H attributes' select (above)
	.ZSKIP(1)) u_gpu (                                     // the conditional depth write-out (bm_gpu_top)
	.clk_g(clk_gpu), .resetn_g(gpu_rstn), .clk_h(system_clk_100_internal), .resetn_h(seam_rstn),
	.s_awaddr(gpu_l_awaddr), .s_awvalid(gpu_l_awvalid), .s_awready(gpu_l_awready),
	.s_wdata(gpu_l_wdata), .s_wvalid(gpu_l_wvalid), .s_wready(gpu_l_wready),
	.s_bvalid(gpu_l_bvalid), .s_bready(gpu_l_bready), .s_bresp(gpu_l_bresp),
	.s_araddr(gpu_l_araddr), .s_arvalid(gpu_l_arvalid), .s_arready(gpu_l_arready),
	.s_rdata(gpu_l_rdata), .s_rvalid(gpu_l_rvalid), .s_rready(gpu_l_rready), .s_rresp(gpu_l_rresp),
	.avl_address(gpu_avl_address), .avl_burstcount(gpu_avl_burstcount), .avl_waitrequest(gpu_avl_waitrequest),
	.avl_readdata(gpu_avl_readdata), .avl_readdatavalid(gpu_avl_readdatavalid), .avl_read(gpu_avl_read),
	.avl_writedata(gpu_avl_writedata), .avl_byteenable(gpu_avl_byteenable), .avl_write(gpu_avl_write),
	.mem_wr_pending(gpu_mem_wrp), .mem_coh(gpu_mem_coh));

bm25_gpu_avl2axi u_gpu_mem (
	.clk(clk_gpu), .rst_n(gpu_rstn),
	.avs_address(gpu_avl_address), .avs_burstcount(gpu_avl_burstcount), .avs_read(gpu_avl_read),
	.avs_write(gpu_avl_write), .avs_writedata(gpu_avl_writedata), .avs_byteenable(gpu_avl_byteenable),
	.avs_waitrequest(gpu_avl_waitrequest), .avs_readdata(gpu_avl_readdata), .avs_readdatavalid(gpu_avl_readdatavalid),
	.wr_pending(gpu_mem_wrp), .err(),
	// AW / W through bm25_f2h_wr_arb (f2h_g_* readies), B only with the GPU's BID (0)
	.axi_awaddr(f2h_m_awaddr), .axi_awlen(f2h_m_awlen), .axi_awvalid(f2h_m_awvalid), .axi_awready(f2h_g_awready),
	.axi_wdata(f2h_m_wdata), .axi_wstrb(f2h_m_wstrb), .axi_wlast(f2h_m_wlast), .axi_wvalid(f2h_m_wvalid),
	.axi_wready(f2h_g_wready),
	.axi_bresp(f2h_bresp), .axi_bvalid(f2h_bvalid & (f2h_bid == 5'd0)), .axi_bready(),
	.axi_awsize(f2h_m_awsize), .axi_arsize(f2h_m_arsize),
	.axi_araddr(f2h_m_araddr), .axi_arlen(f2h_m_arlen), .axi_arvalid(f2h_m_arvalid), .axi_arready(f2h_arready),
	.axi_rdata(f2h_rdata), .axi_rresp(f2h_rresp), .axi_rlast(f2h_rlast), .axi_rvalid(f2h_rvalid),
	.axi_rready(f2h_m_rready));

// the fpga2hps write channels shared by the GPU's bridge and the chip-RAM mirror (bm25_chipmirror below), one whole
// write (AW + its W beats) at a time, alternating when both wait. Its own reset, in clk_gpu: the port's or the system's.
(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
reg [1:0] cm_rst_m_sync;
always @(posedge clk_gpu or negedge system_reset_n) begin
    if (!system_reset_n) cm_rst_m_sync <= 2'b00;
    else                 cm_rst_m_sync <= {cm_rst_m_sync[0], ~f2h_rst};
end
// held 1024 clocks like the GPU's reset (gpu_rst_cnt): the same clock, the same retiming requirement
reg [10:0] cm_rst_m_cnt;
always @(posedge clk_gpu or negedge system_reset_n) begin
    if (!system_reset_n)        cm_rst_m_cnt <= 11'd0;
    else if (!cm_rst_m_sync[1]) cm_rst_m_cnt <= 11'd0;
    else if (!cm_rst_m_cnt[10]) cm_rst_m_cnt <= cm_rst_m_cnt + 11'd1;
end
wire cm_rst_m = ~cm_rst_m_cnt[10];
bm25_f2h_wr_arb u_f2h_wr_arb (
    .clk(clk_gpu), .rst(cm_rst_m), .g_coh(gpu_mem_coh),
    .g_awaddr(f2h_m_awaddr), .g_awlen(f2h_m_awlen), .g_awsize(f2h_m_awsize), .g_awvalid(f2h_m_awvalid),
    .g_awready(f2h_g_awready),
    .g_wdata(f2h_m_wdata), .g_wstrb(f2h_m_wstrb), .g_wlast(f2h_m_wlast), .g_wvalid(f2h_m_wvalid), .g_wready(f2h_g_wready),
    .c_awaddr(cm_m_awaddr), .c_awvalid(cm_m_awvalid), .c_awready(cm_m_awready),
    .c_wdata(cm_m_wdata), .c_wstrb(cm_m_wstrb), .c_wvalid(cm_m_wvalid), .c_wready(cm_m_wready),
    .awid(f2h_p_awid), .awaddr(f2h_p_awaddr), .awlen(f2h_p_awlen), .awsize(f2h_p_awsize), .awcache(f2h_p_awcache),
    .awdomain(f2h_p_awdomain), .awvalid(f2h_p_awvalid), .awready(f2h_awready),
    .wdata(f2h_p_wdata), .wstrb(f2h_p_wstrb), .wlast(f2h_p_wlast), .wvalid(f2h_p_wvalid), .wready(f2h_wready));

// the board's KEYs for the LW window's button register: debounced (de25/debounce.sv, 1 ms at 100 MHz)
debounce #(.WIDTH(2), .POLARITY("LOW"), .TIMEOUT(10000), .TIMEOUT_WIDTH(32)) debounce_inst
(
	.clk(system_clk_100_internal),
	.reset_n(system_reset_n),
	.data_in(fpga_button_pio),
	.data_out(fpga_debounced_buttons)
);

// the heartbeat LED: ~3 Hz from the 100 MHz bridge clock
always @(posedge system_clk_100_internal or negedge system_reset_n) begin
	if(~system_reset_n) heartbeat_count <= 25'd0;
	else                heartbeat_count <= heartbeat_count + 25'd1;
end

//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//  The HDMI pixel clock and the HPS command transport
//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
wire        vpg_pclk;        // 148.5 MHz: the HDMI pixel clock (1080p50 and 1080p60)
wire        vpg_aclk;        // ~12.27 MHz: the audio clock (I2S MCLK)
wire        v_locked;
wire        hdmi_ready;

// AV_PLL (ip, from CLOCK0_50): the pixel clock and the audio clock
AV_PLL u_AV_PLL
(
	.refclk(CLOCK0_50),
	.rst(~system_reset_n),
	.outclk_0(vpg_pclk),
	.outclk_1(vpg_aclk),
	.locked(v_locked)
);

// MiSTer's HPS command transport (upstream sys_top.v: gp_out / gp_in, io_* and HPS_BUS), on the LW window's mailbox
// words instead of the Cyclone V's general-purpose registers. hps_io (in the emu) drives HPS_BUS[37] io_wait,
// [36] clk_sys, [32] io_wide and [15:0] io_dout; this top drives [45:38] the video timing, [35] io_fpga, [34] io_uio,
// [33] io_strobe and [31:16] io_din. The decode runs on the core's clk_sys.
wire [45:0] HPS_BUS;
wire [31:0] gp_out = mailbox_gp_out;
// the core reset request, as upstream (sys_top.v's reset_req and sysmem.sv's reset_out): Main's gp_out[31:30] (01 =
// hold, 00 -> 10 = release) and the HPS's h2f_reset, synchronised to the 50 MHz domain. Not applied to seam_rstn: an
// AXI slave held in reset under a live master stalls the bridge; the chipset reset already makes the seam answer open bus.
(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
reg [1:0] h2f_rst_sync;
always @(posedge system_clk_50) h2f_rst_sync <= {h2f_rst_sync[0], hps_h2f_reset};

reg  reset_req = 0;
wire core_reset = ~system_reset_n | h2f_rst_sync[1] | reset_req;
always @(posedge system_clk_50) begin
	reg [1:0] resetd, resetd2;
	reg       old_reset;

	//latch the reset
	old_reset <= core_reset;
	if(~old_reset & core_reset) reset_req <= 1;

	//special combination to set/clear the reset
	//preventing of accidental reset control
	if(resetd==1) reset_req <= 1;
	if(resetd==2 && resetd2==0) reset_req <= 0;

	resetd  <= gp_out[31:30];
	resetd2 <= resetd;
end

// what hps_io drives on HPS_BUS
wire        clk_sys = HPS_BUS[36];
wire        io_wait = HPS_BUS[37];
wire        io_wide = HPS_BUS[32];
wire [15:0] io_dout = HPS_BUS[15:0];

// gp_out into clk_sys, two registers deep (as upstream)
reg [31:0] gp_outr;
always @(posedge clk_sys) begin
	reg [31:0] gp_outd;
	gp_outr <= gp_outd;
	gp_outd <= gp_out;
end

// the command word: data, strobe and the three selects (as upstream)
wire [15:0] io_din  = gp_outr[15:0];
wire        io_clk  = gp_outr[17];
wire        io_ss0  = gp_outr[18];
wire        io_ss1  = gp_outr[19];
wire        io_ss2  = gp_outr[20];
wire        io_fpga = ~io_ss1 & io_ss0;
wire        io_uio  = ~io_ss1 & io_ss2;

// strobe and acknowledge (as upstream; vs_wait holds the acknowledge until the next HDMI VS)
reg  io_ack;
reg  rack;
wire io_strobe = ~rack & io_clk;
reg  vs_wait;
always @(posedge clk_sys) begin
	if(~(io_wait | vs_wait) | io_strobe) begin
		rack   <= io_clk;
		io_ack <= rack;
	end
end

//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//  The system commands this top answers on the UIO channel -- upstream sys_top.v's set, decoded on clk_sys:
//    'h20 video mode (8 words; the PLL words after them are not decoded: the HDMI clock is fixed here), 'h30 apply at
//    the next HDMI VS, 'h2A / 'h2B the scaler's polyphase coefficients and filter select (ascal FRAC 8 = 256 phases,
//    Main's N_PHASES), 'h3E the shadow mask, 'h2F the HPS framebuffer (Main's Linux console), 'h26 / 'h39 the audio
//    volume and filter, 'h27 / 'h37 / 'h3A the output height / width limits and the custom aspect ratios.
//  The 'h20, 'h2B, 'h2F, 'h39 and 'h3E command bytes answer upstream's capability values (io_dout_sys, ORed into
//  gp_in with hps_io's own io_dout). Every register has an explicit reset: Agilex 5 ignores Verilog initializers.
//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
// the aspect-ratio words (clk_sys side; quasi-static, read by the window calculator in vpg_pclk as upstream does)
reg [11:0] ar_VSET, ar_HSET;
reg        ar_FREESCALE;
reg [12:0] ar_arc1x, ar_arc1y, ar_arc2x, ar_arc2y;
// audio_out's inputs (volume, mix, filter), as upstream sys_top.v
reg  [4:0] vol_att;
reg  [1:0] vol_boost;
reg  [4:0] acx_att;
reg        aud_areset;
reg [31:0] aflt_rate;
reg [39:0] acx;
reg  [7:0] acx0, acx1, acx2;
reg [23:0] acy0, acy1, acy2;
wire [1:0] core_audio_mix;   // from emu AUDIO_MIX
// the emu's audio (AUDIO_L / AUDIO_R / AUDIO_S, into audio_out_de25 far below), declared above the emu instance, their
// first use (declared later, Quartus Pro makes them implicit nets: Warning 16746)
wire [15:0] core_audio_l, core_audio_r;
wire        core_audio_s;
reg  [11:0] vm_WIDTH,  vm_HFP,  vm_HBP,  vm_HEIGHT, vm_VFP, vm_VBP;
reg  [12:0] vm_HS,     vm_VS;
reg         vm_HDMI_PR, vm_vrr_mode;
// The 'h20 command answer's bit 2 says that bm25_raster's rule 9 (Genlock) is built in: Main offers the Zero Lag
// value "Genlock" only then, and requests it with word 0 bit 13. Upstream answers bits 0-1 (supports_pr /
// supports_vrr); bit 2 is ours. A core without rule 9 answers 3.
localparam integer BM25_GENLOCK = 1;
localparam [15:0] BM25_VIDEO_CAPS = {13'd0, (BM25_GENLOCK != 0), 2'b11};   // bits 0/1 = upstream's, unchanged
wire [1:0]  core_sl;   // VGA_SL from emu (0=off/hq2x, 1=25%, 2=50%, 3=75%), declared before the 'h2B reply that uses it
reg  [15:0] io_dout_sys;
// the scaler's polyphase coefficients ('h2A) and filter select ('h2B)
reg  [11:0] coef_addr;
reg  [9:0]  coef_data;
reg         coef_wr;
reg  [2:0]  scaler_flt;
// the shadow-mask command word ('h3E)
reg  [15:0] shadowmask_data;
reg         shadowmask_wr;
// the shadow mask is enabled only once Main has written one: its registers have no reset (see shadowmask below)
(* preserve *) reg shadowmask_seen;
always @(posedge clk_sys or negedge system_reset_n) begin
    if (!system_reset_n) shadowmask_seen <= 1'b0;
    else if (shadowmask_wr) shadowmask_seen <= 1'b1;
end

// the HPS framebuffer ('h2F: Main's Linux console as ascal's input; upstream's LFB_* words)
reg        lfb_en, lfb_flt;
reg  [5:0] lfb_fmt;
reg [15:0] lfb_base_lo, lfb_base_hi;
reg [11:0] lfb_width, lfb_height, lfb_hmin, lfb_hmax, lfb_vmin, lfb_vmax;
reg [13:0] lfb_stride;

// the core's RTG framebuffer, as the DE10 sys_top.v's fb_* nets: rtg.v's registers (the guest's $B801xx) leave the emu
// through MISTER_FB / MISTER_FB_PALETTE (emu_ports.vh)
wire        fbc_en;
wire  [5:0] fbc_fmt;      // [5] = byteswap
wire [11:0] fbc_width;
wire [11:0] fbc_height;
wire [31:0] fbc_base;     // ABSOLUTE HPS physical address (the DE10's convention)
wire [13:0] fbc_stride;
wire        fbc_pal_clk;
wire  [7:0] fbc_pal_a;
wire [23:0] fbc_pal_d;
wire [23:0] fbc_pal_q;
wire        fbc_pal_wr;
// rtg.v's $B80C00 pointer-sprite word bus (fbc_pal_clk), into rtg_hdmi_osd_sprite below
wire        fbc_spr_wr;
wire  [8:0] fbc_spr_a;
wire [15:0] fbc_spr_d;

always @(posedge clk_sys) begin
    reg  [7:0] vm_cmd;
    reg        vm_has_cmd;
    // 8 bits as upstream: Main's 'h20 burst is 8 mode words + 12 PLL words
    reg  [7:0] vm_cnt;
    reg        vs_d0, vs_d1, vs_d2;

    // one-clock write pulses
    coef_wr       <= 1'b0;
    shadowmask_wr <= 1'b0;

    if (~system_reset_n) begin
        vm_WIDTH    <= 12'd1920;
        vm_HFP      <= 12'd88;
        vm_HS       <= 13'd44;
        vm_HBP      <= 12'd148;
        vm_HEIGHT   <= 12'd1080;
        vm_VFP      <= 12'd4;
        vm_VS       <= 13'd5;
        vm_VBP      <= 12'd36;
        vm_HDMI_PR  <= 1'b0;
        vm_vrr_mode <= 1'b0;
        vs_wait     <= 1'b0;
        vm_has_cmd  <= 1'b0;
        vm_cmd      <= 8'd0;
        vm_cnt      <= 4'd0;
        io_dout_sys <= 16'd0;
        coef_addr       <= 12'd0;
        coef_data       <= 10'd0;
        scaler_flt      <= 3'd0;
        shadowmask_data <= 16'd0;
        lfb_en      <= 1'b0;
        lfb_flt     <= 1'b0;
        lfb_fmt     <= 6'd0;
        lfb_base_lo <= 16'd0;
        lfb_base_hi <= 16'd0;
        lfb_width   <= 12'd0;
        lfb_height  <= 12'd0;
        ar_VSET <= 12'd0; ar_HSET <= 12'd0; ar_FREESCALE <= 1'b0;
        ar_arc1x <= 13'd0; ar_arc1y <= 13'd0; ar_arc2x <= 13'd0; ar_arc2y <= 13'd0;
        vol_att <= 5'b11111; vol_boost <= 2'd0; acx_att <= 5'd0; aud_areset <= 1'b0;
        aflt_rate <= 32'd7056000; acx <= 40'd4258969;
        acx0 <= 8'd3; acx1 <= 8'd3; acx2 <= 8'd1;
        acy0 <= -24'd6216759; acy1 <= 24'd6143386; acy2 <= -24'd2023767;
        lfb_hmin    <= 12'd0;
        lfb_hmax    <= 12'd0;
        lfb_vmin    <= 12'd0;
        lfb_vmax    <= 12'd0;
        lfb_stride  <= 14'd0;
    end
    else if (~io_uio) begin
        vm_has_cmd  <= 1'b0;
        vm_cmd      <= 8'd0;
        io_dout_sys <= 16'd0;
        acx         <= acx >> acx_att;   // apply the loaded gain shift (as upstream)
        acx_att     <= 5'd0;
        aud_areset  <= 1'b0;
    end
    else if (io_strobe) begin
        io_dout_sys <= 16'd0;
        if (~vm_has_cmd) begin
            vm_has_cmd <= 1'b1;
            vm_cmd     <= io_din[7:0];
            vm_cnt     <= 4'd0;
            if (io_din[7:0] == 8'h30) vs_wait <= 1'b1;
            if (io_din[7:0] == 8'h20) io_dout_sys <= BM25_VIDEO_CAPS;   // {Genlock, vrr, pr}
            if (io_din[7:0] == 8'h2B) io_dout_sys <= {9'd0, fbc_en, ((fbc_en | lfb_en) ? 2'b00 : core_sl), 4'h7}; // {fb_en, sl, ADAPTIVE|full-precision|v3 proto}: fb_en = the core's RTG, sl = 0 while a framebuffer is shown
            if (io_din[7:0] == 8'h3E) io_dout_sys <= 16'h1;
            if (io_din[7:0] == 8'h2f) io_dout_sys <= 16'h0001;
            // 'h39: on the command byte, reset the audio-filter coefficients to their defaults, pulse areset and
            // acknowledge (2'b11) so Main streams the 15 coefficient words
            if (io_din[7:0] == 8'h39) begin
                aflt_rate <= 32'd7056000; acx <= 40'd4258969;
                acx0 <= 8'd3; acx1 <= 8'd3; acx2 <= 8'd1;
                acy0 <= -24'd6216759; acy1 <= 24'd6143386; acy2 <= -24'd2023767;
                aud_areset <= 1'b1; io_dout_sys <= 16'b11;
            end
        end
        else begin
            vm_cnt <= vm_cnt + 8'd1;
            if (vm_cmd == 8'h20 && vm_cnt < 4'd8) begin
                case (vm_cnt[2:0])
                    3'd0: {vm_HDMI_PR, vm_vrr_mode, vm_WIDTH} <= {io_din[15:14], io_din[11:0]};
                    3'd1: vm_HFP    <= io_din[11:0];
                    3'd2: vm_HS     <= {io_din[15], io_din[11:0]};
                    3'd3: vm_HBP    <= io_din[11:0];
                    3'd4: vm_HEIGHT <= io_din[11:0];
                    3'd5: vm_VFP    <= io_din[11:0];
                    3'd6: vm_VS     <= {io_din[15], io_din[11:0]};
                    3'd7: vm_VBP    <= io_din[11:0];
                endcase
            end
            // the aspect / scale words: 'h27 the height limit, 'h37 the width limit and free scale, 'h3A the custom ratios
            if (vm_cmd == 8'h27 && vm_cnt == 4'd0) ar_VSET <= io_din[11:0];
            if (vm_cmd == 8'h37 && vm_cnt == 4'd0) {ar_FREESCALE, ar_HSET} <= {io_din[15], io_din[11:0]};
            if (vm_cmd == 8'h3A) begin
                case (vm_cnt[1:0])
                    2'd0: ar_arc1x <= io_din[12:0];
                    2'd1: ar_arc1y <= io_din[12:0];
                    2'd2: ar_arc2x <= io_din[12:0];
                    2'd3: ar_arc2y <= io_din[12:0];
                endcase
            end
            if (vm_cmd == 8'h2A) begin
                if (vm_cnt[0]) {coef_wr, coef_data} <= {1'b1, io_din[9:0]};
                else            coef_addr <= io_din[11:0];
            end
            if (vm_cmd == 8'h2B) scaler_flt <= io_din[2:0];
            // 'h26 the volume attenuation; 'h39 the audio-filter coefficient stream (as upstream)
            if (vm_cmd == 8'h26) vol_att <= io_din[4:0];
            if (vm_cmd == 8'h39) begin
                case (vm_cnt[3:0])
                    4'd0:  {vol_boost, acx_att} <= io_din[6:0];
                    4'd1:  aflt_rate[15:0]  <= io_din;
                    4'd2:  aflt_rate[31:16] <= io_din;
                    4'd3:  acx[15:0]        <= io_din;
                    4'd4:  acx[31:16]       <= io_din;
                    4'd5:  acx[39:32]       <= io_din[7:0];
                    4'd6:  acx0             <= io_din[7:0];
                    4'd7:  acx1             <= io_din[7:0];
                    4'd8:  acx2             <= io_din[7:0];
                    4'd9:  acy0[15:0]       <= io_din;
                    4'd10: acy0[23:16]      <= io_din[7:0];
                    4'd11: acy1[15:0]       <= io_din;
                    4'd12: acy1[23:16]      <= io_din[7:0];
                    4'd13: acy2[15:0]       <= io_din;
                    4'd14: acy2[23:16]      <= io_din[7:0];
                endcase
            end
            if (vm_cmd == 8'h3E) {shadowmask_wr, shadowmask_data} <= {1'b1, io_din};

            if (vm_cmd == 8'h2f && vm_cnt < 4'd10) begin
                case (vm_cnt)
                    4'd0: {lfb_en, lfb_flt, lfb_fmt} <= {io_din[15], io_din[14], io_din[5:0]};
                    4'd1: lfb_base_lo <= io_din[15:0];
                    4'd2: lfb_base_hi <= io_din[15:0];
                    4'd3: lfb_width   <= io_din[11:0];
                    4'd4: lfb_height  <= io_din[11:0];
                    4'd5: lfb_hmin    <= io_din[11:0];
                    4'd6: lfb_hmax    <= io_din[11:0];
                    4'd7: lfb_vmin    <= io_din[11:0];
                    4'd8: lfb_vmax    <= io_din[11:0];
                    4'd9: lfb_stride  <= io_din[13:0];
                endcase
            end
        end
    end

    // 'h30: the acknowledge waits for the next HDMI VS edge (upstream's vs_wait)
    vs_d0 <= HDMI_TX_VS;
    if (vs_d0 == HDMI_TX_VS) vs_d1 <= vs_d0;
    vs_d2 <= vs_d1;
    if (~vs_d2 & vs_d1) vs_wait <= 1'b0;
end

// the HDMI raster (bm25_raster, parsed from the UIO bus itself): the pixel clock is the AV_PLL's fixed 148.5 MHz, so a
// 1920x1080 'h20 burst selects CEA 1080p50 (htotal >= 2420) or 1080p60, judged when the burst ends; other bursts never
// change it. When Main asks for a matched rate (vsync_adjust 1 / 2), one constant raster near CEA whose rate is the
// chipset's own, measured from the core's VS. Switched at the start of an active line; power-up 1080p60.
wire [11:0] rs_htotal, rs_hsstart, rs_hsend, rs_vtotal, rs_vsstart, rs_vsend;
// u_raster's rule 8 (VRR / low latency): with the 'h20 word 0 bit 14 (upstream's vrr_mode) the front porch stretches
// until a trigger phased to the core's frame, and once locked rs_lowlat puts ascal in upstream's single-buffer
// low-lag mode (mode[3] = ~lowlat).
wire        rs_lowlat;
// (u_raster itself sits below core_vs's declaration, after the HDMI OSD select: it reads the core's own VS.)

// the board's KEYs as MiSTer's buttons (gp_in[30:29]: KEY[1] = user, KEY[0] = OSD), debounced on CLOCK0_50 as upstream
// debounces the DE10's
reg btn_user, btn_osd;
always @(posedge CLOCK0_50) begin
    integer    div;
    reg [7:0]  deb_user;
    reg [7:0]  deb_osd;
    div <= div + 1'b1;
    if (div > 100000) div <= 0;
    if (!div) begin
        deb_user <= {deb_user[6:0], ~KEY[1]};
        if (&deb_user) btn_user <= 1'b1;
        if (!deb_user) btn_user <= 1'b0;
        deb_osd  <= {deb_osd[6:0], ~KEY[0]};
        if (&deb_osd) btn_osd <= 1'b1;
        if (!deb_osd) btn_osd <= 1'b0;
    end
end

// gp_in (upstream's layout): the buttons, the ADV7513's interrupt level (registered at the pin), the I/O version (1),
// io_ack, io_wide and the reply word. The LW window gives Main the core magic instead while gp_out[31] is 0.
wire [1:0] io_ver = 2'd1;
(* preserve *) reg hdmi_tx_int_q;
always @(posedge CLOCK2_50) hdmi_tx_int_q <= HDMI_TX_INT;
assign mailbox_gp_in = {1'b0, btn_user, btn_osd, 1'b0, 7'd0, ~hdmi_tx_int_q, io_ver, io_ack, io_wide, io_dout | io_dout_sys};

// the chip-RAM SDRAM belongs to the emu (sdram_ctrl); the board has two chip selects, the second held off
wire core_sdram_ncs;
assign DRAM_CS_n = {1'b1, core_sdram_ncs};

wire [31:0] bm25_rtg_dbg2;   // the RTG scan-out word: Main reads its tag and bit 24 (fbcfg selector 2)

// the fabric-side LPDDR4B EMIF (bank 2A) beside the HPS EMIF: its AXI4 mainband carries ascal's buffer and the LW
// window (the router / arbiter / converter below the scaler); lp_ready = calibrated
bm25_lpddr4b u_lpddr4b (
    .clk(system_clk_100_internal),
    .rst_n(system_reset_n),
    .ready           (lp_ready),
    .s0_awaddr       (lp_awaddr),
    .s0_awlen        (lp_awlen),
    .s0_awvalid      (lp_awvalid),
    .s0_awready      (lp_awready),
    .s0_wdata        (lp_wdata),
    .s0_wstrb        (lp_wstrb),
    .s0_wlast        (lp_wlast),
    .s0_wvalid       (lp_wvalid),
    .s0_wready       (lp_wready),
    .s0_bresp        (lp_bresp),
    .s0_bvalid       (lp_bvalid),
    .s0_bready       (lp_bready),
    .s0_araddr       (lp_araddr),
    .s0_arlen        (lp_arlen),
    .s0_arvalid      (lp_arvalid),
    .s0_arready      (lp_arready),
    .s0_rdata        (lp_rdata),
    .s0_rresp        (lp_rresp),
    .s0_rlast        (lp_rlast),
    .s0_rvalid       (lp_rvalid),
    .s0_rready       (lp_rready),
    .LPDDR4B_REFCLK_p(LPDDR4B_REFCLK_p),
    .LPDDR4B_CS_n    (LPDDR4B_CS_n),
    .LPDDR4B_CA      (LPDDR4B_CA),
    .LPDDR4B_CK      (LPDDR4B_CK),
    .LPDDR4B_CKE     (LPDDR4B_CKE),
    .LPDDR4B_CK_n    (LPDDR4B_CK_n),
    .LPDDR4B_DM      (LPDDR4B_DM),
    .LPDDR4B_DQ      (LPDDR4B_DQ),
    .LPDDR4B_DQS     (LPDDR4B_DQS),
    .LPDDR4B_DQS_n   (LPDDR4B_DQS_n),
    .LPDDR4B_RESET_n (LPDDR4B_RESET_n),
    .LPDDR4B_RZQ     (LPDDR4B_RZQ)
);

// the fbcfg read-back: selector 2, the RTG scan-out word Main reads; 0 for every other selector
assign fbcfg_gp_in = (fbcfg_gp_out[3:0] == 4'd2) ? bm25_rtg_dbg2 : 32'd0;

// what this top drives on HPS_BUS: the video timing hps_io's video_calc measures, the selects, the strobe and the data
assign HPS_BUS[45:38] = {core_f1, ascal_vs, system_clk_100_internal, core_clk_video,
                          core_ce_pix, core_de, core_hs, core_vs};
assign HPS_BUS[35]    = io_fpga;
assign HPS_BUS[34]    = io_uio;
assign HPS_BUS[33]    = io_strobe;
assign HPS_BUS[31:16] = io_din;

// the OSD's select on the UIO channel (as upstream: io_ss1 & ~io_ss0)
wire io_osd_hdmi = io_ss1 & ~io_ss0;

wire        core_clk_video, core_ce_pix, core_de, core_vs;
wire [7:0]  core_r, core_g, core_b;
wire        core_f1;               // the core's interlace field flag -> ascal i_fl (Minimig's interlaced modes)

// the HDMI raster, below core_vs's declaration. A matched raster keeps vtotal 1125 and trims htotal only (htotal >= 2200);
// `define BM25_RASTER_VSEARCH searches vtotal 1122..1135 instead.
bm25_raster #(.LINEFIT(BM25_GENLOCK)) u_raster (
    .clk_s     (clk_sys),
    .rst_s     (~system_reset_n),
    .io_uio    (io_uio),
    .io_strobe(io_strobe),
    .io_din(io_din),
    .clk_p     (vpg_pclk),
    .rst_p     (~system_reset_n),
    .vs_out    (ascal_vs),
    .de_out    (ascal_de),
    .vin       (core_vs),        // the chipset's own frame: the matched raster's rate
    .htotal    (rs_htotal),
    .hsstart   (rs_hsstart),
    .hsend     (rs_hsend),
    .vtotal    (rs_vtotal),
    .vsstart   (rs_vsstart),
    .vsend     (rs_vsend),
    .din       (core_de),        // rule 8: the core's own DE (the input image's lines)
    .brd_out   (ascal_brd),      // rule 8: ascal's border flag (the output image = o_de & ~o_brd)
    .lowlat    (rs_lowlat)       // rule 8 c: -> ascal mode[3]
);

//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
// The aspect-ratio window calculator: upstream sys_top.v's FSM, on vpg_pclk, against the fixed 1920x1080 output raster
// (AR_DISP_W / AR_DISP_H). Keep its non-blocking state updates: with blocking ones the divider wait-states never wait.
// An explicit asynchronous reset (Agilex 5 ignores initializers) starts it at full screen. The LFB branch of state 0
// is omitted: the LFB mux sits at ascal's ports.
localparam [11:0] AR_DISP_W = 12'd1920;
localparam [11:0] AR_DISP_H = 12'd1080;
wire [12:0] ar_ARX, ar_ARY;
reg  ar_md_start;
wire ar_md_busy;
reg  [11:0] ar_md_mul1, ar_md_mul2, ar_md_div;
wire [11:0] ar_md_res;
sys_umuldiv #(12,12,12) ar_muldiv
(
    .clk(vpg_pclk), .start(ar_md_start), .busy(ar_md_busy),
    .mul1(ar_md_mul1), .mul2(ar_md_mul2), .div(ar_md_div), .result(ar_md_res)
);
reg [11:0] win_hmin, win_hmax, win_vmin, win_vmax;
reg [11:0] ar_hdmi_height, ar_hdmi_width;
reg [11:0] ar_arx, ar_ary;
reg        ar_arxy;
always @(posedge vpg_pclk or negedge system_reset_n) begin
    reg [11:0] hmini,hmaxi,vmini,vmaxi;
    reg [11:0] wcalc,videow;
    reg [11:0] hcalc,videoh;
    reg  [2:0] state;
    if (!system_reset_n) begin
        win_hmin <= 12'd0; win_hmax <= 12'd1919;
        win_vmin <= 12'd0; win_vmax <= 12'd1079;
        hmini = 12'd0; hmaxi = 12'd1919; vmini = 12'd0; vmaxi = 12'd1079;
        state = 3'd0; ar_md_start <= 1'b0;
        ar_arx <= 12'd0; ar_ary <= 12'd0; ar_arxy <= 1'b0;
        ar_hdmi_height <= 12'd1080; ar_hdmi_width <= 12'd1920;
    end
    else begin
        // upstream's VSET / HSET limits ('h27 / 'h37: vscale_mode's multiples of the native height, vscale_border)
        // inside the fixed raster; 0 = the full raster. Not under the RTG (fbc_en): its 1920x1080 surface keeps it.
        ar_hdmi_height <= (!fbc_en && ar_VSET && (ar_VSET < AR_DISP_H)) ? ar_VSET : AR_DISP_H;
        ar_hdmi_width  <= (!fbc_en && ar_HSET && (ar_HSET < AR_DISP_W)) ? ar_HSET : AR_DISP_W;

        if (!ar_ARY) begin
            if (ar_ARX == 1) begin
                ar_arx  <= ar_arc1x[11:0];
                ar_ary  <= ar_arc1y[11:0];
                ar_arxy <= ar_arc1x[12] | ar_arc1y[12];
            end
            else if (ar_ARX == 2) begin
                ar_arx  <= ar_arc2x[11:0];
                ar_ary  <= ar_arc2y[11:0];
                ar_arxy <= ar_arc2x[12] | ar_arc2y[12];
            end
            else begin
                ar_arx  <= 0;
                ar_ary  <= 0;
                ar_arxy <= 0;
            end
        end
        else begin
            ar_arx  <= ar_ARX[11:0];
            ar_ary  <= ar_ARY[11:0];
            ar_arxy <= ar_ARX[12] | ar_ARY[12];
        end

        ar_md_start <= 0;
        state <= state + 1'd1;
        case(state)
            0: if (ar_FREESCALE || !ar_arx || !ar_ary) begin
                    wcalc <= ar_hdmi_width;
                    hcalc <= ar_hdmi_height;
                    state <= 6;
                end
                else if (ar_arxy) begin
                    wcalc <= ar_arx;
                    hcalc <= ar_ary;
                    state <= 6;
                end

            1: begin
                    ar_md_mul1 <= ar_hdmi_height;
                    ar_md_mul2 <= ar_arx;
                    ar_md_div  <= ar_ary;
                    ar_md_start<= 1;
                end
            2: begin
                    wcalc <= ar_md_res;
                    if (ar_md_start | ar_md_busy) state <= 2;
                end

            3: begin
                    ar_md_mul1 <= ar_hdmi_width;
                    ar_md_mul2 <= ar_ary;
                    ar_md_div  <= ar_arx;
                    ar_md_start<= 1;
                end
            4: begin
                    hcalc <= ar_md_res;
                    if (ar_md_start | ar_md_busy) state <= 4;
                end

            6: begin
                    videow <= (wcalc > ar_hdmi_width)  ? ar_hdmi_width : wcalc[11:0];
                    videoh <= (hcalc > ar_hdmi_height) ? ar_hdmi_height : hcalc[11:0];
                end

            7: begin
                    hmini <= ((AR_DISP_W - videow)>>1);
                    hmaxi <= ((AR_DISP_W - videow)>>1) + videow - 1'd1;
                    vmini <= ((AR_DISP_H - videoh)>>1);
                    vmaxi <= ((AR_DISP_H - videoh)>>1) + videoh - 1'd1;
                end
        endcase

        win_hmin <= hmini;
        win_hmax <= hmaxi;
        win_vmin <= vmini;
        win_vmax <= vmaxi;
    end
end


// ---------------------------------------------------------------------------
// degenerate-window guard between the calculator and ascal: ascal's contract is 0 <= hmin < hmax < hdisp and its ports
// are sampled <ASYNC>; a reversed window wraps its size arithmetic and floods the memory port. Any violation, a
// transient CDC glitch included, lands on full screen.
reg [11:0] safe_hmin, safe_hmax, safe_vmin, safe_vmax;
always @(posedge vpg_pclk or negedge system_reset_n) begin
    if (!system_reset_n) begin
        safe_hmin <= 12'd0; safe_hmax <= 12'd1919;
        safe_vmin <= 12'd0; safe_vmax <= 12'd1079;
    end
    else if ((win_hmax > win_hmin) && (win_vmax > win_vmin)
             && (win_hmax < AR_DISP_W) && (win_vmax < AR_DISP_H)) begin
        safe_hmin <= win_hmin; safe_hmax <= win_hmax;
        safe_vmin <= win_vmin; safe_vmax <= win_vmax;
    end
    else begin
        safe_hmin <= 12'd0;    safe_hmax <= 12'd1919;
        safe_vmin <= 12'd0;    safe_vmax <= 12'd1079;
    end
end

emu u_emu (
    .CLK_50M(CLOCK0_50),
    .RESET          (core_reset),
    .HPS_BUS(HPS_BUS),

    .CLK_VIDEO(core_clk_video),
    .CE_PIXEL(core_ce_pix),
    .VIDEO_ARX      (ar_ARX),
    .VIDEO_ARY      (ar_ARY),
    .VGA_R(core_r),
    .VGA_G(core_g),
    .VGA_B(core_b),
    .VGA_HS(core_hs),
    .VGA_VS(core_vs),
    .VGA_DE(core_de),
    .VGA_F1(core_f1),
    .VGA_SL         (core_sl),  // CRT scanline intensity -> scanlines stage
    .VGA_SCALER(),
    .VGA_DISABLE(),
    .HDMI_WIDTH(12'd1920),
    .HDMI_HEIGHT(12'd1080),
    .HDMI_FREEZE(),
    .HDMI_BLACKOUT(),
    .HDMI_BOB_DEINT(),
    // rtg.v's framebuffer. FB_VBL / FB_LL are tied 0 (no flip on the output's vblank, no low-lag mode); the sprite bus
    // (the RTG pointer) feeds the HDMI overlay.
    .FB_EN          (fbc_en),
    .FB_FORMAT      (fbc_fmt),
    .FB_WIDTH       (fbc_width),
    .FB_HEIGHT      (fbc_height),
    .FB_BASE        (fbc_base),
    .FB_STRIDE      (fbc_stride),
    .FB_VBL         (1'b0),
    .FB_LL          (1'b0),
    .FB_FORCE_BLANK (),
    .FB_PAL_CLK     (fbc_pal_clk),
    .FB_PAL_ADDR    (fbc_pal_a),
    .FB_PAL_DOUT    (fbc_pal_d),
    .FB_PAL_DIN     (fbc_pal_q),
    .FB_PAL_WR      (fbc_pal_wr),
    .FB_SPRITE_WR   (fbc_spr_wr),
    .FB_SPRITE_ADDR (fbc_spr_a),
    .FB_SPRITE_DOUT (fbc_spr_d),
    .LED_USER(),
    .LED_POWER(),
    .LED_DISK(),
    .BUTTONS(),
    .CLK_AUDIO(CLOCK2_50),
    .AUDIO_L(core_audio_l),
    .AUDIO_R(core_audio_r),
    .AUDIO_S(core_audio_s),
    .AUDIO_MIX      (core_audio_mix),
    .ADC_BUS(),
    .SD_SCK(),
    .SD_MOSI(),
    .SD_MISO(1'b1),
    .SD_CS(),
    .SD_CD(1'b1),
    // no ram2 (the guest's FastRAM is Emu68's): the inputs read as an idle, never-ready port; the outputs carry
    // sdram_ctrl's commit tap to bm25_chipmirror (emu_bigmig.sv has the format)
    .DDRAM_CLK      (cm_clk),
    .DDRAM_BUSY(1'b0),
    .DDRAM_BURSTCNT (cm_lvl),
    .DDRAM_ADDR     (cm_addr),
    .DDRAM_DOUT(64'd0),
    .DDRAM_DOUT_READY(1'b0),
    .DDRAM_RD(),
    .DDRAM_DIN      (cm_din),
    .DDRAM_BE       (cm_be),
    .DDRAM_WE       (cm_we),
    .SDRAM_CLK(DRAM_CLK),
    .SDRAM_CKE(DRAM_CKE),
    .SDRAM_A(DRAM_ADDR),
    .SDRAM_BA(DRAM_BA),
    .SDRAM_DQ(DRAM_DQ),
    .SDRAM_DQML(DRAM_LDQM),
    .SDRAM_DQMH(DRAM_UDQM),
    .SDRAM_nCS      (core_sdram_ncs),   // -> {1'b1, core_sdram_ncs} on DRAM_CS_n
    .SDRAM_nCAS(DRAM_CAS_n),
    .SDRAM_nRAS(DRAM_RAS_n),
    .SDRAM_nWE(DRAM_WE_n),
    // the Amiga UART <-> de25_lw_regs' 16550 (cross-wired as the DE10's sys_top.v)
    .UART_CTS       (amiga_uart_rts_n),
    .UART_RTS       (amiga_uart_cts_n),
    .UART_RXD       (amiga_uart_txd),
    .UART_TXD       (amiga_uart_rxd),
    .UART_DTR       (amiga_uart_dsr_n),
    .UART_DSR       (amiga_uart_dtr_n),
    .USER_IN(7'h7F),
    .USER_OUT(),
    .OSD_STATUS(1'b0)
    // the Emu68 chip seam (emu_ports.vh), from h2f_axi4_to_lite
    ,
    .h2f_aclk       (system_clk_100_internal),
    .h2f_arstn      (seam_rstn),
    .h2f_awaddr     (seam_awaddr),
    .h2f_awprot     (seam_awprot),
    .h2f_awvalid    (seam_awvalid),
    .h2f_awready    (seam_awready),
    .h2f_wdata      (seam_wdata),
    .h2f_wstrb      (seam_wstrb),
    .h2f_wvalid     (seam_wvalid),
    .h2f_wready     (seam_wready),
    .h2f_bresp      (seam_bresp),
    .h2f_bvalid     (seam_bvalid),
    .h2f_bready     (seam_bready),
    // the read channel through u_vsphase (sx_*), which answers the scan-out readback's page
    .h2f_araddr     (sx_araddr),
    .h2f_arsize     (sx_arsize),
    .h2f_arprot     (sx_arprot),
    .h2f_arvalid    (sx_arvalid),
    .h2f_arready    (sx_arready),
    .h2f_rdata      (sx_rdata),
    .h2f_rresp      (sx_rresp),
    .h2f_rvalid     (sx_rvalid),
    .h2f_rready     (sx_rready),
    .h2f_ipl_irq    (seam_ipl_irq)     // -> soc_inst.f2h_irq1_in_irq[0]
);

// upstream's scanlines stage between the core's video and the scaler: it delays data and ce by 3 cycles, so ascal's
// i_ce comes from sl_ce; transparent when core_sl == 0
wire [23:0] sl_dout;
wire        sl_de, sl_vs, sl_hs, sl_ce;
scanlines #(0) u_scanlines (
    .clk       (core_clk_video),
    .scanlines (core_sl),
    .din({core_r, core_g, core_b}),
    .hs_in(core_hs),
    .vs_in(core_vs),
    .de_in(core_de),
    .ce_in     (core_ce_pix),
    .dout      (sl_dout),
    .hs_out    (sl_hs),
    .vs_out    (sl_vs),
    .de_out    (sl_de),
    .ce_out    (sl_ce)
);

//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//  The scaler (ascal) and what feeds it
//  ascal scales the core's picture to the 1920x1080 raster, buffering it in memory (RAMBASE 0: 0-based addresses,
//  16-byte units; fb_base is added on the HPS side). In framebuffer mode it shows a surface instead: Main's Linux
//  console (the 'h2F words) or the core's RTG card. Main sends absolute HPS addresses, so a surface's base becomes
//  an offset from fb_base, and a surface that is not wholly inside ascal's reach, arrives before mister-fb has set
//  the scaler up (fb_valid) or has a zero size is refused: ascal then shows the core's video, never a wild DMA.
//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
wire [31:0] lfb_base_abs     = {lfb_base_hi, lfb_base_lo};
wire        lfb_no_underflow = fb_valid && (lfb_base_abs >= fb_base);
wire [31:0] lfb_offset       = lfb_base_abs - fb_base;
wire        lfb_dims_nonzero = |lfb_width && |lfb_height && |lfb_stride;
// the span check uses stride x height: never smaller than the real extent
wire [39:0] lfb_span_bytes   = lfb_stride * lfb_height;
wire [39:0] lfb_last_byte    = {8'd0, lfb_offset} + lfb_span_bytes;
wire        lfb_in_window    = lfb_last_byte <= 40'h2000_0000; // N_AW=25 -> 512 MiB reach
wire        lfb_valid_range  = lfb_no_underflow && lfb_dims_nonzero && lfb_in_window;
wire        lfb_ena_eff      = lfb_en && lfb_valid_range;

// the core's RTG framebuffer, as the DE10 sys_top.v's FB mux: Main's console LFB wins, else the core's (rtg.v's
// registers, written by the Emu68 firmware's ZZ9000 model). rtg.v holds an absolute HPS physical address; ascal gets
// fbc_base - fb_base after the LFB's fail-safe (fbcfg programmed, no underflow, a non-zero size, the whole surface
// inside ascal's 512 MiB reach). FB_STRIDE 0 means "the width rounded up to 256 bytes" (emu_ports.vh): the check then
// takes the largest such line, 16 KiB. Registered on clk_sys, so ascal samples steady registers, never a mux in transition.
wire        fbc_no_underflow = fb_valid && (fbc_base >= fb_base);
wire [31:0] fbc_offset       = fbc_base - fb_base;      // meaningful only if fbc_no_underflow
wire        fbc_dims_nonzero = |fbc_width && |fbc_height;
wire [14:0] fbc_stride_eff   = |fbc_stride ? {1'b0, fbc_stride} : 15'h4000;
wire [39:0] fbc_span_bytes   = fbc_stride_eff * fbc_height;
wire [39:0] fbc_last_byte    = {8'd0, fbc_offset} + fbc_span_bytes;
wire        fbc_in_window    = fbc_last_byte <= 40'h2000_0000;
wire        fbc_ena_eff      = fbc_en && fbc_no_underflow && fbc_dims_nonzero && fbc_in_window;

reg        fbm_en;
reg  [5:0] fbm_fmt;
reg [11:0] fbm_width, fbm_height;
reg [31:0] fbm_base;
reg [13:0] fbm_stride;
reg        fbc_shown;   // the core's RTG is what ascal shows (the LFB wins below): the HDMI pointer's gate
// the same choice as an absolute base and its source (0 none, 1 the core's RTG, 2 Main's LFB), for u_vsphase's
// readback; fbm_base reaches ascal through u_vsphase (staged in avl_clk, held at the VS edge)
reg [31:0] fbm_abs;
reg  [1:0] fbm_src;
always @(posedge clk_sys) begin
    fbm_en <= lfb_ena_eff | fbc_ena_eff;
    fbc_shown <= fbc_ena_eff & ~lfb_ena_eff;
    if (lfb_ena_eff) begin
        fbm_fmt    <= lfb_fmt;
        fbm_width  <= lfb_width;
        fbm_height <= lfb_height;
        fbm_base   <= lfb_offset;
        fbm_stride <= lfb_stride;
        fbm_abs    <= lfb_base_abs;
        fbm_src    <= 2'd2;
    end
    else if (fbc_ena_eff) begin
        fbm_fmt    <= fbc_fmt;
        fbm_width  <= fbc_width;
        fbm_height <= fbc_height;
        fbm_base   <= fbc_offset;
        fbm_stride <= fbc_stride;
        fbm_abs    <= fbc_base;
        fbm_src    <= 2'd1;
    end
    else begin                          // ascal's core-video mode
        fbm_fmt    <= 6'b000100;
        fbm_width  <= 12'd0;
        fbm_height <= 12'd0;
        fbm_base   <= 32'h0000_0000;
        fbm_stride <= 14'd0;
        fbm_abs    <= 32'h0000_0000;
        fbm_src    <= 2'd0;
    end
end

// our ascal.vhd generics (default false = upstream's behaviour):
//   ACK_CNT   crosses the burst data ack as a 2-bit Gray count, so an o_clk gap cannot cancel two acks;
//   READ_HEAL re-zeroes stuck read bookkeeping at the idle point once a whole line has passed with nothing moving;
//   FS_LATCH  keeps a frame start the read FSM could not take on its line pending until the next sHSYNC;
//   HS_PEND   counts the output line starts, so a read that outlasts two line periods does not lose one.
// Quartus Pro maps a VHDL boolean generic from Verilog through an integer: pass 0 / 1, not a string.
ascal #(
    .ACK_CNT  (1),
    .READ_HEAL(1),
    .FS_LATCH (1),
    .HS_PEND  (1),
    .MASK(8'hFF),
    .FRAC(8),
    .RAMBASE(32'h0000_0000),
    .RAMSIZE  (32'h0080_0000),     // 8 MB a buffer: the triple buffer (mode[3]) is 3 x 8 MB inside the 32 MB that
                                   // bm25_ascal_route sends to LPDDR4B (or, with LPDDR4B down, the block at fb_base)
    .N_DW(128),
    .N_AW     (25),                // 25-bit word addr (16 B units) = 512 MB reach
    .OHRES(2048),
    .IHRES(2048)
) u_ascal (
    // --- input video (the core's, through the scanlines stage; the OSD is after the scaler) ---
    .i_r       (sl_dout[23:16]),
    .i_g       (sl_dout[15:8]),
    .i_b       (sl_dout[7:0]),
    .i_hs      (sl_hs),
    .i_vs      (sl_vs),
    .i_fl(core_f1),
    .i_de      (sl_de),
    .i_ce      (sl_ce),      // scanlines-delayed ce, aligned with sl_dout (both 3 cycles late)
    .i_clk(core_clk_video),

    // --- output (the HDMI raster, vpg_pclk) ---
    .o_r(ascal_r),
    .o_g(ascal_g),
    .o_b(ascal_b),
    .o_hs(ascal_hs),
    .o_vs(ascal_vs),
    .o_de(ascal_de),
    .o_vbl(),
    .o_brd(ascal_brd),
    .o_ce(1'b1),
    .o_clk(vpg_pclk),
    .o_border(24'h000000),

    // --- framebuffer mode: Main's console (lfb_*) or the core's RTG (fbc_*), the fbm_* registers above;
    //     core-video scaler mode when neither is on ---
    .o_fb_ena    (fbm_en),
    .o_fb_hsize  (fbm_width),
    .o_fb_vsize  (fbm_height),
    .o_fb_format (fbm_fmt),
    .o_fb_base   (vsp_fb_base),     // fbm_base staged in avl_clk, held at the VS edge (u_vsphase)
    .o_fb_stride (fbm_stride),

    // --- palette: pal1 (Main's LFB palette) unused; pal2 = the core's 8-bit RTG palette, selected by fb_en ---
    .pal1_clk(1'b0),
    .pal1_dw(48'd0),
    .pal1_dr(),
    .pal1_a(7'd0),
    .pal1_wr(1'b0),
    .pal_n     (fbc_en),
    .pal2_clk  (fbc_pal_clk),
    .pal2_dw   (fbc_pal_d),
    .pal2_dr   (fbc_pal_q),
    .pal2_a    (fbc_pal_a),
    .pal2_wr   (fbc_pal_wr),

    .o_lltune(),

    // --- input window: automatic ---
    .iauto(1'b1),
    .himin(12'd0),
    .himax(12'd0),
    .vimin(12'd0),
    .vimax(12'd0),
    .i_hdmax(),
    .i_vdmax(),

    // --- output timing and mode ---
    .run(1'b1),
    .freeze(1'b0),
    // mode: [3] = upstream's ~lowlat; lowlat is 0 -- triple buffering -- while the output free-runs at the raster's
    // rate, where a single buffer would tear (framebuffer mode reads its surface directly). [2] = the polyphase
    // filter: Main's console's filter bit, as upstream; else the filter select, for the core's RTG only up to 480
    // lines (as the DE10).
    // u_raster raises lowlat only while its rule 8 (VRR) or rule 9 (Genlock) holds the output phase-locked to the
    // core's frame: the condition under which upstream's single buffer is safe.
    .mode      (lfb_ena_eff ? {~rs_lowlat, lfb_flt, 2'b00} : {~rs_lowlat, ((~fbc_ena_eff | (fbc_height <= 12'd480)) & |scaler_flt), 2'b00}),
    .bob_deint(1'b0),
    // the raster in force (u_raster, vpg_pclk = o_clk): CEA 1080p50 / 1080p60, or the raster matched to the chipset
    .htotal    (rs_htotal),
    .hsstart   (rs_hsstart),
    .hsend     (rs_hsend),
    .hdisp(12'd1920),
    // the output window: Main's console rectangle, else the aspect-ratio window
    .hmin      (lfb_ena_eff ? lfb_hmin : safe_hmin),
    .hmax      (lfb_ena_eff ? lfb_hmax : safe_hmax),
    .vtotal    (rs_vtotal),
    .vsstart   (rs_vsstart),
    .vsend     (rs_vsend),
    .vdisp(12'd1080),
    .vmin      (lfb_ena_eff ? lfb_vmin : safe_vmin),
    .vmax      (lfb_ena_eff ? lfb_vmax : safe_vmax),
    // ascal's own VRR stays off: it cuts the porch at the INPUT's VS, a frame too late for a single buffer; u_raster's
    // rule 8 cuts it through vtotal / vsstart / vsend at the phase a single buffer needs.
    .vrr(1'b0),
    .vrrmax(12'd1080 + 12'd36 + 12'd5 + 12'd1),
    .swblack(1'b0),
    .format(2'b01),

    // --- polyphase coefficients ('h2A), on clk_sys as upstream ---
    .poly_clk  (clk_sys),
    .poly_dw   (coef_data),
    .poly_a    (coef_addr),
    .poly_wr   (coef_wr),

    // --- Avalon master -> bm25_ascal_route: its own buffer -> the fabric LPDDR4B; the rest -> de25_fbram_alsa
    //     -> fb_ram -> HPS LPDDR4 ---
    .avl_clk(system_clk_100_internal),
    .avl_waitrequest   (ascal_avl_waitrequest),
    .avl_readdata      (ascal_avl_readdata),
    .avl_readdatavalid (ascal_avl_readdatavalid),
    .avl_burstcount(avl_burstcount),
    .avl_writedata     (ascal_avl_writedata),
    .avl_address(avl_address),
    .avl_write         (ascal_avl_write),
    .avl_read          (ascal_avl_read),
    .avl_byteenable    (ascal_avl_byteenable),

    // ascal's reset: held until mister-fb has set the scaler up (fb_valid) and through a core reset request
    // (asc_rst_sync below, a register in avl_clk's domain)
    .reset_na  (asc_rst_n),
    .o_avl_fb_ena     (ascal_dbg_avl_fb_ena),   // ascal's framebuffer-mode flag on its Avalon side
    // set when the read offsets are the framebuffer's (ascal copied o_fb_base at the VS edge), aligned with
    // avl_address; the router steers reads by it (bm25_ascal_route .fb_rd)
    .o_avl_fb_rd      (ascal_avl_fb_rd)
);

// ascal's 16-byte address back to a byte offset (fb_base is added on the HPS side)
wire [28:0] fb_byteoff   = {avl_address, 4'b0000};        // 29 bits, N_AW 25

// ascal's buffer on the fabric LPDDR4B: ascal's own triple buffer (offsets 0..32 MB) goes to LPDDR4B once its EMIF has
// calibrated (lp_ready); framebuffer reads stay on fb_ram, as does everything while LPDDR4B is down.
//   asc_rst_sync: ascal's reset_na through a 2-FF synchroniser in avl_clk's domain (the first flop cut in
//     bigmig_core.sdc), so ascal and the router see one clean reset and agree on every command around it;
//   bm25_ascal_route: the split; bm25_lp4b_arb: ascal + the LW window (LW 0x2400_0000, bm25_lp4b_win) onto
//     bm25_avl2axi256 -> the EMIF's 256-bit AXI4.
(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
reg [1:0] asc_rst_sync;
always @(posedge system_clk_100_internal)
    asc_rst_sync <= {asc_rst_sync[0], system_reset_n & fb_valid & ~reset_req};
assign asc_rst_n = asc_rst_sync[1];

// reads are steered by mode, not by offset: ascal's Avalon side says when a read is a framebuffer's (o_avl_fb_rd), and
// those go to HPS DDR wherever the surface sits. Writes are always ascal's own buffer and are steered by offset
// (LPDDR4B, or the block at fb_base while LPDDR4B is down).
// (ascal_avl_fb_rd is declared with the nets above u_ascal, its first use: Quartus Pro Warning 16746)
bm25_ascal_route u_ascal_route (
    .clk(system_clk_100_internal),
    .rst_n           (seam_rstn),
    .lp_ready        (lp_ready),
    .a_rst_n         (asc_rst_n),
    .fb_rd           (ascal_avl_fb_rd),
    .a_byteoff       (fb_byteoff),
    .a_burstcount    (avl_burstcount[4:0]),     // ascal BLEN = 256/128*8 = 16
    .a_read          (ascal_avl_read),
    .a_write         (ascal_avl_write),
    .a_writedata     (ascal_avl_writedata),
    .a_byteenable    (ascal_avl_byteenable),
    .a_waitrequest   (ascal_avl_waitrequest),
    .a_readdata      (ascal_avl_readdata),
    .a_readdatavalid (ascal_avl_readdatavalid),
    .l_address       (lp_a_address),
    .l_burstcount    (lp_a_burstcount),
    .l_read          (lp_a_read),
    .l_write         (lp_a_write),
    .l_writedata     (lp_a_writedata),
    .l_byteenable    (lp_a_byteenable),
    .l_waitrequest   (lp_a_waitrequest),
    .l_readdata      (lp_readdata),
    .l_readdatavalid (lp_a_readdatavalid),
    .h_byteoff       (rt_h_byteoff),
    .h_burstcount    (pf_u_burstcount),         // fb_ram burstcount is 5-bit (max 16 beats)
    .h_read          (pf_u_read),
    .h_write         (pf_u_write),
    .h_writedata     (pf_u_writedata),
    .h_byteenable    (pf_u_byteenable),
    .h_waitrequest   (pf_u_waitrequest),
    .h_readdata      (pf_u_readdata),           // through bm25_fb_prefetch
    .h_readdatavalid (pf_u_readdatavalid),
    .own_on_l        (lp_own_on_l)
);

// the chip-RAM read mirror in HPS DDR: sdram_ctrl's commit tap (the emu's DDRAM_* ports, on DDRAM_CLK) -> bm25_chipmirror
// -> the fpga2hps port (u_f2h_wr_arb, AWID 1) into a 2 MB mirror the firmware maps Normal non-cacheable. Its control
// page is seam offset 0x401000 (PA 0x40401000); its fence holds the seam's DMACONR / INTREQR / IPL reads until every
// earlier commit has landed. Off (CTRL.enable 0, the reset): no write reaches the port and no read waits.
(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
reg [1:0] cm_rst_w_sync;
always @(posedge cm_clk or negedge system_reset_n) begin
    if (!system_reset_n) cm_rst_w_sync <= 2'b00;
    else                 cm_rst_w_sync <= {cm_rst_w_sync[0], 1'b1};
end
bm25_chipmirror u_chipmirror (
    .clk_w     (cm_clk),
    .rst_w     (~cm_rst_w_sync[1]),
    .t_wr      (cm_we),
    .t_cpu     (cm_addr[28]),
    .t_addr    (cm_addr[23:0]),
    .t_dat     (cm_din[15:0]),
    .t_be      (cm_be[1:0]),
    .t_lvl     (cm_lvl[3:0]),
    .clk_m     (clk_gpu),
    .rst_m     (cm_rst_m),
    .m_awvalid (cm_m_awvalid),
    .m_awaddr  (cm_m_awaddr),
    .m_awready (cm_m_awready),
    .m_wvalid  (cm_m_wvalid),
    .m_wdata   (cm_m_wdata),
    .m_wstrb   (cm_m_wstrb),
    .m_wready  (cm_m_wready),
    .m_bvalid  (f2h_bvalid & (f2h_bid == 5'd1)),
    .m_bresp   (f2h_bresp),
    .clk_a     (system_clk_100_internal),
    .rst_a     (~seam_rstn),
    .s_araddr  (seam_araddr),
    .s_arsize  (seam_arsize),
    .s_arprot  (seam_arprot),
    .s_arvalid (seam_arvalid),
    .s_arready (seam_arready),
    .s_rdata   (seam_rdata),
    .s_rresp   (seam_rresp),
    .s_rvalid  (seam_rvalid),
    .s_rready  (seam_rready),
    .d_araddr  (cm_araddr),
    .d_arsize  (cm_arsize),
    .d_arprot  (cm_arprot),
    .d_arvalid (cm_arvalid),
    .d_arready (cm_arready),
    .d_rdata   (cm_rdata),
    .d_rresp   (cm_rresp),
    .d_rvalid  (cm_rvalid),
    .d_rready  (cm_rready),
    .w_awaddr  (seam_awaddr),
    .w_aw_hs   (seam_awvalid & seam_awready),
    .w_wdata   (seam_wdata),
    .w_w_hs    (seam_wvalid & seam_wready)
);

// the scan-out's state for the firmware's display guard (bm25_vsphase): ascal copies o_fb_base into its read offsets
// only at the falling edge of its output VS, on avl_clk. fbm_base crosses clk_sys -> avl_clk with a toggle handshake
// and reaches ascal as vsp_fb_base, held in a window around that edge, so the copy is known. The base latched at each
// edge, the next and arrived ones, the edge count, the phase and the frame length are readable at seam offset 0x400000
// (PA 0x40400000), on the read channel to the emu. With rtg.v's hi/lo shadow, no edge latches a mixed base.
bm25_vsphase u_vsphase (
    .clk_s     (clk_sys),
    .rst_s     (~system_reset_n),
    .s_off     (fbm_base),
    .s_abs     (fbm_abs),
    .s_src     (fbm_src),
    .clk_a     (system_clk_100_internal),
    .rst_a     (~seam_rstn),
    .vs_out    (ascal_vs),
    .fb_rd     (ascal_avl_fb_rd),
    .a_fb_base (vsp_fb_base),
    .s_araddr  (cm_araddr),         // from bm25_chipmirror
    .s_arsize  (cm_arsize),
    .s_arprot  (cm_arprot),
    .s_arvalid (cm_arvalid),
    .s_arready (cm_arready),
    .s_rdata   (cm_rdata),
    .s_rresp   (cm_rresp),
    .s_rvalid  (cm_rvalid),
    .s_rready  (cm_rready),
    .m_araddr  (sx_araddr),
    .m_arsize  (sx_arsize),
    .m_arprot  (sx_arprot),
    .m_arvalid (sx_arvalid),
    .m_arready (sx_arready),
    .m_rdata   (sx_rdata),
    .m_rresp   (sx_rresp),
    .m_rvalid  (sx_rvalid),
    .m_rready  (sx_rready)
);

// the HPS side: an absolute HPS address on fb_ram
assign pf_u_address = {3'b000, rt_h_byteoff} + fb_base;

// read-ahead on the HPS side: the IO96B controller has no priorities, so under heavy CPU traffic ascal's reads can wait
// more than a line. bm25_fb_prefetch keeps a 64 KB ring (SLOT_W 8) filled from the address ascal will ask for next,
// up to 12 reads in flight (OUT_MAX; qsys_patches/f2sdram_read_acceptance.sh lets the interconnect pass them); a hit
// is served from the ring, any other read restarts the stream, writes and other lengths pass through.
bm25_fb_prefetch #(.EN(1), .SLOT_W(8), .OUT_MAX(12)) u_fb_prefetch (
    .clk(system_clk_100_internal),
    .rst_n           (seam_rstn),
    .u_address       (pf_u_address),
    .u_burstcount    (pf_u_burstcount),
    .u_read          (pf_u_read),
    .u_write         (pf_u_write),
    .u_writedata     (pf_u_writedata),
    .u_byteenable    (pf_u_byteenable),
    .u_waitrequest   (pf_u_waitrequest),
    .u_readdata      (pf_u_readdata),
    .u_readdatavalid (pf_u_readdatavalid),
    .d_address       (asc_address),
    .d_burstcount    (asc_burstcount),
    .d_read          (asc_read),
    .d_write         (asc_write),
    .d_writedata     (asc_writedata),
    .d_byteenable    (asc_byteenable),
    .d_waitrequest   (asc_waitrequest),
    .d_readdata      (fb_ram_readdata),
    .d_readdatavalid (asc_readdatavalid)
);

bm25_lp4b_arb u_lp4b_arb (
    .clk(system_clk_100_internal),
    .rst_n           (seam_rstn),
    .a_address       (lp_a_address),
    .a_burstcount    (lp_a_burstcount),
    .a_read          (lp_a_read),
    .a_write         (lp_a_write),
    .a_writedata     (lp_a_writedata),
    .a_byteenable    (lp_a_byteenable),
    .a_waitrequest   (lp_a_waitrequest),
    .a_readdatavalid (lp_a_readdatavalid),
    .w_address       (lp_w_address),
    .w_burstcount    (lp_w_burstcount),
    .w_read          (lp_w_read),
    .w_write         (lp_w_write),
    .w_writedata     (lp_w_writedata),
    .w_byteenable    (lp_w_byteenable),
    .w_waitrequest   (lp_w_waitrequest),
    .w_readdatavalid (lp_w_readdatavalid),
    .readdata        (lp_readdata),
    .s_address       (lp_s_address),
    .s_burstcount    (lp_s_burstcount),
    .s_read          (lp_s_read),
    .s_write         (lp_s_write),
    .s_writedata     (lp_s_writedata),
    .s_byteenable    (lp_s_byteenable),
    .s_waitrequest   (lp_s_waitrequest),
    .s_readdata      (lp_s_readdata),
    .s_readdatavalid (lp_s_readdatavalid)
);

wire lp_cv_rst_n = seam_rstn & lp_ready;       // the converter only while the EMIF's AXI side is out of reset
bm25_avl2axi256 u_lp4b_cv (
    .clk(system_clk_100_internal),
    .rst_n             (lp_cv_rst_n),
    .avs_address       (lp_s_address),
    .avs_burstcount    (lp_s_burstcount),
    .avs_read          (lp_s_read),
    .avs_write         (lp_s_write),
    .avs_writedata     (lp_s_writedata),
    .avs_byteenable    (lp_s_byteenable),
    .avs_waitrequest   (lp_s_waitrequest),
    .avs_readdata      (lp_s_readdata),
    .avs_readdatavalid (lp_s_readdatavalid),
    .wr_issued         (lp_wr_issued),
    .wr_done           (lp_wr_done),
    .err               (),
    .axi_awaddr        (lp_awaddr),
    .axi_awlen         (lp_awlen),
    .axi_awvalid       (lp_awvalid),
    .axi_awready       (lp_awready),
    .axi_wdata         (lp_wdata),
    .axi_wstrb         (lp_wstrb),
    .axi_wlast         (lp_wlast),
    .axi_wvalid        (lp_wvalid),
    .axi_wready        (lp_wready),
    .axi_bresp         (lp_bresp),
    .axi_bvalid        (lp_bvalid),
    .axi_bready        (lp_bready),
    .axi_araddr        (lp_araddr),
    .axi_arlen         (lp_arlen),
    .axi_arvalid       (lp_arvalid),
    .axi_arready       (lp_arready),
    .axi_rdata         (lp_rdata),
    .axi_rresp         (lp_rresp),
    .axi_rlast         (lp_rlast),
    .axi_rvalid        (lp_rvalid),
    .axi_rready        (lp_rready)
);

bm25_lp4b_win u_lp4b_win (
    .clk(system_clk_100_internal),
    .rst_n           (seam_rstn),
    .lp_ready        (lp_ready),
    .req_read        (lp_win_read),
    .req_write       (lp_win_write),
    .req_addr        (lp_win_addr),
    .req_wdata       (lp_win_wdata),
    .req_wstrb       (lp_win_wstrb),
    .done            (lp_win_done),
    .rdata           (lp_win_rdata),
    .m_address       (lp_w_address),
    .m_burstcount    (lp_w_burstcount),
    .m_read          (lp_w_read),
    .m_write         (lp_w_write),
    .m_writedata     (lp_w_writedata),
    .m_byteenable    (lp_w_byteenable),
    .m_waitrequest   (lp_w_waitrequest),
    .m_readdatavalid (lp_w_readdatavalid),
    .m_readdata      (lp_readdata),
    .wr_issued       (lp_wr_issued),
    .wr_done         (lp_wr_done),
    .timeouts        (),
    .busy            ()
);


// Linux's audio into the fabric: upstream's ALSA player. alsa.sv reads the PCM ring the kernel's MrAudio driver fills
// in HPS DDR and hands audio_out its samples, mixed with the core's.
//   - alsa_de25: the descriptor comes from the LW block (0x2001_0400) instead of the HPS SPI master (an SPI routed to
//     the fabric would change the HPS IO hash); on the LW block's 100 MHz clock, so CLK_RATE gives 48 kHz exact.
//   - de25_fbram_alsa: its reads share ascal's port (fb_ram); ascal keeps priority, the player takes single-beat
//     reads at command boundaries.
//   - reset with ascal's gate (fb_valid): no DDR read before Main has set the scaler up; the descriptor resets to idle.
wire [31:3] alsa_ram_address;
wire [63:0] alsa_ram_data;
wire        alsa_ram_req, alsa_ram_ready;
wire [15:0] alsa_pcm_l, alsa_pcm_r;

de25_fbram_alsa u_fbram_alsa (
    .clk(system_clk_100_internal),
    .reset(~system_reset_n),
    .a_address       (asc_address),
    .a_burstcount    (asc_burstcount),
    .a_read          (asc_read),
    .a_write         (asc_write),
    .a_writedata     (asc_writedata),
    .a_byteenable    (asc_byteenable),
    .a_waitrequest   (asc_waitrequest),
    .a_readdatavalid (asc_readdatavalid),
    .b_address       (alsa_ram_address),
    .b_req           (alsa_ram_req),
    .b_data          (alsa_ram_data),
    .b_ready         (alsa_ram_ready),
    .s_address       (fb_ram_address),
    .s_burstcount    (fb_ram_burstcount),
    .s_read          (fb_ram_read),
    .s_write         (fb_ram_write),
    .s_writedata     (fb_ram_writedata),
    .s_byteenable    (fb_ram_byteenable),
    .s_waitrequest   (fb_ram_waitrequest),
    .s_readdatavalid (fb_ram_readdatavalid),
    .s_readdata      (fb_ram_readdata)
);

alsa_de25 #(.CLK_RATE(100000000)) u_alsa (
    .reset       (~(system_reset_n & fb_valid)),
    .clk(system_clk_100_internal),
    .ram_address (alsa_ram_address),
    .ram_data    (alsa_ram_data),
    .ram_req     (alsa_ram_req),
    .ram_ready   (alsa_ram_ready),
    .info        (alsa_info),
    .status      (alsa_status),
    .pcm_l       (alsa_pcm_l),
    .pcm_r       (alsa_pcm_r)
);

// The samples into audio_out's clock (vpg_aclk, the AV_PLL island: asynchronous to pll_inst in
// async_clocks.sdc). They change every ~2083 clocks of 100 MHz, ~256 of vpg_aclk: a pair is taken once two
// consecutive samples of it agree -- alsa.sv's own way of taking its descriptor across.
reg [31:0] alsa_pcm_s1, alsa_pcm_s2, alsa_pcm_a;
always @(posedge vpg_aclk or negedge system_reset_n) begin
    if (!system_reset_n) begin
        alsa_pcm_s1 <= 32'd0;
        alsa_pcm_s2 <= 32'd0;
        alsa_pcm_a  <= 32'd0;
    end
    else begin
        alsa_pcm_s1 <= {alsa_pcm_r, alsa_pcm_l};
        alsa_pcm_s2 <= alsa_pcm_s1;
        if (alsa_pcm_s1 == alsa_pcm_s2) alsa_pcm_a <= alsa_pcm_s2;
    end
end

// fbcfg selector 2, the RTG scan-out word (tag 0xB): the core's RTG flags, the fail-safe's checks, fb_valid and the
// stride. Main reads the tag and bit 24 (ascal's framebuffer mode). The flags are quasi-static clk_sys registers read
// asynchronously (async_clocks.sdc cuts those paths).
assign bm25_rtg_dbg2 = {4'hB, fbc_en, fbc_ena_eff, fbm_en, ascal_dbg_avl_fb_ena,
                        fbc_no_underflow, fbc_dims_nonzero, fbc_in_window, fb_valid, 6'd0, fbm_stride};

// upstream's shadow mask between ascal and the HDMI output; enabled once Main has written a mask (shadowmask_seen):
// its registers have no reset, and Agilex 5 does not initialise them
wire [23:0] sm_dout;
wire        sm_hs, sm_vs, sm_de;
shadowmask u_shadowmask (
    .clk(vpg_pclk),
    .clk_sys(clk_sys),

    .cmd_wr(shadowmask_wr),
    .cmd_in(shadowmask_data),

    .din({ascal_r, ascal_g, ascal_b}),
    .hs_in(ascal_hs),
    .vs_in(ascal_vs),
    .de_in(ascal_de),
    .brd_in(ascal_brd),
    .enable     (shadowmask_seen),  // off until Main has written a mask

    .dout(sm_dout),
    .hs_out(sm_hs),
    .vs_out(sm_vs),
    .de_out(sm_de)
);

// the RTG mouse pointer drawn by the fabric, after the shadow mask and under the OSD (rtg_hdmi_osd_sprite, from the
// DE10's BigMig). The firmware writes its image, colours, origin and enable through rtg.v's $B80C00 window; the map
// takes ascal's output window and the RTG surface's size, and it draws only while the core's RTG is shown (fbc_shown).
// ascal's o_ce is 1 here, so ce is 1.
wire [23:0] spr_dout;
wire        spr_de, spr_hs, spr_vs;
rtg_hdmi_osd_sprite u_rtg_hdmi_osd_sprite (
    .wr_clk     (fbc_pal_clk),
    .wr         (fbc_spr_wr),
    .waddr      (fbc_spr_a),
    .wdata      (fbc_spr_d),
    .clk_sys(clk_sys),
    .clk_video  (vpg_pclk),
    .ce         (1'b1),
    .rst(~system_reset_n),
    .din        (sm_dout),
    .de_in      (sm_de),
    .hs_in      (sm_hs),
    .vs_in      (sm_vs),
    .dout       (spr_dout),
    .de_out     (spr_de),
    .hs_out     (spr_hs),
    .vs_out     (spr_vs),
    .hmin       (lfb_ena_eff ? lfb_hmin : safe_hmin),
    .hmax       (lfb_ena_eff ? lfb_hmax : safe_hmax),
    .vmin       (lfb_ena_eff ? lfb_vmin : safe_vmin),
    .vmax       (lfb_ena_eff ? lfb_vmax : safe_vmax),
    .fb_width   (fbc_width),
    .fb_height  (fbc_height),
    .rtg_en     (fbc_shown)
);

// the OSD after the scaler, the shadow mask and the RTG pointer, on the HDMI pixel clock: upstream sys_top's hdmi_osd,
// port for port. It sizes its pixels from the line length it measures (osd.v ce_pix), as upstream's does at 1080p.
wire [23:0] osd_dout;
wire        osd_de, osd_vs, osd_hs;
osd hdmi_osd (
    .clk_sys(clk_sys),
    .io_osd(io_osd_hdmi),
    .io_strobe(io_strobe),
    .io_din(io_din),

    .clk_video  (vpg_pclk),
    .din        (spr_dout),
    .de_in      (spr_de),
    .vs_in      (spr_vs),
    .hs_in      (spr_hs),
    .dout(osd_dout),
    .de_out(osd_de),
    .vs_out(osd_vs),
    .hs_out(osd_hs),
    .osd_status()
);

// ascal -> shadow mask -> RTG pointer -> OSD -> ADV7513 (active-high CEA syncs)
assign HDMI_TX_D   = osd_dout;
assign HDMI_TX_DE  = osd_de;
assign HDMI_TX_HS  = osd_hs;
assign HDMI_TX_VS  = osd_vs;
assign HDMI_TX_CLK = vpg_pclk;


//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//  Audio: upstream's audio_out (volume, mute, boost, mix and the IIR filter set by 'h26 / 'h39), in its DE25 form
//  (audio_out_de25: a CLK_RATE-fractional sample strobe and every register reset), on the AV_PLL's audio clock, out to
//  the ADV7513 as I2S. Linux's audio (the ALSA player above) is mixed in as upstream mixes it.
//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
// (core_audio_l / _r / _s: declared above the emu instance)
wire aud_i2s_sclk, aud_i2s_lrclk, aud_i2s_data;
// not upstream audio_out: it relies on power-up initializers, which Agilex 5 ignores, and on a 24.576 MHz clock
audio_out_de25 #(.CLK_RATE(12272727)) u_audio_out (
    .reset       (~system_reset_n | aud_areset),
    .clk(vpg_aclk),
    .sample_rate (1'b0),
    .flt_rate    (aflt_rate),
    .cx          (acx),
    .cx0         (acx0), .cx1 (acx1), .cx2 (acx2),
    .cy0         (acy0), .cy1 (acy1), .cy2 (acy2),
    .att         (vol_att),
    .boost       (vol_boost),
    .mix         (core_audio_mix),
    .is_signed   (core_audio_s),
    .core_l      (core_audio_l),
    .core_r      (core_audio_r),
    .alsa_l      (alsa_pcm_a[15:0]),    // Linux's audio (the ALSA player above)
    .alsa_r      (alsa_pcm_a[31:16]),
    .i2s_bclk    (aud_i2s_sclk),
    .i2s_lrclk   (aud_i2s_lrclk),
    .i2s_data    (aud_i2s_data),
    .spdif       (),
    .dac_l       (),
    .dac_r       ()
);

// the ADV7513's I2S inputs
assign HDMI_MCLK  = vpg_aclk;
assign HDMI_SCLK  = aud_i2s_sclk;
assign HDMI_LRCLK = aud_i2s_lrclk;
assign HDMI_I2S   = aud_i2s_data;

// the ADV7513's register set-up over the fabric I2C (it outputs nothing until programmed) and the fan controller's
// services (AMC6821 read-back, passthrough, watchdog)
wire       cfg_scl;
de25_board_i2c u_board_i2c (   // the framework's board I2C master: ADV7513 + fan
    .iCLK(CLOCK2_50),
    .iRST_N(system_reset_n),
    .I2C_SCLK(cfg_scl),
    .I2C_SDAT(HDMI_I2C_SDA),
    .HDMI_TX_INT(hdmi_tx_int_q),
    .FAN_ALERT_N(FAN_ALERT_n),       // the board's fan alert, read back at LW 0x1_0484 bits 7:6
    .fan_dump(fan_dump),
    .fan_status(fan_status),
    .pt_req_tgl(i2c_pt_req_tgl),
    .pt_cmd(i2c_pt_cmd),
    .pt_done_tgl(i2c_pt_done_tgl),
    .pt_result(i2c_pt_result),
    .wd_cfg(i2c_wd_cfg),
    .wd_kick_tgl(i2c_wd_kick_tgl),
    .wd_act0(i2c_wd_act0),
    .wd_act1(i2c_wd_act1),
    .wd_act2(i2c_wd_act2),
    .READY(hdmi_ready)
);

// the ADV7513 set-up owns the bus
assign HDMI_I2C_SCL = cfg_scl;

endmodule
