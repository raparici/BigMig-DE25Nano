/********************************************/
/* minimig.sv                               */
/* MiSTer glue logic                        */
/* 2017-2020 Alexey Melnikov                */
/********************************************/

// BigMig on the DE25-Nano: the Minimig AGA chipset driven by the Emu68 JIT through the seam bridge.
// The seam's h2f AXI4-Lite ports are emu ports (emu_ports.vh); the top drives them on the 100 MHz bridge clock.

module emu
(
	`include "sys/emu_ports.vh"
);

assign ADC_BUS  = 'Z;
assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;
assign BUTTONS = 0;
// VGA_DISABLE is driven by the RTG analog-blank latch in the video section
assign HDMI_FREEZE = 0;
assign HDMI_BLACKOUT = 0;
assign HDMI_BOB_DEINT = 0;

`include "bm25_build_id.v"   // generated at build time: BUILD_DATE
localparam CONF_STR = {
	// the core name drives MiSTer's config filenames, so BigMig gets its own cfg slots;
	// Main's is_minimig() recognises it, and both cores share the games/Amiga folder
	"BigMig;UART115200:230400,MIDI;",
	"J,Red(Fire),Blue,Yellow,Green,RT,LT,Pause;",
	"jn,A,B,X,Y,R,L,Start;",
	"jp,B,A,X,Y,R,L,Start;",
	"-;",
	"I,",
	"MT32-pi: SoundFont #0,",
	"MT32-pi: SoundFont #1,",
	"MT32-pi: SoundFont #2,",
	"MT32-pi: SoundFont #3,",
	"MT32-pi: SoundFont #4,",
	"MT32-pi: SoundFont #5,",
	"MT32-pi: SoundFont #6,",
	"MT32-pi: SoundFont #7,",
	"MT32-pi: MT-32 v1,",
	"MT32-pi: MT-32 v2,",
	"MT32-pi: CM-32L,",
	"MT32-pi: Unknown mode;",
	"V,v",`BUILD_DATE
};

wire [15:0] JOY0;
wire [15:0] JOY1;
wire [15:0] JOY2;
wire [15:0] JOY3;
wire [15:0] JOYA0;
wire [15:0] JOYA1;
wire  [7:0] kbd_mouse_data;
wire        kbd_mouse_level;
wire  [1:0] kbd_mouse_type;
wire  [2:0] mouse_buttons;
wire [64:0] RTC;

wire        ce_pix;
wire  [1:0] buttons;
wire [63:0] status;
wire        forced_scandoubler;

wire        io_strobe;
wire        io_wait;
wire        io_fpga;
wire        io_uio;
wire [15:0] io_din;
wire [15:0] fpga_dout;

wire [21:0] gamma_bus;

wire  [7:0] uart_mode;

hps_io #(.CONF_STR(CONF_STR), .CONF_STR_BRAM(0)) hps_io
(
	.clk_sys(clk_sys),
	.HPS_BUS({HPS_BUS[45:42],ce_pix,HPS_BUS[40:0]}),

	.status(status),
	.status_menumask({mt32_cfg,mt32_available}),
	.info_req(mt32_info_req),
	.info(mt32_info_disp),

	.joystick_0(JOY0),
	.joystick_1(JOY1),
	.joystick_2(JOY2),
	.joystick_3(JOY3),
	.joystick_l_analog_0(JOYA0),
	.joystick_l_analog_1(JOYA1),
	
	.ioctl_wait(io_wait),

	.buttons(buttons),
	.forced_scandoubler(forced_scandoubler),

	.uart_mode(uart_mode),

	.RTC(RTC),
	.gamma_bus(gamma_bus),

	.EXT_BUS(EXT_BUS)
);

wire [15:0] ide_din;
wire [15:0] ide_dout;
wire  [4:0] ide_addr;
wire        ide_rd;
wire        ide_wr;
wire  [5:0] ide_req;
// the ide_* nets (and fc_ide_ena) are declared before hps_ext, their first use: Quartus Pro keeps an implicit net otherwise
wire        ide_fast;
wire        ide_f_led;
wire        ide_f_irq;
wire  [5:0] ide_f_req;
wire [15:0] ide_f_readdata;
wire  [5:0] ide_c_req;
wire [15:0] ide_c_readdata;
wire        ide_c_led;
wire        ide_ena;
wire        fc_ide_ena;

wire [35:0] EXT_BUS;
hps_ext hps_ext(.*, .ide_req(ide_fast ? ide_f_req : ide_c_req),  .ide_din(ide_fast ? ide_f_readdata : ide_c_readdata));


assign LED_POWER[1] = 1;
assign LED_DISK     = {1'b0, ide_fast ? ide_f_led : ide_c_led};

// while RTG owns the display the picture exists only in the scaler's framebuffer path: route the HDMI side
// (direct_video too) to it; the analog DAC is not affected (vgas_en is ini-only) and is blanked by VGA_DISABLE below
assign VGA_SCALER   = FB_EN;

wire clk_114;
wire clk_sys;
wire locked;

// Agilex 5 IOPLLs are integer-only: lab_pal_pll gives the PAL pair (113.5 / 28.375 MHz) and lab_ntsc_pll the exact
// NTSC pair (114.545454 / 28.636363 MHz; refclk CLK_AUDIO, as CLOCK0_50's free PLLs sit in the HPS DDR bank).
// bm25_amiga_clksw hands the chipset one pair or the other, both clocks together, at a chipset-period boundary,
// glitch-free, without a reset. The select follows the beam (Agnus' PAL bit, BEAMCON0[5]), so an NTSC screen runs
// at the NTSC rate. `locked` (the chipset reset) stays the PAL PLL's; the NTSC pair is used only while its PLL is locked.
wire clk_114_pal, clk_sys_pal, clk_114_ntsc, clk_sys_ntsc, locked_ntsc;
wire beam_pal;
wire ntsc;
wire want_ntsc_clk = ~beam_pal;
wire       clksw_ntsc;
wire [7:0] clksw_n;

lab_pal_pll pll
(
	.refclk(CLK_50M),
	.rst(1'b0),
	.outclk_0(clk_114_pal),
	.outclk_1(clk_sys_pal),
	.locked(locked)
);

lab_ntsc_pll pll_ntsc
(
	.refclk(CLK_AUDIO),
	.rst(1'b0),
	.outclk_0(clk_114_ntsc),
	.outclk_1(clk_sys_ntsc),
	.locked(locked_ntsc)
);

bm25_amiga_clksw clksw
(
	.clk_ctl    (CLK_50M),
	.pal_114    (clk_114_pal),
	.pal_sys    (clk_sys_pal),
	.pal_locked (locked),
	.ntsc_114   (clk_114_ntsc),
	.ntsc_sys   (clk_sys_ntsc),
	.ntsc_locked(locked_ntsc),
	.want_ntsc  (want_ntsc_clk),
	.clk_114    (clk_114),
	.clk_sys    (clk_sys),
	.cur_ntsc   (clksw_ntsc),
	.nswitch    (clksw_n)
);

wire reset = ~locked | buttons[1] | RESET;
// the video-side blocks reset from power-on and RESET only, not from buttons[1]: a chipset reset must not stop
// ce_pix or zero the user's blank trims, which Main re-sends only when the measured mode changes
wire reset_vid = ~locked | RESET;

reg reset_d;
always @(posedge clk_sys, posedge reset) begin
	reg [7:0] reset_s;
	reg rs;

	// rs / reset_d are also forced while `reset` is high: otherwise reset_d powers up 0 (chipset out of reset)
	// for as long as the PLL is unlocked
	if(reset) begin
		reset_s <= '1;
		rs <= 1'b1;
		reset_d <= 1'b1;
	end
	else begin
		reset_s <= reset_s << 1;
		rs <= reset_s[7];
		reset_d <= rs;
	end
end

//// amiga clocks ////
wire       clk7_en;
wire       clk7n_en;
wire       c1;
wire       c3;
wire       cck;
wire [9:0] eclk;

amiga_clk amiga_clk
(
	.clk_28   ( clk_sys    ), // input  clock c1 ( 28.687500MHz)
	.clk7_en  ( clk7_en    ), // output clock 7 enable (on 28MHz clock domain)
	.clk7n_en ( clk7n_en   ), // 7MHz negedge output clock enable (on 28MHz clock domain)
	.c1       ( c1         ), // clk28m clock domain signal synchronous with clk signal
	.c3       ( c3         ), // clk28m clock domain signal synchronous with clk signal delayed by 90 degrees
	.cck      ( cck        ), // colour clock output (3.54 MHz)
	.eclk     ( eclk       ), // 0.709379 MHz clock enable output (clk domain pulse)
	.reset_n  ( ~reset     )
);


// the CIAs get their E-clock at the configured PAL/NTSC rate, whatever clock pair the beam selected
wire cia_eclk;
bm25_cia_eclk cia_eclk_gen
(
	.clk        (clk_sys    ),
	.clk7_en    (clk7_en    ),
	.eclk_std   (eclk[8]    ),
	.cfg_ntsc   (ntsc       ),
	.run_ntsc_a (clksw_ntsc ),
	.cia_eclk   (cia_eclk   )
);

wire cpu_type = cpucfg[1];
reg  cpu_ph1;
reg  cpu_ph2;
reg  ram_cs;
reg  cyc;

always @(posedge clk_114) begin
	reg [3:0] div;
	reg       c1d;

	div <= div + 1'd1;
	 
	c1d <= c1;
	if (~c1d & c1) div <= 3;
	
	if (~cpu_rst) begin
		cyc <= 0;
		cpu_ph1 <= 0;
		cpu_ph2 <= 0;
	end
	else begin
		cyc <= !div[1:0];
		if (div[1] & ~div[0]) begin
			cpu_ph1 <= 0;
			cpu_ph2 <= 0;
			case (div[3:2])
				0: cpu_ph2 <= 1;
				2: cpu_ph1 <= 1;
			endcase
		end
	end

	ram_cs <= ~(ram_ready & cyc & cpu_type) & ram_sel;
end

wire  [1:0] cpu_state;
wire        cpu_nrst_out;
wire  [3:0] cpu_cacr;
wire [31:0] cpu_nmi_addr;
wire        cpu_rst;

wire  [2:0] chip_ipl;
wire        chip_dtack;
wire        chip_as;
wire        chip_uds;
wire        chip_lds;
wire        chip_rw;
wire [15:0] chip_dout;
wire [15:0] chip_din;
wire [23:1] chip_addr;

wire [28:1] ram_addr;
wire        ram_sel;
wire        ram_lds;
wire        ram_uds;
wire [15:0] ram_din;
// ram1 is the only CPU-port RAM (guest fast RAM comes from the HPS side).
wire [15:0] ram_dout  = ram_dout1;
wire        ram_ready = ram_ready1;
wire        zram_sel  = |ram_addr[28:26];
wire        ramshared;


// Emu68 hybrid seam: the AXI seam bridge is the single chip-bus master; there is no soft CPU in the fabric.

// cpu_wrapper's chip-bus outputs go to cw_chip_* and stay unconnected: the bridge drives chip_*
wire [23:1] cw_chip_addr;
wire [15:0] cw_chip_din;
wire        cw_chip_as, cw_chip_uds, cw_chip_lds, cw_chip_rw;

	// no runtime CPU select. The OSD CPU bits stay 00 so every cpucfg[1] consumer sees plain-68000 semantics.
	wire soft_cpu_reset = 1'b0;   // the wrapper is permanently parked (no soft CPU)

	// ---- hybrid bridge chip-bus outputs ----
	wire [23:1] hb_chip_addr;
	wire [15:0] hb_chip_din;
	wire        hb_chip_as, hb_chip_uds, hb_chip_lds, hb_chip_rw;

	// Via-B: bridge -> sdram_ctrl (ram1) CPU-port master
	wire        hb_fc_sel;      // bridge -> fastchip select ($B8xxxx: Akiko/RTG)
	wire [24:1] hb_cp_addr;
	wire [15:0] hb_cp_wdata;
	wire  [1:0] hb_cp_state;
	wire        hb_cp_cs, hb_cp_u, hb_cp_l;

	// the bridge IS the chip-bus master -- no mux. chip_dout/chip_dtack/chip_ipl fan out to both, single driver each: do not add a second.
	assign chip_addr = hb_chip_addr;
	assign chip_din  = hb_chip_din;
	assign chip_as   = hb_chip_as;
	assign chip_uds  = hb_chip_uds;
	assign chip_lds  = hb_chip_lds;
	assign chip_rw   = hb_chip_rw;

	// word-transaction wires (seam_engine <-> bridge)
	wire [22:0] hyb_address;
	wire        hyb_read, hyb_write, hyb_longword, hyb_request, hyb_complete;
	wire        hyb_cerr;   // bridge sticky DTACK-timeout -> REG_STATUS bit1
	wire [15:0] hyb_writedata, hyb_readdata;
	// LW-FUSE: a chip-RAM longword read returns both words in one transaction
	wire [15:0] hyb_readdata_hi;
	wire        hyb_lw_done;
	wire  [1:0] hyb_byteenable;

	// seam control-plane
	wire [31:0] seam_vbr;
	wire  [3:0] seam_cacr;
	wire  [1:0] seam_ovl;      // raw OVL register (bit0 unconnected, bit1 a raw strobe superseded by the stretched outputs below)
	wire        seam_soft_rst; // stretched OVL[1] reset, AXI domain
	wire        seam_chip_rst; // same, synced to clk_sys -> chipset reset

	// h2f AXI4-Lite slave: the h2f_* signals are emu ports (emu_ports.vh); S_AXI_ACLK is the bridge clock, sync_clk is clk_sys.

	// native longword: one transaction runs two back-to-back chip cycles. The firmware must be built to match.
	localparam SEAM_LONGWORD_EN = 1;
	// request-FIFO depth as log2. 0 on purpose: the 7 MHz chip domain is the bottleneck, not the issue rate.
	localparam SEAM_REQFIFO_LOG2 = 0;


// Via-B: the seam's chip-RAM accesses go through sdram_ctrl's CPU port (buffered, arbitrated, committed);
// 0 = raw chip-bus cycles, whose DTACK is arbitration, not commit
localparam VIAB_EN = 1'b1;

// VIAB_POSTED: chip-RAM writes complete on buffer accept; sdram_ctrl still commits them in order.
// VIAB_CACHED: the CPU port runs cached, coherent through cpu_cache_new's snoop of every chip-port write.
// 0 on either restores the conservative path.
localparam VIAB_POSTED = 1'b1;
localparam VIAB_CACHED = 1'b1;

	wire chip_blit_busy;   // agnus blitter busy (clk_sys domain), from minimig, into the seam
		axi_seam_slave #(.LONGWORD_EN(SEAM_LONGWORD_EN), .REQFIFO_LOG2(SEAM_REQFIFO_LOG2)) u_axi_seam_slave
	(
		.S_AXI_ACLK    (h2f_aclk    ),
		.S_AXI_ARESETN (h2f_arstn   ),
		.S_AXI_AWADDR  (h2f_awaddr  ),
		.S_AXI_AWPROT  (h2f_awprot  ),
		.S_AXI_AWVALID (h2f_awvalid ),
		.S_AXI_AWREADY (h2f_awready ),
		.S_AXI_WDATA   (h2f_wdata   ),
		.S_AXI_WSTRB   (h2f_wstrb   ),
		.S_AXI_WVALID  (h2f_wvalid  ),
		.S_AXI_WREADY  (h2f_wready  ),
		.S_AXI_BRESP   (h2f_bresp   ),
		.S_AXI_BVALID  (h2f_bvalid  ),
		.S_AXI_BREADY  (h2f_bready  ),
		.S_AXI_ARADDR  (h2f_araddr  ),
		.S_AXI_ARSIZE  (h2f_arsize  ),
		.S_AXI_ARPROT  (h2f_arprot  ),
		.S_AXI_ARVALID (h2f_arvalid ),
		.S_AXI_ARREADY (h2f_arready ),
		.S_AXI_RDATA   (h2f_rdata   ),
		.S_AXI_RRESP   (h2f_rresp   ),
		.S_AXI_RVALID  (h2f_rvalid  ),
		.S_AXI_RREADY  (h2f_rready  ),

		.sync_clk      (clk_sys        ),
		.hyb_address   (hyb_address    ),
		.hyb_read      (hyb_read       ),
		.hyb_write     (hyb_write      ),
		.hyb_writedata (hyb_writedata  ),
		.hyb_byteenable(hyb_byteenable ),
		.hyb_longword  (hyb_longword   ),
		.hyb_request   (hyb_request    ),
		.hyb_readdata  (hyb_readdata   ),
		.hyb_complete  (hyb_complete   ),
		.hyb_readdata_hi(hyb_readdata_hi),
		.hyb_lw_done   (hyb_lw_done    ),
		.hyb_cerr      (hyb_cerr       ),  // sticky DTACK-timeout -> REG_STATUS bit1

		.ipl_n         (chip_ipl       ),  // Paula IPL (active-low), from minimig
		.blt_busy      (chip_blit_busy ),  // blitter busy -> REG_IPL bit4
		// REG_IPL bit3 follows the real chipset reset (cpu_rst), not the parked wrapper's nResetOut
		.cpu_reset_n   (cpu_rst        ),  // m68k reset_n readback (active-low)

		.vbr           (seam_vbr       ),
		.cacr          (seam_cacr      ),
		.ovl           (seam_ovl       ),
		.soft_rst      (seam_soft_rst  ),  // stretched OVL[1] (AXI domain)
		.chip_rst_req  (seam_chip_rst  ),  // chip-domain chipset-reset request
		.ipl_irq       (h2f_ipl_irq    )   // {reset_n, IPL} changed since the last REG_IPL read -> HPS f2h_irq1[0]
	);


	minimig_m68k_hybrid_bridge u_hybrid_bridge
	(
		.clk           (clk_sys        ),
		.reset_n       (~reset_d       ),
		.ph1           (cpu_ph1        ),
		.ph2           (cpu_ph2        ),
		.soft_reset    (seam_soft_rst  ),  // stretched OVL[1] -> fabric FSM reset

		.ext_address   (hyb_address    ),
		.ext_read      (hyb_read       ),
		.ext_write     (hyb_write      ),
		.ext_writedata (hyb_writedata  ),
		.ext_byteenable(hyb_byteenable ),
		.ext_request   (hyb_request    ),
		.ext_longword  (hyb_longword   ),
		.ext_readdata  (hyb_readdata   ),
		.ext_complete  (hyb_complete   ),
		.ext_readdata_hi(hyb_readdata_hi),
		.ext_lw_done   (hyb_lw_done    ),
		.cerr          (hyb_cerr       ),

		.chip_addr     (hb_chip_addr   ),
		.chip_dout     (chip_dout      ),
		.chip_din      (hb_chip_din    ),
		.chip_as       (hb_chip_as     ),
		.chip_uds      (hb_chip_uds    ),
		.chip_lds      (hb_chip_lds    ),
		.chip_rw       (hb_chip_rw     ),
		.chip_dtack    (chip_dtack     ),

		// chip RAM through ram1's CPU port; registers, CIA, kick and slow keep the chip bus.
		// The decode follows gary: overlay state + configured chip size.
		.viab_en       (VIAB_EN        ),
		.viab_posted   (VIAB_POSTED    ),
		.ovl           (minimig_ovl    ),
		.chip_memcfg   (memcfg[1:0]    ),
		.blit_busy     (chip_blit_busy ),  // pace Via-B chip-RAM accesses while a blit runs
		.cp_addr       (hb_cp_addr     ),
		.cp_cs         (hb_cp_cs       ),
		.cp_state      (hb_cp_state    ),
		.cp_u          (hb_cp_u        ),
		.cp_l          (hb_cp_l        ),
		.cp_wdata      (hb_cp_wdata    ),
		.cp_rdata      (ram_dout1      ),
		.cp_ramready   (ram_ready1     ),
		.cp_write_busy (ram1_write_busy),
		// select fastchip for Akiko/RTG at $B8xxxx and the CPU-side Gayle at $DAxxxx / $DE1xxx
		.fc_ide_ena    (fc_ide_ena     ),
		.fc_sel        (hb_fc_sel      ),
		.fc_selack     (fastchip_selack),
		.fc_ready      (fastchip_ready ),
		.fc_dout       (fastchip_dout  )
	);
	// the chipset reset comes only from the seam's OVL[1] pulse; the parked wrapper's cpu_nrst_out is constant 1
	wire cpu_nrst_in = ~seam_chip_rst;

// no soft CPU in the fabric; what remains of cpu_wrapper is its autoconfig and decode logic
cpu_wrapper cpu_wrapper
(
	.reset        (soft_cpu_reset  ),
	.reset_out    (cpu_nrst_out    ),

	.clk          (clk_sys         ),
	.ph1          (cpu_ph1         ),
	.ph2          (cpu_ph2         ),

	.chip_addr    (cw_chip_addr    ),
	.chip_dout    (chip_dout       ),
	.chip_din     (cw_chip_din     ),
	.chip_as      (cw_chip_as      ),
	.chip_uds     (cw_chip_uds     ),
	.chip_lds     (cw_chip_lds     ),
	.chip_rw      (cw_chip_rw      ),
	.chip_dtack   (chip_dtack      ),
	.chip_ipl     (chip_ipl        ),

	.fastchip_dout   (fastchip_dout   ),
	.fastchip_sel    (fastchip_sel    ),
	.fastchip_lds    (fastchip_lds    ),
	.fastchip_uds    (fastchip_uds    ),
	.fastchip_rnw    (fastchip_rnw    ),
	.fastchip_selack (fastchip_selack ),
	.fastchip_ready  (fastchip_ready  ),
	.fastchip_lw     (fastchip_lw     ),

	.cpucfg       (cpucfg          ),
	.cachecfg     (cachecfg        ),
	.fastramcfg   (memcfg[6:4]     ),
	.bootrom      (bootrom         ),

	
	.ramsel       (ram_sel         ),
	.ramaddr      (ram_addr        ),
	.ramlds       (ram_lds         ),
	.ramuds       (ram_uds         ),
	.ramdout      (ram_dout        ),
	.ramdin       (ram_din         ),
	.ramready     (ram_ready       ),
	.ramshared    (ramshared       ),

	//custom CPU signals
	.cpustate     (cpu_state       ),
	.cacr         (cpu_cacr        ),
	.nmi_addr     (cpu_nmi_addr    )
);

wire [15:0] ram_dout1;
wire        ram_ready1;
wire        ram1_write_busy;   // VIA-B: write buffer undrained (bridge completes on drain)
// ram1's commit tap (sdram_ctrl mir_*), out on the DDRAM_* ports below
wire        ram1_mir_wr, ram1_mir_cpu;
wire [24:1] ram1_mir_addr;
wire [15:0] ram1_mir_dat;
wire  [1:0] ram1_mir_be;

// ram1 CPU-port master: the seam bridge. The port runs CACHED: cpu_cache_new's snoop folds every chip-port write, Agnus DMA included.
wire [24:1] ram1_cpu_addr  = hb_cp_addr;
wire [15:0] ram1_cpu_wr    = hb_cp_wdata;
wire        ram1_cpu_u     = hb_cp_u;
wire        ram1_cpu_l     = hb_cp_l;
wire  [1:0] ram1_cpu_state = hb_cp_state;
wire        ram1_cpu_cs    = hb_cp_cs;
// OSD DCache off (cachecfg[2], unused by the parked wrapper): no hits (enable cleared) and no fills (inhibit set).
// The cache is cleared for a while after every flip; the OSD bit is synchronised into clk_114 first.
reg  [1:0] dcache_off_sync = 2'b00;
reg        dcache_off_d    = 1'b0;
reg [10:0] dcache_clr_cnt  = 11'd0;   // ~18us hold @114MHz: spans any idle cpu_cs
always @(posedge clk_114) begin
   dcache_off_sync <= {dcache_off_sync[0], cachecfg[2]};
   dcache_off_d    <= dcache_off_sync[1];
   if (reset_d)                                dcache_clr_cnt <= 11'd0;
   else if (dcache_off_sync[1] ^ dcache_off_d) dcache_clr_cnt <= 11'h7FF; // flip: arm
   else if (dcache_clr_cnt != 11'd0)           dcache_clr_cnt <= dcache_clr_cnt - 11'd1;
end
wire        dcache_off     = dcache_off_sync[1];
wire        ram1_cache_inh = ~VIAB_CACHED | dcache_off;   // DCache off => bypass
// cache policy is the design's, not the OSD cacr: [0] enable, [3] clear
wire  [3:0] ram1_cacr      = {(dcache_clr_cnt != 11'd0), 2'b00, (VIAB_CACHED & ~dcache_off)};

// The Turbo Blitter: status[56] (BigMig's ext_cfg bit 24, Main's "Turbo Blitter" row); 0 = the stock blitter, cycle
// for cycle. With 1, agnus lets the blitter also step in the EVEN 7 MHz slots, but only those the CPU leaves idle:
// here the seam's CPU port (Via-B) is folded in -- no turbo step while it has a chip-RAM request up (ram1_cpu_cs) or
// a posted write not yet in SDRAM (ram1_write_busy: a CPU write posted just before a BLTSIZE must not be overtaken by
// the blit that reads it). agnus adds the chip-bus bridge's own access slot.
// The gate is sampled only at clk7_en, where agnus' slot registers update, so it is constant over every slot: changed
// in mid-slot, an even slot's blitter access could differ between sdram_ctrl's RAS sample and the blitter's step at
// the slot's end, and the blitter would advance for an access the SDRAM never made. Declared at module scope with
// its initialiser (Quartus Pro constant-folds an initialised block-local).
reg tblit_turbo = 1'b0;
always @(posedge clk_sys) if (clk7_en) tblit_turbo <= status[56] & ~ram1_cpu_cs & ~ram1_write_busy;
// the raw setting, for agnus' dbr_cpu (the chip-bus bridge's DTACK; no CPU-port terms there)
reg tblit_en = 1'b0;
always @(posedge clk_sys) tblit_en <= status[56];

sdram_ctrl ram1
(
	.sysclk       (clk_114         ),
	.reset_n      (~reset_d        ),
	.c_7m         (c1              ),

	.cache_rst    (cpu_rst         ),
	.cpu_cache_ctrl(ram1_cacr      ),  // design-fixed enable
	.cache_inhibit(ram1_cache_inh  ),  // cached unless DCache is off

	.sd_data      (SDRAM_DQ        ),
	.sd_addr      (SDRAM_A         ),
	.sd_dqm       ({SDRAM_DQMH, SDRAM_DQML}),
	.sd_cs        (SDRAM_nCS       ),
	.sd_ba        (SDRAM_BA        ),
	.sd_we        (SDRAM_nWE       ),
	.sd_ras       (SDRAM_nRAS      ),
	.sd_cas       (SDRAM_nCAS      ),
	.sd_cke       (SDRAM_CKE       ),
	.sd_clk       (SDRAM_CLK       ),

	.cpuWR        (ram1_cpu_wr     ),
	.cpuAddr      (ram1_cpu_addr   ),
	.cpuU         (ram1_cpu_u      ),
	.cpuL         (ram1_cpu_l      ),
	.cpustate     (ram1_cpu_state  ),
	.cpuCS        (ram1_cpu_cs     ),
	.cpuRD        (ram_dout1       ),
	.ramready     (ram_ready1      ),
	.write_busy   (ram1_write_busy ),  // drain-complete for seam writes
	.mir_wr       (ram1_mir_wr     ),  // the commit tap
	.mir_cpu      (ram1_mir_cpu    ),
	.mir_addr     (ram1_mir_addr   ),
	.mir_dat      (ram1_mir_dat    ),
	.mir_be       (ram1_mir_be     ),

	.chipWR       (cw_ram_data        ),
	.chipAddr     (cw_ram_address     ),
	.chipU        (cw_ram_bhe        ),
	.chipL        (cw_ram_ble        ),
	.chipRW       (cw_ram_we         ),
	.chipDMA      (cw_ram_oe         ),
	.chipRD       (ramdata_in      ),
	.chip48       (chip48          )
);

// Guest fast RAM comes from the HPS side: ram1 is the only CPU-port RAM.
// The DDRAM_* ports carry ram1's COMMIT TAP to the top's chip-RAM mirror in HPS DDR, on DDRAM_CLK = clk_114:
//   DDRAM_WE        one pulse per write sdram_ctrl commits (chip port or CPU port), in commit order
//   DDRAM_ADDR      {cpu port, 4'd0, SDRAM word address [24:1]}
//   DDRAM_DIN[15:0] the data, DDRAM_BE[1:0] the byte enables (active high, [1] = the even byte)
//   DDRAM_BURSTCNT  levels: [0] Gary's Kickstart overlay, [2:1] the chip-RAM size config, [3] ram1's write buffer busy
// The assigns sit after minimig's instance (minimig_ovl and memcfg are declared there).

wire [15:0] fastchip_dout;
wire        fastchip_sel;
wire        fastchip_lds;
wire        fastchip_uds;
wire        fastchip_rnw;
wire        fastchip_selack;
wire        fastchip_ready;
wire        fastchip_lw;

// one net for both: fastchip's IDE decoders and the bridge's fc_sel must agree, or an unbacked select costs a watchdog
// timeout. The two Gayles are complementary (minimig's gets ide_ena & ~ide_fast). Declared above, before its first use.
assign      fc_ide_ena = ide_ena & ide_fast;

// the bridge drives fastchip's strobes; there is no soft CPU left to do it
wire        fc_sel_i = hb_fc_sel;
wire        fc_lds_i = chip_lds;
wire        fc_uds_i = chip_uds;
wire        fc_rnw_i = chip_rw;
wire        fc_lw_i  = 1'b0;        // the seam transacts 16 bits at a time

// fastchip is working on CPU clock.
// Only high performance 68020 devices are inside
fastchip fastchip
(
	.clk          (clk_114           ),
	.cyc          (cyc               ),
	.clk_sys      (clk_sys           ),

	.reset        (~cpu_rst | ~cpu_nrst_in ),  // follows the seam reset
	.sel          (fc_sel_i          ),
	.sel_ack      (fastchip_selack   ),
	.ready        (fastchip_ready    ),

	.addr         ({chip_addr,1'b0}  ),
	.din          (chip_din          ),
	.dout         (fastchip_dout     ),
	.lds          (~fc_lds_i         ),
	.uds          (~fc_uds_i         ),
	.rnw          (fc_rnw_i          ),
	.longword     (fc_lw_i           ),

	//RTG framebuffer control
	.rtg_ena      (FB_EN             ),
	.rtg_hsize    (FB_WIDTH          ),
	.rtg_vsize    (FB_HEIGHT         ),
	.rtg_format   (FB_FORMAT         ),
	.rtg_base     (FB_BASE           ),
	.rtg_stride   (FB_STRIDE         ),
	.rtg_pal_clk  (FB_PAL_CLK        ),
	.rtg_pal_dw   (FB_PAL_DOUT       ),
	.rtg_pal_dr   (FB_PAL_DIN        ),
	.rtg_pal_a    (FB_PAL_ADDR       ),
	.rtg_pal_wr   (FB_PAL_WR         ),
	.rtg_spr_a    (FB_SPRITE_ADDR    ),   // BigMig RTG scan-out sprite overlay
	.rtg_spr_d    (FB_SPRITE_DOUT    ),
	.rtg_spr_wr   (FB_SPRITE_WR      ),

	.ide_ena      (fc_ide_ena        ),  // the same net the bridge gates fc_sel with
	.ide_irq      (ide_f_irq         ),
	.ide_req      (ide_f_req         ),
	.ide_address  (ide_addr          ),
	.ide_write    (ide_wr            ),
	.ide_writedata(ide_dout          ),
	.ide_read     (ide_rd            ),
	.ide_readdata (ide_f_readdata    ),
	.ide_led      (ide_f_led         )
);


////////////////////////////  UART  //////////////////////////////////// 

wire uart_cts, uart_dsr, uart_rts, uart_dtr;
wire uart_tx, uart_rx;

wire hps_mpu = (uart_mode >= 3);

assign UART_RTS = ~hps_mpu & uart_rts;
assign UART_DTR = ~hps_mpu & uart_dtr;
assign uart_cts = ~hps_mpu & UART_CTS;
assign uart_dsr = ~hps_mpu & UART_DSR;
assign uart_rx  = uart_mode ? UART_RXD : midi_rx;
assign UART_TXD = (hps_mpu & mt32_use) | uart_tx;

///////////////////////////////////////////////////////////////////////

//// minimig top ////
wire  [1:0] cpucfg;
wire  [2:0] cachecfg;
wire  [6:0] memcfg;
wire        bootrom;   
wire [15:0] ram_data;      // sram data bus
wire [15:0] ramdata_in;    // sram data bus in
wire [47:0] chip48;        // big chip read
wire [23:1] ram_address;   // sram address bus
wire        _ram_bhe;      // sram upper byte select
wire        _ram_ble;      // sram lower byte select
wire        _ram_we;       // sram write enable
wire        _ram_oe;       // sram output enable

// chip-write posting buffer (chip_write_retry): bypassed here, transparent. A chip write can lose its SDRAM slot
// to an Agnus DMA cycle; the seam's chip-RAM writes take Via-B, which commits them.
localparam CHIP_WRITE_RETRY_EN = 1'b0;
wire        minimig_dbr;      // Agnus dbr, exposed from minimig.v
wire        minimig_ovl;      // Kickstart overlay, exposed from minimig.v (VIA-B decode)
wire [23:1] cw_ram_address;
wire [15:0] cw_ram_data;
wire        cw_ram_bhe, cw_ram_ble, cw_ram_we, cw_ram_oe;

chip_write_retry u_chip_write_retry
(
	.clk114   (clk_114              ),
	.c_7m     (c1                   ),
	.reset_n  (~reset_d             ),
	.bypass   (~CHIP_WRITE_RETRY_EN ),
	.dbr      (minimig_dbr          ),
	.in_addr  (ram_address          ),
	.in_data  (ram_data             ),
	.in_we    (_ram_we              ),
	.in_oe    (_ram_oe              ),
	.in_bhe   (_ram_bhe             ),
	.in_ble   (_ram_ble             ),
	.out_addr (cw_ram_address       ),
	.out_data (cw_ram_data          ),
	.out_we   (cw_ram_we            ),
	.out_oe   (cw_ram_oe            ),
	.out_bhe  (cw_ram_bhe           ),
	.out_ble  (cw_ram_ble           )
);

wire [14:0] ldata;         // left DAC data
wire [14:0] rdata;         // right DAC data
wire [9:0]  ldata_okk;     // left DAC data  (PWM vol version)
wire [9:0]  rdata_okk;     // right DAC data (PWM vol version)
wire        vs;
wire        hs;
wire  [1:0] ar;
// `ntsc` is declared with the clock switch above (its select).

// ram1's commit tap onto the DDRAM_* ports (see the DDRAM_* note after ram1's instance)
assign DDRAM_CLK      = clk_114;
assign DDRAM_WE       = ram1_mir_wr;
assign DDRAM_ADDR     = {ram1_mir_cpu, 4'd0, ram1_mir_addr};
assign DDRAM_DIN      = {48'd0, ram1_mir_dat};
assign DDRAM_BE       = {6'd0, ram1_mir_be};
assign DDRAM_BURSTCNT = {4'd0, ram1_write_busy, memcfg[1:0], minimig_ovl};
assign DDRAM_RD       = 1'b0;


minimig minimig
(
	//m68k pins
	.cpu_address  (chip_addr        ), // M68K address bus
	.cpu_data     (chip_dout        ), // M68K data bus
	.cpudata_in   (chip_din         ), // M68K data in
	._cpu_ipl     (chip_ipl         ), // M68K interrupt request
	._cpu_as      (chip_as          ), // M68K address strobe
	._cpu_uds     (chip_uds         ), // M68K upper data strobe
	._cpu_lds     (chip_lds         ), // M68K lower data strobe
	.cpu_r_w      (chip_rw          ), // M68K read / write
	._cpu_dtack   (chip_dtack       ), // M68K data acknowledge
	._cpu_reset   (cpu_rst          ), // M68K reset
	._cpu_reset_in(cpu_nrst_in      ), // M68K reset in: here the seam's stretched OVL[1] chipset reset
	.nmi_addr     (cpu_nmi_addr     ), // M68K NMI address

	//sram pins
	.ram_data     (ram_data         ), // SRAM data bus
	.ramdata_in   (ramdata_in       ), // SRAM data bus in
	.ram_address  (ram_address      ), // SRAM address bus
	._ram_bhe     (_ram_bhe         ), // SRAM upper byte select
	._ram_ble     (_ram_ble         ), // SRAM lower byte select
	._ram_we      (_ram_we          ), // SRAM write enable
	._ram_oe      (_ram_oe          ), // SRAM output enable
	.chip_dbr     (minimig_dbr      ), // Agnus dbr -> chip_write_retry
	.chip_ovl     (minimig_ovl      ), // Kickstart overlay -> bridge Via-B decode
	.chip48       (chip48           ), // big chipram read

	//system  pins
	.rst_ext      (reset_d          ), // reset from ctrl block
	.rst_out      (                 ), // minimig reset status
	.clk          (clk_sys          ), // output clock c1 ( 28.687500MHz)
	.clk7_en      (clk7_en          ), // 7MHz clock enable
	.clk7n_en     (clk7n_en         ), // 7MHz negedge clock enable
	.c1           (c1               ), // clk28m clock domain signal synchronous with clk signal
	.c3           (c3               ), // clk28m clock domain signal synchronous with clk signal delayed by 90 degrees
	.cck          (cck              ), // colour clock output (3.54 MHz)
	.eclk         (eclk             ), // 0.709379 MHz clock enable output (clk domain pulse)
	.cia_eclk     (cia_eclk         ), // the CIAs' E-clock at the configured rate

	//rs232 pins
	.rxd          (uart_rx          ), // RS232 receive
	.txd          (uart_tx          ), // RS232 send
	.cts          (uart_cts         ), // RS232 clear to send
	.rts          (uart_rts         ), // RS232 request to send
	.dtr          (uart_dtr         ), // RS232 Data Terminal Ready
	.dsr          (uart_dsr         ), // RS232 Data Set Ready
	.cd           (uart_dsr         ), // RS232 Carrier Detect
	.ri           (1                ), // RS232 Ring Indicator

	//I/O
	._joy1        (~JOY0            ), // joystick 1 [fire4,fire3,fire2,fire,up,down,left,right] (default mouse port)
	._joy2        (~JOY1            ), // joystick 2 [fire4,fire3,fire2,fire,up,down,left,right] (default joystick port)
	._joy3        (~JOY2            ), // joystick 1 [fire4,fire3,fire2,fire,up,down,left,right]
	._joy4        (~JOY3            ), // joystick 2 [fire4,fire3,fire2,fire,up,down,left,right]
	.joya1        (JOYA0            ),
	.joya2        (JOYA1            ),
	.mouse_btn    (mouse_buttons    ), // mouse buttons
	.kbd_mouse_data (kbd_mouse_data ), // mouse direction data, keycodes
	.kbd_mouse_type (kbd_mouse_type ), // type of data
	.kms_level    (kbd_mouse_level  ),
	.pwr_led      (pwr_led          ), // power led
	.fdd_led      (LED_USER         ),
	.hdd_led      (ide_c_led        ),
	.rtc          (RTC              ),

	//host controller interface (SPI)
	.IO_UIO       (io_uio           ),
	.IO_FPGA      (io_fpga          ),
	.IO_STROBE    (io_strobe        ),
	.IO_WAIT      (io_wait          ),
	.IO_DIN       (io_din           ),
	.IO_DOUT      (fpga_dout        ),

	//video
	._hsync       (hs               ), // horizontal sync
	._vsync       (vs               ), // vertical sync
	.field1       (field1           ),
	.lace         (lace             ),
	.red          (r                ), // red
	.green        (g                ), // green
	.blue         (b                ), // blue
	.hblank       (hblank           ),
	.vblank       (vbl              ),
	.ar           (ar               ),
	.scanline     (fx               ),
	//.ce_pix     (ce_pix           ),
	.res          (res              ),
	.ntsc         (ntsc             ),
	.beam_pal     (beam_pal         ), // the chipset clock select (Agnus' PAL bit)

	//audio
	.ldata        (ldata            ), // left DAC data
	.rdata        (rdata            ), // right DAC data
	.ldata_okk    (ldata_okk        ), // 9bit
	.rdata_okk    (rdata_okk        ), // 9bit

	.aud_mix      (AUDIO_MIX        ),

	//no Toccata sound card in the fabric
	//user i/o
	.cpucfg       (cpucfg           ), // CPU config
	.cachecfg     (cachecfg         ), // Cache config
	.memcfg       (memcfg           ), // memory config
	.bootrom      (bootrom          ), // bootrom mode. Needed here to tell tg68k to also mirror the 256k Kickstart 

	.ide_fast     (ide_fast         ),
	.ide_ext_irq  (ide_f_irq        ),
	.ide_ena      (ide_ena          ),
	.ide_req      (ide_c_req        ),
	.ide_address  (ide_addr         ),
	.ide_write    (ide_wr           ),
	.ide_writedata(ide_dout         ),
	.ide_read     (ide_rd           ),
	.ide_readdata (ide_c_readdata   ),
	.blt_turbo    (tblit_turbo      ),  // the Turbo Blitter (0 = the stock blitter)
	.blt_turbo_en (tblit_en         ),  // the Turbo Blitter's raw setting, for the bridge's DTACK (0 = stock)
	.blit_busy    (chip_blit_busy   )   // agnus blitter busy -> seam
);

// power led control
wire pwr_led;
reg [5:0] led_cnt;
reg led_dim;

always @ (posedge clk_sys) begin
  led_cnt <= led_cnt + 1'd1;
  led_dim <= |led_cnt[5:2];
end

assign LED_POWER[0] = pwr_led | ~led_dim;

assign FB_FORCE_BLANK = 0;

reg ce_out = 0;
always @(posedge CLK_VIDEO) begin
	reg [3:0] div;
	reg [3:0] add;
	reg [1:0] fs_res;
	reg old_vs;

	// explicit reset: `add` is loaded only on a vsync edge, so without it the pixel enable stalls until the first field
	if(reset_vid) begin
		div <= 0;
		add <= 1;
		fs_res <= 0;
		old_vs <= 0;
		ce_out <= 0;
	end
	else begin
		div <= div + add;
		if(~hblank & ~vblank) fs_res <= fs_res | res;

		old_vs <= vs;
		if(old_vs & ~vs) begin
			fs_res <= 0;
			div <= 0;
			add <= 1; // 7MHz
			if(fs_res[0]) add <= 2; // 14MHz
			if(fs_res[1] | (~status[42] & ~scandoubler)) add <= 4; // 28MHz
		end

		ce_out <= div[3] & !div[2:0];
	end
end

assign ce_pix = ce_out;

// declared above video_mixer, which uses vde: Quartus Pro drops a driver declared after an implicit net
reg  hde;
wire vde = ~(fvbl | svbl);

wire [7:0] red, green, blue, r,g,b;
wire lace, field1;
wire hblank, vbl;
wire vblank = vbl | ~vs;
reg  fhbl, fvbl, shbl, svbl;
wire hbl = fhbl | shbl | ~hs;

wire  [1:0] res;

wire [2:0] fx;
// no scandoubler: native rate on every output, the scaler does the rest (use vga_scaler=1 for VGA monitors)
wire       scandoubler = 1'b0;
wire [7:0] R,G,B;

video_mixer #(.LINE_LENGTH(2000), .HALF_DEPTH(0), .GAMMA(1)) video_mixer
(
	.*,
	// no HQ2x
	.hq2x(1'b0),
	.ce_pix(ce_out),
	.freeze_sync(),

	.R(r),
	.G(g),
	.B(b),
	.HSync(~hs),
	.VSync(~vs),
	.HBlank(~hde),
	.VBlank(~vde),

	.VGA_R(R),
	.VGA_G(G),
	.VGA_B(B)
);

assign CLK_VIDEO = clk_114;
assign VGA_F1    = field1;
assign VGA_R     = mt32_lcd ? {{2{mt32_lcd_pix}},R[7:2]} : R;
assign VGA_G     = mt32_lcd ? {{2{mt32_lcd_pix}},G[7:2]} : G;
assign VGA_B     = mt32_lcd ? {{2{mt32_lcd_pix}},B[7:2]} : B;

wire [12:0] arx,ary;
video_freak video_freak
(
	.*,
	.VGA_DE_IN(VGA_DE),
	.VGA_DE(),
	.ARX((!ar) ? 12'd4 : (ar - 1'd1)),
	.ARY((!ar) ? 12'd3 : 12'd0),
	.VIDEO_ARX(arx),
	.VIDEO_ARY(ary),
	.CROP_SIZE(0),
	.CROP_OFF(0),
	.SCALE(status[45:43])
);

reg [11:0] fb_arx, fb_ary;
always @(posedge CLK_VIDEO) begin
	reg [11:0] x, y, x1, y1;
	reg [1:0] cnt;
	
	cnt <= cnt + 1'd1;
	case(cnt)
		0: begin
				x1 <= FB_WIDTH;
				y1 <= FB_HEIGHT;
				x  <= FB_WIDTH;
				y  <= FB_HEIGHT;
			end

		1: if(x && ((x+x1) <= HDMI_WIDTH) && y && ((y+y1) <= HDMI_HEIGHT)) begin
				x <= x+x1;
				y <= y+y1;
				cnt <= 1;
			end

		2: begin
				fb_arx <= x;
				fb_ary <= y;
			end
	endcase
end

assign VIDEO_ARX = FB_EN ? {status[46], fb_arx} : arx;
assign VIDEO_ARY = FB_EN ? {status[46], fb_ary} : ary;

// keep the analog output CRT-safe while RTG owns the display: it is the sync train that matters, not the colour.
// FB_EN is latched on the native _vsync assertion edge, so the CRT gets whole fields into and out of the blank.
// MiSTer.ini vga_scaler=1 (or Main's own framebuffer on a direct-video box) still outranks this blank in sys_top.
reg fb_en_vga = 0;
always @(posedge CLK_VIDEO) begin
	reg fb_en_s, vs_d;

	fb_en_s <= FB_EN;
	vs_d    <= vs;
	if(vs_d & ~vs) fb_en_vga <= fb_en_s;
end

// only RTG modes above 480 lines are blanked; the rest reach the analog output
assign VGA_DISABLE = fb_en_vga & (FB_HEIGHT > 12'd480);

// no scanlines here (they also fed the scaler); the scaler's filters and shadow masks do it
assign VGA_SL = 2'd0;


wire sset;
wire [11:0] shbl_l, shbl_r;
wire [11:0] svbl_t, svbl_b;

// explicit resets (reset_vid): the blank measurers, the blank-adjust keys and the scr_* report Main reads start
// from known values, not power-up ones
reg  [11:0] hbl_l=0, hbl_r=0;
reg  [11:0] hsta, hend, hmax, hcnt;
reg  [11:0] hsize;
always @(posedge clk_sys) begin
	reg old_hs;
	reg old_hblank;

	if(reset_vid) begin
		old_hs <= 0;
		old_hblank <= 1;
		hcnt <= 0;
		hsta <= 0;
		hend <= 0;
		hmax <= 0;
		hsize <= 0;
		fhbl <= 1;
		shbl <= 0;
	end
	else begin
		old_hs <= hs;
		old_hblank <= hblank;

		hcnt <= hcnt + 1'd1;
		if(~hs) hcnt <= 0;

		if(old_hblank & ~hblank) hend <= hcnt;
		if(~old_hblank & hblank) hsta <= hcnt;
		if(old_hs & ~hs)         hmax <= hcnt;

		if(hcnt == hend+hbl_l-2'd2) shbl <= 0;
		if(hcnt == hsta+hbl_r-2'd2) shbl <= 1;

		//force hblank
		if(hcnt == 8)         fhbl <= 0;
		if(hcnt == hmax-4'd8) fhbl <= 1;
	
		if(~old_hblank & hblank & ~field1 & (vcnt == 1'd1)) hsize <= hcnt - hend;
	end
end

reg [11:0] vbl_t=0, vbl_b=0;
reg [11:0] vend, vmax, f1_vend, f1_vsize, vcnt, vs_end;
reg [11:0] vsize;
always @(posedge clk_sys) begin
	reg old_vs;
	reg old_vblank, old_hs, old_hbl;

	if(reset_vid) begin
		old_vs <= 0;
		old_hs <= 0;
		old_vblank <= 1;
		old_hbl <= 1;
		vcnt <= 0;
		vend <= 0;
		vmax <= 0;
		f1_vend <= 0;
		f1_vsize <= 0;
		vs_end <= 0;
		vsize <= 0;
		fvbl <= 1;
		svbl <= 0;
		hde <= 0;
	end
	else begin
		old_vs <= vs;
		old_hs <= hs;
		old_vblank <= vblank;
	
		if(old_hs & ~hs) vcnt <= vcnt + 1'd1;
		if(~old_vblank & vblank) vcnt <= 0;

		if(~lace | ~field1) begin
			if(old_vblank & ~vblank) vend <= vcnt;
			if(~old_vs & vs)         vs_end <= vcnt;
		
			if(~old_vblank & vblank) begin
				vmax <= vcnt;
				vsize <= vcnt - vend + f1_vsize;
				f1_vsize <= 0;
			end
		end
		else begin
			if(old_vblank & ~vblank) f1_vend <= vcnt;
			if(~old_vblank & vblank) begin
				f1_vsize <= vcnt - f1_vend;
			end
		end

		old_hbl <= hbl;
		if((old_hbl & ~hbl) | !vcnt) begin
			if(vcnt == vend+vbl_t) svbl <= 0;
			if(vcnt == (vbl_b[11] ? vmax+vbl_b : vbl_b) ) svbl <= 1;

			//force vblank
			if(vcnt == vmax-1)    fvbl <= 1;
			if(vcnt == vs_end+2)  fvbl <= 0;
		end
	
		hde <= ~hbl;
	end
end

always @(posedge clk_sys) begin
	reg old_level;
	reg alt;   // no initializer: Quartus Pro folds an initialised block-local; the reset sets it

	if(reset_vid) begin
		old_level <= 0;
		alt <= 0;
		vbl_t <= 0;
		vbl_b <= 0;
		hbl_l <= 0;
		hbl_r <= 0;
	end
	else begin
		old_level <= kbd_mouse_level;
		if((old_level ^ kbd_mouse_level) && (kbd_mouse_type==3)) begin
			if(kbd_mouse_data == 'h41) begin //backspace
				vbl_t <= 0; vbl_b <= 0;
				hbl_l <= 0; hbl_r <= 0;
			end
			else if(kbd_mouse_data == 'h4c) begin //up
				if(alt) vbl_b <= vbl_b + 1'd1;
				else    vbl_t <= vbl_t + 1'd1;
			end
			else if(kbd_mouse_data == 'h4d) begin //down
				if(alt) vbl_b <= vbl_b - 1'd1;
				else    vbl_t <= vbl_t - 1'd1;
			end
			else if(kbd_mouse_data == 'h4f) begin //left
				if(alt) hbl_r <= hbl_r + 3'd4;
				else    hbl_l <= hbl_l + 3'd4;
			end
			else if(kbd_mouse_data == 'h4e) begin //right
				if(alt) hbl_r <= hbl_r - 3'd4;
				else    hbl_l <= hbl_l - 3'd4;
			end
			else if(kbd_mouse_data == 'h64 || kbd_mouse_data == 'h65) begin //alt press
				alt <= 1;
			end
			else if(kbd_mouse_data == 'hE4 || kbd_mouse_data == 'hE5) begin //alt release
				alt <= 0;
			end
		end
	
		if(sset) begin
			vbl_t <= svbl_t; vbl_b <= svbl_b;
			hbl_l <= shbl_l; hbl_r <= shbl_r;
		end
	end
end


reg [11:0] scr_hbl_l, scr_hbl_r;
reg [11:0] scr_vbl_t, scr_vbl_b;
reg [11:0] scr_hsize, scr_vsize;
reg  [1:0] scr_res;
reg  [6:0] scr_flg;

always @(posedge clk_sys) begin
	reg old_vblank;

	if(reset_vid) begin
		old_vblank <= 1;
		scr_hbl_l <= 0;
		scr_hbl_r <= 0;
		scr_vbl_t <= 0;
		scr_vbl_b <= 0;
		scr_hsize <= 0;
		scr_vsize <= 0;
		scr_res <= 0;
		scr_flg <= 0;
	end
	else begin
		old_vblank <= vblank;
		if(old_vblank & ~vblank) begin
			scr_hbl_l <= hbl_l;
			scr_hbl_r <= hbl_r;
			scr_vbl_t <= vbl_t;
			scr_vbl_b <= vbl_b;
			scr_hsize <= hsize;
			scr_vsize <= vsize;
			scr_res   <= res;

			if(scr_res != res || scr_vsize != vsize || scr_hsize != hsize) scr_flg <= scr_flg + 1'd1;
		end
	end
end

////////////////////////////  MT32pi  ////////////////////////////////// 

wire        mt32_reset    = status[32] | reset;
wire        mt32_disable  = status[33];
wire        mt32_mode_req = status[34];
wire  [1:0] mt32_rom_req  = status[36:35];
wire  [7:0] mt32_sf_req   = status[39:37];
wire  [1:0] mt32_info     = status[41:40];
wire        midi_tx       = uart_tx;

wire [15:0] mt32_i2s_r, mt32_i2s_l;
wire  [7:0] mt32_mode, mt32_rom, mt32_sf;
wire        mt32_lcd_en, mt32_lcd_pix, mt32_lcd_update;
wire        midi_rx;

wire mt32_newmode;
wire mt32_available;
wire mt32_use  = mt32_available & ~mt32_disable;
wire mt32_mute = mt32_available &  mt32_disable;

mt32pi mt32pi
(
	.*,
	.CE_PIXEL(ce_pix_mt32),
	.reset(mt32_reset),
	.midi_tx(midi_tx | mt32_mute)
);

wire  [4:0] mt32_cfg = (mt32_mode == 'hA2) ? {mt32_sf[2:0],  2'b10} :
                       (mt32_mode == 'hA1) ? {mt32_rom[1:0], 2'b01} : 5'd0;

reg mt32_info_req;
reg [3:0] mt32_info_disp;
always @(posedge clk_sys) begin
	reg old_mode;

	old_mode <= mt32_newmode;
	mt32_info_req <= (old_mode ^ mt32_newmode) && (mt32_info == 1);
	
	mt32_info_disp <= (mt32_mode == 'hA2) ? (4'd1 + mt32_sf[2:0]) :
                     (mt32_mode == 'hA1 && mt32_rom == 0) ?  4'd9 :
                     (mt32_mode == 'hA1 && mt32_rom == 1) ?  4'd10 :
                     (mt32_mode == 'hA1 && mt32_rom == 2) ?  4'd11 : 4'd12;
end

reg mt32_lcd_on;
always @(posedge CLK_VIDEO) begin
	int to;
	reg old_update;

	old_update <= mt32_lcd_update;
	if(to) to <= to - 1;

	if(mt32_info == 2) mt32_lcd_on <= 1;
	else if(mt32_info != 3) mt32_lcd_on <= 0;
	else begin
		if(!to) mt32_lcd_on <= 0;
		if(old_update ^ mt32_lcd_update) begin
			mt32_lcd_on <= 1;
			to <= 114000000 * 2;
		end
	end
end

wire mt32_lcd = mt32_lcd_on & mt32_lcd_en;

reg ce_pix_mt32;
always @(posedge CLK_VIDEO) begin
	reg [3:0] div;
	
	div <= div + 1'd1;
	ce_pix_mt32 <= !div;
end

/* ------------------------------------------------------------------------------ */

wire flt_en    = ~status[48] ? pwr_led : status[47];
wire aud_1200  = status[49];
wire paula_pwm = status[50];

wire [15:0] paula_smp_l = (paula_pwm ? {ldata_okk[8:0], 7'b0} : {ldata[14:0], 1'b0});
wire [15:0] paula_smp_r = (paula_pwm ? {rdata_okk[8:0], 7'b0} : {rdata[14:0], 1'b0});

// LPF 4400Hz, 1st order, 6db/oct
wire [15:0] lpf4400_l, lpf4400_r;
IIR_filter #(0) lpf4400
(
	.clk(clk_sys),
	.reset(reset),

	.ce(clk7_en | clk7n_en),
	.sample_ce(1),

	.cx (40'd4304835800),
	.cx0(1),
	.cy0(-2088941),
	
	.input_l(paula_smp_l),
	.input_r(paula_smp_r),
	.output_l(lpf4400_l),
	.output_r(lpf4400_r)
);

wire [15:0] audm_l = aud_1200 ? paula_smp_l : lpf4400_l;
wire [15:0] audm_r = aud_1200 ? paula_smp_r : lpf4400_r;

// LPF 3000Hz 1st + 3400Hz 1st
wire [15:0] lpf3275_l, lpf3275_r;
IIR_filter #(0) lpf3275
(
	.clk(clk_sys),
	.reset(reset),

	.ce(clk7_en | clk7n_en),
	.sample_ce(1),

	.cx (40'd8536629),
	.cx0(2),
	.cx1(1),
	.cy0(-4182432),
	.cy1(2085297),

	.input_l(audm_l),
	.input_r(audm_r),
	.output_l(lpf3275_l),
	.output_r(lpf3275_r)
);

reg [15:0] aud_l, aud_r;
always @(posedge CLK_AUDIO) begin
	reg [15:0] old_l0, old_l1, old_r0, old_r1;

	old_l0 <= flt_en ? lpf3275_l : audm_l;
	old_l1 <= old_l0;
	if(old_l0 == old_l1) aud_l <= old_l1;

	old_r0 <= flt_en ? lpf3275_r : audm_r;
	old_r1 <= old_r0;
	if(old_r0 == old_r1) aud_r <= old_r1;
end

wire  [15:0] cdda_l;
wire  [15:0] cdda_r;
wire  [15:0] cdda_dout;
wire         cdda_req;
wire         cdda_wr;

// no CD audio in the fabric (nothing on this core plays it): hps_ext reports cdda_req 0
assign cdda_l   = 16'h0000;
assign cdda_r   = 16'h0000;
assign cdda_req = 1'b0;

reg [15:0] out_l, out_r;
always @(posedge CLK_AUDIO) begin
	reg [16:0] tmp_l, tmp_r;

	tmp_l <= {aud_l[15],aud_l} + (mt32_mute ? 17'd0 : {mt32_i2s_l[15],mt32_i2s_l}) + {cdda_l[15], cdda_l};
	tmp_r <= {aud_r[15],aud_r} + (mt32_mute ? 17'd0 : {mt32_i2s_r[15],mt32_i2s_r}) + {cdda_r[15], cdda_r};

	// clamp the output
	out_l <= (^tmp_l[16:15]) ? {tmp_l[16], {15{tmp_l[15]}}} : tmp_l[15:0];
	out_r <= (^tmp_r[16:15]) ? {tmp_r[16], {15{tmp_r[15]}}} : tmp_r[15:0];
end

assign AUDIO_S = 1;
assign AUDIO_L = out_l;
assign AUDIO_R = out_r;

endmodule
