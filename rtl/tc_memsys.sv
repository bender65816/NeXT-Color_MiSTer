//============================================================================
//  tc_memsys -- the memories behind tc_machine's platform beat port.
//
//    memsel 0  RAM   SDRAM through MacQuadra800's sdram_beat32 + sdram.sv
//                    (99 MHz, 16-byte line fills, posted write FIFO).
//                    mem_addr is already the SDRAM address (tc_machine maps
//                    the four $02000000-stride banks onto it).
//    memsel 1  ROM   rtl/tc_rom.sv (DDR3 $30200000 + 4 KB M10K line cache).
//    memsel 2  VRAM  rtl/tc_vram.sv (DDR3), which also owns the scan-out.
//
//  Both the MiSTer top (NeXT-Color.sv) and the Verilator full-machine sim
//  (verilator/sim.v) instantiate this, so the sim covers the real memory
//  glue (MacQuadra800's sim did not; its CLAUDE.md lists that as the gap).
//============================================================================

module tc_memsys
#(
	parameter RAM_HZ = 99000000           // clk_ram: SDRAM refresh spacing
)
(
	input             clk_sys,
	input             clk_ram,       // 3x clk_sys, same PLL, phase aligned
	input             clk_ram_ph,    // 3x clk_sys, +2.98 ns phase-shifted SDRAM_CLK
	input             clk_vid,
	input             reset,         // clk_sys (machine reset)
	input             reset_vid,     // clk_vid
	input             ddr_hold,      // clk_ram: Main's core reset (NeXT-Color.sv)
	input             sdram_init,    // hold the SDRAM controller in init (PLL not locked)

	// machine beat port
	input             mem_req,
	input             mem_write,
	input      [26:2] mem_addr,
	input       [3:0] mem_be,
	input      [31:0] mem_wdata,
	input       [1:0] mem_memsel,
	output     [31:0] mem_rdata,
	output            mem_ack,
	input             mem_wp_valid,
	input      [26:2] mem_wp_addr,
	input       [3:0] mem_wp_be,
	input      [31:0] mem_wp_data,
	output            mem_wq_room,
	input             mem_wp_vram,   // the push is a VRAM write (tc_vram's queue)
	output            mem_vwq_room,
	output            mem_line_valid,
	output     [26:4] mem_line_tag,
	output    [127:0] mem_line_data,
	output            mem_line_pending,
	output     [26:4] mem_line_pending_tag,
	output            mem_vline_ok,       // tc_vram's kept line, clk_sys copy
	output     [20:4] mem_vline_tag,
	output    [127:0] mem_vline_data,

	// boot ROM loader (while the machine is held in reset)
	input             rom_we,
	input      [16:1] rom_waddr,
	input      [15:0] rom_wdata,
	output            rom_ioctl_wait,

	// video
	input      [31:0] hreg,
	input      [31:0] vreg,
	input             video_enable,
	input       [2:0] pal_we,
	input       [9:0] pal_n,
	input       [7:0] pal_d,
	input             wtt_we,
	input       [3:0] wtt_n,
	input      [23:0] wtt_d,
	input      [20:0] bt_cfg,
	output            vbl_pulse,
	output      [7:0] vga_r,
	output      [7:0] vga_g,
	output      [7:0] vga_b,
	output            vga_hs,
	output            vga_vs,
	output            vga_de,

	// SDRAM pins
	inout      [15:0] SDRAM_DQ,
	output     [12:0] SDRAM_A,
	output            SDRAM_DQML,
	output            SDRAM_DQMH,
	output      [1:0] SDRAM_BA,
	output            SDRAM_nCS,
	output            SDRAM_nWE,
	output            SDRAM_nRAS,
	output            SDRAM_nCAS,
	output            SDRAM_CKE,
	output            SDRAM_CLK,

	// DDR3 (clk_ram)
	input             DDRAM_BUSY,
	output      [7:0] DDRAM_BURSTCNT,
	output     [28:0] DDRAM_ADDR,
	input      [63:0] DDRAM_DOUT,
	input             DDRAM_DOUT_READY,
	output            DDRAM_RD,
	output     [63:0] DDRAM_DIN,
	output      [7:0] DDRAM_BE,
	output            DDRAM_WE
);

wire is_ram  = (mem_memsel == 2'd0);
wire is_rom  = (mem_memsel == 2'd1);
wire is_vram = (mem_memsel == 2'd2);

//----------------------------------------------------------------------------
// RAM
//----------------------------------------------------------------------------
wire        sdr_ack;
wire [31:0] sdr_rdata;

sdram_beat32 #(.RAM_HZ(RAM_HZ)) sdr
(
	.init      (sdram_init),
	.clk_sys   (clk_sys),
	.clk_ram   (clk_ram),
	.clk_ram_ph(clk_ram_ph),

	.req       (mem_req && is_ram),
	.we        (mem_write),
	.addr      (mem_addr),
	.be        (mem_be),
	.wdata     (mem_wdata),
	.ack       (sdr_ack),
	.rdata     (sdr_rdata),
	.busy      (),
	.line_valid_o(mem_line_valid),
	.line_tag_o(mem_line_tag),
	.line_data_o(mem_line_data),
	.line_pending_o(mem_line_pending),
	.line_pending_tag_o(mem_line_pending_tag),
	.wp_valid  (mem_wp_valid && !mem_wp_vram),
	.wp_addr   (mem_wp_addr),
	.wp_be     (mem_wp_be),
	.wp_data   (mem_wp_data),
	.wq_room   (mem_wq_room),

	.SDRAM_DQ  (SDRAM_DQ),
	.SDRAM_A   (SDRAM_A),
	.SDRAM_DQML(SDRAM_DQML),
	.SDRAM_DQMH(SDRAM_DQMH),
	.SDRAM_BA  (SDRAM_BA),
	.SDRAM_nCS (SDRAM_nCS),
	.SDRAM_nWE (SDRAM_nWE),
	.SDRAM_nRAS(SDRAM_nRAS),
	.SDRAM_nCAS(SDRAM_nCAS),
	.SDRAM_CKE (SDRAM_CKE),
	.SDRAM_CLK (SDRAM_CLK)
);

//----------------------------------------------------------------------------
// ROM: 128 KB in DDR3 ($06040000..$06043FFF) with 4 KB M10K line cache.
//----------------------------------------------------------------------------
wire        rom_ack;
wire [31:0] rom_rdata;
wire        r_ddr_busy, r_ddr_dout_ready, r_ddr_rd, r_ddr_we;
wire  [7:0] r_ddr_burstcnt, r_ddr_be;
wire [28:0] r_ddr_addr;
wire [63:0] r_ddr_din;

tc_rom rom
(
	.clk_sys         (clk_sys),
	.clk_ram         (clk_ram),
	.reset           (reset),
	.ddr_hold        (ddr_hold),
	.we              (rom_we),
	.waddr           (rom_waddr),
	.wdata           (rom_wdata),
	.ioctl_wait      (rom_ioctl_wait),
	.req             (mem_req && is_rom),
	.raddr           (mem_addr[16:2]),
	.rdata           (rom_rdata),
	.ack             (rom_ack),
	.DDRAM_BUSY      (r_ddr_busy),
	.DDRAM_BURSTCNT  (r_ddr_burstcnt),
	.DDRAM_ADDR      (r_ddr_addr),
	.DDRAM_DOUT      (DDRAM_DOUT),
	.DDRAM_DOUT_READY(r_ddr_dout_ready),
	.DDRAM_RD        (r_ddr_rd),
	.DDRAM_DIN       (r_ddr_din),
	.DDRAM_BE        (r_ddr_be),
	.DDRAM_WE        (r_ddr_we)
);

//----------------------------------------------------------------------------
// VRAM + scan-out
//----------------------------------------------------------------------------
wire        vram_ack;
wire [31:0] vram_rdata;

wire        v_ddr_busy, v_ddr_dout_ready, v_ddr_rd, v_ddr_we;
wire  [7:0] v_ddr_burstcnt, v_ddr_be;
wire [28:0] v_ddr_addr;
wire [63:0] v_ddr_din;

tc_vram vram
(
	.clk_sys(clk_sys),
	.clk_ram(clk_ram),
	.clk_vid(clk_vid),
	.reset(reset),
	.reset_vid(reset_vid),
	.ddr_hold(ddr_hold),

	.req(mem_req && is_vram),
	.we(mem_write),
	.addr(mem_addr[20:2]),
	.be(mem_be),
	.wdata(mem_wdata),
	.ack(vram_ack),
	.rdata(vram_rdata),
	.wp_valid(mem_wp_valid && mem_wp_vram),
	.wp_addr(mem_wp_addr[20:2]),
	.wp_be(mem_wp_be),
	.wp_data(mem_wp_data),
	.wq_room(mem_vwq_room),
	.vl_ok(mem_vline_ok),
	.vl_tag(mem_vline_tag),
	.vl_data(mem_vline_data),

	.hreg(hreg),
	.vreg(vreg),
	.video_enable(video_enable),
	.pal_we(pal_we),
	.pal_n(pal_n),
	.pal_d(pal_d),
	.wtt_we(wtt_we),
	.wtt_n(wtt_n),
	.wtt_d(wtt_d),
	.bt_cfg(bt_cfg),
	.vbl_pulse(vbl_pulse),

	.vga_r(vga_r),
	.vga_g(vga_g),
	.vga_b(vga_b),
	.vga_hs(vga_hs),
	.vga_vs(vga_vs),
	.vga_de(vga_de),

	.DDRAM_BUSY(v_ddr_busy),
	.DDRAM_BURSTCNT(v_ddr_burstcnt),
	.DDRAM_ADDR(v_ddr_addr),
	.DDRAM_DOUT(DDRAM_DOUT),
	.DDRAM_DOUT_READY(v_ddr_dout_ready),
	.DDRAM_RD(v_ddr_rd),
	.DDRAM_DIN(v_ddr_din),
	.DDRAM_BE(v_ddr_be),
	.DDRAM_WE(v_ddr_we)
);

//----------------------------------------------------------------------------
// DDR3 arbiter (clk_ram): port A = tc_vram (default owner), port B = tc_rom
//----------------------------------------------------------------------------
reg       arb_b_owns;
reg       arb_rd_pend;
reg       arb_drain;
reg [7:0] arb_beats;
initial begin
	arb_b_owns  = 1'b0;
	arb_rd_pend = 1'b0;
	arb_drain   = 1'b0;
	arb_beats   = 8'd0;
end

wire       arb_block     = ddr_hold | arb_drain;
wire       arb_cur_rd    = arb_b_owns ? r_ddr_rd       : v_ddr_rd;
wire [7:0] arb_cur_burst = arb_b_owns ? r_ddr_burstcnt : v_ddr_burstcnt;

assign DDRAM_ADDR       = arb_b_owns ? r_ddr_addr     : v_ddr_addr;
assign DDRAM_DIN        = arb_b_owns ? r_ddr_din      : v_ddr_din;
assign DDRAM_BE         = arb_b_owns ? r_ddr_be       : v_ddr_be;
assign DDRAM_BURSTCNT   = arb_b_owns ? r_ddr_burstcnt : v_ddr_burstcnt;
assign DDRAM_RD         = arb_block  ? 1'b0           : (arb_b_owns ? r_ddr_rd : v_ddr_rd);
assign DDRAM_WE         = arb_block  ? 1'b0           : (arb_b_owns ? r_ddr_we : v_ddr_we);
assign v_ddr_busy       =  arb_b_owns | arb_block | DDRAM_BUSY;
assign r_ddr_busy       = ~arb_b_owns | arb_block | DDRAM_BUSY;
assign v_ddr_dout_ready = ~arb_b_owns & ~arb_block & DDRAM_DOUT_READY;
assign r_ddr_dout_ready =  arb_b_owns & ~arb_block & DDRAM_DOUT_READY;

always @(posedge clk_ram) begin
	if (!arb_block && arb_cur_rd && !DDRAM_BUSY) begin
		arb_rd_pend <= 1'b1;
		arb_beats   <= (arb_cur_burst == 8'd0) ? 8'd1 : arb_cur_burst;
	end else if (DDRAM_DOUT_READY && arb_rd_pend) begin
		if (arb_beats <= 8'd1) begin
			arb_rd_pend <= 1'b0;
			arb_drain   <= 1'b0;
		end
		arb_beats <= arb_beats - 8'd1;
	end

	if (ddr_hold) begin
		arb_b_owns <= 1'b0;
		if (arb_rd_pend && !(DDRAM_DOUT_READY && arb_beats <= 8'd1))
			arb_drain <= 1'b1;
		else
			arb_drain <= 1'b0;
	end else if (!arb_drain) begin
		if (!arb_b_owns) begin
			if (!v_ddr_rd && !v_ddr_we && !arb_rd_pend && (r_ddr_rd || r_ddr_we))
				arb_b_owns <= 1'b1;
		end else begin
			if (r_ddr_we && !DDRAM_BUSY)
				arb_b_owns <= 1'b0;
			else if (DDRAM_DOUT_READY && arb_rd_pend && arb_beats <= 8'd1)
				arb_b_owns <= 1'b0;
			else if (!r_ddr_rd && !r_ddr_we && !arb_rd_pend)
				arb_b_owns <= 1'b0;
		end
	end
end

assign mem_ack   = sdr_ack | rom_ack | vram_ack;
assign mem_rdata = sdr_ack ? sdr_rdata : rom_ack ? rom_rdata : vram_rdata;

endmodule
