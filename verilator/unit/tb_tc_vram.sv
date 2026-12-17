// tb_tc_vram -- unit bench of the CPU beat port of rtl/tc_vram.sv, against
// the DDR3 model ddr3_model.sv (random BUSY), clk_sys 33 MHz / clk_ram 99 MHz
// phase aligned as on the board.
//
// The requester plays tc_machine's S_IDLE/S_MEM loop: req registered, dropped
// on the edge that sees ack, raised again for the next beat one edge later.
// Checks: exactly one ack per request and none without one; read data
// against a shadow copy (kept-line hits and misses, writes into the kept
// line, byte enables); the DDR3 contents at the end.  Reports clk_sys per
// beat for a longword fill, with the scan-out idle (clk_vid stopped after
// lines 0 and 1) and running (1120x832 power-on timing).
`timescale 1ns/1ps

module tb_tc_vram;

reg clk_sys = 0, clk_ram = 0, clk_vid = 0;
reg vid_run = 0;
always #15 clk_sys = ~clk_sys;          // 33.3 MHz
always #5  clk_ram = ~clk_ram;          // 100 MHz, rising edges aligned with clk_sys
always #5  if (vid_run) clk_vid = ~clk_vid;

reg         reset = 1, reset_vid = 1;
reg         req = 0, we = 0;
reg  [20:2] addr = 0;
reg   [3:0] be = 0;
reg  [31:0] wdata = 0;
wire        ack;
wire [31:0] rdata;
// direct push (tc_machine's store path)
reg         wp_valid = 0;
reg  [20:2] wp_addr = 0;
reg   [3:0] wp_be = 0;
reg  [31:0] wp_data = 0;
wire        wq_room;

wire        DDRAM_BUSY, DDRAM_DOUT_READY, DDRAM_RD, DDRAM_WE;
wire  [7:0] DDRAM_BURSTCNT, DDRAM_BE;
wire [28:0] DDRAM_ADDR;
wire [63:0] DDRAM_DOUT, DDRAM_DIN;
wire  [7:0] vga_r, vga_g, vga_b;
wire        vga_hs, vga_vs, vga_de, vbl_pulse;

reg         dac_stb = 0, dac_we = 0;
reg   [3:0] dac_be = 0;
reg  [31:0] dac_wdata = 0;
wire [31:0] dac_rdata;
wire        dac_ack;
wire  [2:0] pal_we;
wire  [9:0] pal_n;
wire  [7:0] pal_d;
wire        wtt_we;
wire  [3:0] wtt_n;
wire [23:0] wtt_d;
wire [20:0] bt_cfg;
reg         dac_vbl = 0;

tc_bt463 dac (
	.clk(clk_sys), .reset(reset), .vbl_pulse(vbl_pulse | dac_vbl),
	.stb(dac_stb), .we(dac_we), .be(dac_be), .wdata(dac_wdata),
	.rdata(dac_rdata), .ack(dac_ack),
	.pal_we(pal_we), .pal_n(pal_n), .pal_d(pal_d),
	.wtt_we(wtt_we), .wtt_n(wtt_n), .wtt_d(wtt_d), .bt_cfg(bt_cfg)
);

tc_vram dut (
	.clk_sys(clk_sys), .clk_ram(clk_ram), .clk_vid(clk_vid),
	.reset(reset), .reset_vid(reset_vid), .ddr_hold(1'b0),
	.req(req), .we(we), .addr(addr), .be(be), .wdata(wdata),
	.ack(ack), .rdata(rdata),
	.wp_valid(wp_valid), .wp_addr(wp_addr), .wp_be(wp_be), .wp_data(wp_data), .wq_room(wq_room),
	.hreg(32'h31048118), .vreg(32'h10430340), .video_enable(1'b1),
	.pal_we(pal_we), .pal_n(pal_n), .pal_d(pal_d),
	.wtt_we(wtt_we), .wtt_n(wtt_n), .wtt_d(wtt_d), .bt_cfg(bt_cfg),
	.vbl_pulse(vbl_pulse),
	.vga_r(vga_r), .vga_g(vga_g), .vga_b(vga_b),
	.vga_hs(vga_hs), .vga_vs(vga_vs), .vga_de(vga_de),
	.DDRAM_BUSY(DDRAM_BUSY), .DDRAM_BURSTCNT(DDRAM_BURSTCNT), .DDRAM_ADDR(DDRAM_ADDR),
	.DDRAM_DOUT(DDRAM_DOUT), .DDRAM_DOUT_READY(DDRAM_DOUT_READY), .DDRAM_RD(DDRAM_RD),
	.DDRAM_DIN(DDRAM_DIN), .DDRAM_BE(DDRAM_BE), .DDRAM_WE(DDRAM_WE)
);

wire [63:0] peek_data;
ddr3_model ddr (
	.clk(clk_ram), .busy(DDRAM_BUSY), .burstcnt(DDRAM_BURSTCNT), .addr(DDRAM_ADDR),
	.dout(DDRAM_DOUT), .dout_ready(DDRAM_DOUT_READY), .rd(DDRAM_RD),
	.din(DDRAM_DIN), .be(DDRAM_BE), .we(DDRAM_WE),
	.peek_addr(18'd0), .peek_data(peek_data),
	.poke_en(1'b0), .poke_addr(18'd0), .poke_data(64'd0)
);

integer errors = 0;
integer issued = 0, acks = 0;

// the shadow: 256 longwords at VRAM $40000
localparam [20:2] SBASE = 19'h10000;
reg [31:0] shadow [0:255];
integer i;
initial for (i = 0; i < 256; i = i + 1) shadow[i] = 32'd0;

// ack accounting: a stray ack shows as a count mismatch at the end, or as an
// early completion of a later beat (wrong read data)
reg req_d = 0;
always @(posedge clk_sys) begin
	req_d <= req;
	if (!reset && ack) begin
		acks = acks + 1;
		if (!req_d) begin
			$display("ERROR %0t: ack with no request up", $time);
			errors = errors + 1;
		end
	end
end

task automatic beat(input bit w, input [20:2] a, input [3:0] b, input [31:0] d, output [31:0] q);
	begin
		@(posedge clk_sys);
		req <= 1; we <= w; addr <= a; be <= b; wdata <= d;
		issued = issued + 1;
		@(posedge clk_sys);
		while (!ack) @(posedge clk_sys);
		q = rdata;
		req <= 0;                       // dropped on the edge that sees ack
	end
endtask

// a direct push as tc_machine makes it: decided on an edge that saw
// wq_room, valid for exactly one clock
task automatic dpush(input [20:2] a, input [3:0] b, input [31:0] d);
	begin
		@(posedge clk_sys);
		while (!wq_room) @(posedge clk_sys);
		wp_valid <= 1; wp_addr <= a; wp_be <= b; wp_data <= d;
		@(posedge clk_sys);
		wp_valid <= 0;
	end
endtask

// back-to-back direct pushes: the next one is decided on the edge that
// drives the previous one (one per clock while wq_room holds)
task automatic dfill(input [20:2] a0, input integer n, output integer cyc);
	integer k;
	time t0;
	begin
		@(posedge clk_sys);
		t0 = $time;
		k = 0;
		while (k < n) begin
			if (wq_room) begin
				wp_valid <= 1; wp_addr <= a0 + k; wp_be <= 4'hF; wp_data <= 32'h5A000000 + k;
				k = k + 1;
			end
			else wp_valid <= 0;
			@(posedge clk_sys);
		end
		wp_valid <= 0;
		cyc = ($time - t0) / 30;
	end
endtask

function automatic [31:0] merge(input [31:0] o, input [31:0] n, input [3:0] b);
	merge = {b[3] ? n[31:24] : o[31:24], b[2] ? n[23:16] : o[23:16],
	         b[1] ? n[15:8]  : o[15:8],  b[0] ? n[7:0]   : o[7:0]};
endfunction

task automatic random_mix(input integer n);
	integer k, idx;
	reg [31:0] q, d;
	reg  [3:0] b;
	bit        w;
	begin
		for (k = 0; k < n; k = k + 1) begin
			idx = $urandom_range(0, 255);
			w   = $urandom_range(0, 1);
			if (w) begin
				d = $urandom;
				case ($urandom_range(0, 3))
				0: b = 4'hF;
				1: b = 4'b1100 >> (2 * $urandom_range(0, 1));
				2: b = 4'b0001 << $urandom_range(0, 3);
				default: b = $urandom_range(1, 15);
				endcase
				if ($urandom_range(0, 1)) dpush(SBASE + idx, b, d);
				else                      beat(1, SBASE + idx, b, d, q);
				shadow[idx] = merge(shadow[idx], d, b);
			end
			else begin
				beat(0, SBASE + idx, 4'hF, 32'd0, q);
				if (q !== shadow[idx]) begin
					$display("ERROR %0t: read [%0d] = %08X, expected %08X", $time, idx, q, shadow[idx]);
					errors = errors + 1;
				end
			end
		end
	end
endtask

// a longword fill of n beats from VRAM long address a0; returns clk_sys cycles
task automatic fill(input [20:2] a0, input integer n, output integer cyc);
	integer k;
	reg [31:0] q;
	time t0;
	begin
		@(posedge clk_sys);
		t0 = $time;
		for (k = 0; k < n; k = k + 1) beat(1, a0 + k, 4'hF, 32'hA5000000 + k, q);
		cyc = ($time - t0) / 30;
	end
endtask

task automatic check_ddr;
	integer k;
	reg [63:0] w;
	reg [31:0] l;
	begin
		repeat (20) @(posedge clk_sys);     // a posted write may still be on its way
		for (k = 0; k < 256; k = k + 1) begin
			w = ddr.mem[(SBASE + k) >> 1];
			l = k[0] ? w[63:32] : w[31:0];
			l = {l[7:0], l[15:8], l[23:16], l[31:24]};
			if (l !== shadow[k]) begin
				$display("ERROR: DDR3 [%0d] = %08X, expected %08X", k, l, shadow[k]);
				errors = errors + 1;
			end
		end
	end
endtask

// queue coverage (tc_vram's posted-write queue): deepest fill, cycles full
integer wq_max = 0, wq_full_cyc = 0;
always @(posedge clk_sys) begin
	if (4'(dut.wq_wp - dut.wq_rp_sys) > wq_max) wq_max = 4'(dut.wq_wp - dut.wq_rp_sys);
	if (dut.wq_full && req && we) wq_full_cyc = wq_full_cyc + 1;
end

integer c_idle, c_vid, d_idle, d_vid;
localparam integer N = 4000;

task automatic dac_bus(input bit w, input [3:0] b, input [31:0] d, output [31:0] q);
	integer g;
	begin
		@(posedge clk_sys);
		dac_stb <= 1; dac_we <= w; dac_be <= b; dac_wdata <= d;
		@(posedge clk_sys);
		dac_stb <= 0; dac_we <= 0; dac_be <= 0;
		g = 0;
		while (!dac_ack && g < 16) begin @(posedge clk_sys); g = g + 1; end
		if (!dac_ack) begin $display("ERROR: dac_ack timeout"); errors = errors + 1; end
		q = dac_rdata;
	end
endtask

task automatic dac_addr(input [11:0] a);
	reg [31:0] dummy;
	dac_bus(1, 4'b1100, {a[7:0], 4'd0, a[11:8], 16'd0}, dummy);
endtask

task automatic dac_wreg(input [11:0] a, input [7:0] v);
	reg [31:0] dummy;
	dac_bus(1, 4'b1110, {a[7:0], 4'd0, a[11:8], v, 8'd0}, dummy);
endtask

task automatic dac_wwtt(input [3:0] idx_w, input [23:0] wv);
	reg [31:0] dummy;
	dac_addr({8'h30, idx_w});
	dac_bus(1, 4'b0010, {16'd0, wv[7:0],   8'd0}, dummy);
	dac_bus(1, 4'b0010, {16'd0, wv[15:8],  8'd0}, dummy);
	dac_bus(1, 4'b0010, {16'd0, wv[23:16], 8'd0}, dummy);
endtask

task automatic dac_wpal(input [9:0] idx_p, input [7:0] r, input [7:0] g, input [7:0] b);
	reg [31:0] dummy;
	dac_addr({2'b00, idx_p});
	dac_bus(1, 4'b0001, {24'd0, r}, dummy);
	dac_bus(1, 4'b0001, {24'd0, g}, dummy);
	dac_bus(1, 4'b0001, {24'd0, b}, dummy);
endtask

task automatic dac_wccr(input [1:0] idx_c, input [7:0] r, input [7:0] g, input [7:0] b);
	reg [31:0] dummy;
	dac_addr({10'h040, idx_c});
	dac_bus(1, 4'b0010, {16'd0, r, 8'd0}, dummy);
	dac_bus(1, 4'b0010, {16'd0, g, 8'd0}, dummy);
	dac_bus(1, 4'b0010, {16'd0, b, 8'd0}, dummy);
endtask

initial begin
	repeat (4) @(posedge clk_sys);
	reset <= 0;
	reset_vid <= 0;
	// let the engine fetch lines 0 and 1 (clk_vid stopped: no more lines wanted)
	repeat (2000) @(posedge clk_sys);

	random_mix(3000);
	check_ddr();

	fill(19'h20000, N, c_idle);
	$display("fill, scan-out idle:    %0d beats, %0d clk_sys, %0.2f clk_sys/beat", N, c_idle, c_idle * 1.0 / N);
	dfill(19'h28000, N, d_idle);
	$display("direct, scan-out idle:  %0d pushes, %0d clk_sys, %0.2f clk_sys/push", N, d_idle, d_idle * 1.0 / N);

	vid_run = 1;
	repeat (40000) @(posedge clk_sys);  // into the visible frame, fetch running
	fill(19'h30000, N, c_vid);
	$display("fill, scan-out running: %0d beats, %0d clk_sys, %0.2f clk_sys/beat", N, c_vid, c_vid * 1.0 / N);
	dfill(19'h38000, N, d_vid);
	$display("direct, scan-out running: %0d pushes, %0d clk_sys, %0.2f clk_sys/push", N, d_vid, d_vid * 1.0 / N);

	random_mix(3000);
	check_ddr();
	repeat (50) @(posedge clk_sys);
	for (i = 0; i < N; i = i + 1) begin : dchk
		reg [63:0] w;
		reg [31:0] l, e;
		reg [20:2] a;
		a = 19'h38000 + i;
		w = ddr.mem[a >> 1];
		l = a[2] ? w[63:32] : w[31:0];
		l = {l[7:0], l[15:8], l[23:16], l[31:24]};
		e = 32'h5A000000 + i;
		if (l !== e) begin
			if (errors < 10) $display("ERROR: direct fill [%0d] = %08X, expected %08X", i, l, e);
			errors = errors + 1;
		end
	end
	if (acks != issued) begin
		$display("ERROR: %0d acks for %0d requests", acks, issued);
		errors = errors + 1;
	end

	begin : bt463_scanout_tests
		reg [31:0] q32;
		reg [23:0] cap [0:7];
		integer px;

		dac_addr(12'h200);
		dac_bus(0, 4'b1110, 32'd0, q32);
		if (q32[31:8] !== 24'h00022A) begin
			$display("ERROR: Bt463 24-bit read addr+ID = %06X, expected 00022A", q32[31:8]);
			errors = errors + 1;
		end

		dac_wccr(2'd2, 8'h12, 8'h34, 8'h56);
		dac_addr(12'h102);
		dac_bus(0, 4'b0010, 32'd0, q32);
		if (q32[15:8] !== 8'h12) begin
			$display("ERROR: CCR $102 readback R=%02X, expected 12", q32[15:8]);
			errors = errors + 1;
		end

		dac_wreg(12'h201, 8'h44);
		dac_wreg(12'h202, 8'h0A);
		dac_wreg(12'h205, 8'hF0);
		dac_wreg(12'h206, 8'hF0);
		dac_wreg(12'h207, 8'hF0);
		dac_wreg(12'h209, 8'hF0);

		dac_wwtt(4'h0, 24'h000100);
		dac_wwtt(4'h1, 24'h200100);
		dac_wwtt(4'h2, 24'h000284);
		dac_wwtt(4'h3, 24'h800100);
		dac_wwtt(4'h4, 24'h01F304);

		dac_wpal(10'h080, 8'hA1, 8'h00, 8'h00);
		dac_wpal(10'h040, 8'h00, 8'hB2, 8'h00);
		dac_wpal(10'h020, 8'h00, 8'h00, 8'hC3);
		dac_wpal(10'h180, 8'h11, 8'h00, 8'h00);
		dac_wpal(10'h140, 8'h00, 8'h22, 8'h00);
		dac_wpal(10'h120, 8'h00, 8'h00, 8'h33);
		dac_wpal(10'h005, 8'hDE, 8'hAD, 8'hBE);
		dac_wpal(10'h204, 8'h77, 8'h88, 8'h99);
		dac_wccr(2'd0,    8'hCA, 8'hFE, 8'h01);

		beat(1, 19'd0, 4'hF, {16'h8420, 16'h8421}, q32);
		beat(1, 19'd1, 4'hF, {16'h5002, 16'h9633}, q32);
		beat(1, 19'd2, 4'hF, {16'h123E, 16'h5404}, q32);

		@(posedge vbl_pulse);
		while (!vga_de) @(negedge clk_vid);
		for (px = 0; px < 6; px = px + 1) begin
			cap[px] = {vga_r, vga_g, vga_b};
			@(negedge clk_vid);
		end

		if (cap[0] !== 24'hA1B2C3) begin $display("ERROR: WTT0 truecolor = %06X, exp A1B2C3", cap[0]); errors = errors + 1; end
		if (cap[1] !== 24'h112233) begin $display("ERROR: WTT1 bank1     = %06X, exp 112233", cap[1]); errors = errors + 1; end
		if (cap[2] !== 24'hDEADBE) begin $display("ERROR: WTT2 pseudocol = %06X, exp DEADBE", cap[2]); errors = errors + 1; end
		if (cap[3] !== 24'h906030) begin $display("ERROR: WTT3 bypass    = %06X, exp 906030", cap[3]); errors = errors + 1; end
		if (cap[4] !== 24'hCAFE01) begin $display("ERROR: WT=E cursor0   = %06X, exp CAFE01", cap[4]); errors = errors + 1; end
		if (cap[5] !== 24'h778899) begin $display("ERROR: WTT4 overlay   = %06X, exp 778899", cap[5]); errors = errors + 1; end

		repeat (15) begin
			@(posedge clk_sys); dac_vbl <= 1;
			@(posedge clk_sys); dac_vbl <= 0;
		end
		@(posedge vbl_pulse);
		while (!vga_de) @(negedge clk_vid);
		cap[0] = {vga_r, vga_g, vga_b};
		if (cap[0] !== 24'h00B2C3) begin
			$display("ERROR: blink-off R plane = %06X, exp 00B2C3", cap[0]);
			errors = errors + 1;
		end
	end

	$display("write queue: deepest %0d of 8, %0d clk_sys with a write waiting on a full queue", wq_max, wq_full_cyc);
	if (errors == 0) $display("PASS tb_tc_vram");
	else             $display("FAIL tb_tc_vram: %0d errors", errors);
	$finish;
end

endmodule
