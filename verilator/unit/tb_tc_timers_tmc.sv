`timescale 1ns/1ps

module tb_tc_timers_tmc;

localparam integer CLK_HZ = 4000000;

reg clk = 1'b0;
always #5 clk = ~clk;

reg         reset = 1'b1;
reg         tim_stb = 1'b0, tim_we = 1'b0, tim_hc = 1'b0, tim_a2 = 1'b0;
reg   [3:0] tim_be = 4'd0;
reg  [31:0] tim_wdata = 32'd0;
wire [31:0] tim_rdata;
wire        tim_ack, int_timer;

reg         tmc_stb = 1'b0, tmc_we = 1'b0;
reg  [15:2] tmc_addr = 14'd0;
reg   [3:0] tmc_be = 4'd0;
reg  [31:0] tmc_wdata = 32'd0;
wire [31:0] tmc_rdata, hreg, vreg, tmc_ctrl;
wire        tmc_ack, tmc_berr, video_enable, int_video, int_nmi;
reg         vbl_pulse = 1'b0;

tc_timers #(.CLK_HZ(CLK_HZ)) u_tim (
	.clk(clk), .reset(reset),
	.stb(tim_stb), .we(tim_we), .sel_hc(tim_hc), .a2(tim_a2),
	.be(tim_be[3:2]), .wdata(tim_wdata[31:16]), .rdata(tim_rdata), .ack(tim_ack),
	.int_timer(int_timer)
);

tc_tmc #(.CLK_HZ(CLK_HZ)) u_tmc (
	.clk(clk), .reset(reset),
	.stb(tmc_stb), .we(tmc_we), .addr(tmc_addr), .be(tmc_be), .wdata(tmc_wdata),
	.rdata(tmc_rdata), .ack(tmc_ack), .berr(tmc_berr),
	.vbl_pulse(vbl_pulse),
	.hreg(hreg), .vreg(vreg), .video_enable(video_enable),
	.int_video(int_video), .int_nmi(int_nmi), .control(tmc_ctrl)
);

int checks = 0, errors = 0;

task automatic check(input bit cond, input string msg);
	checks++;
	if (!cond) begin
		errors++;
		$display("FAIL: %s", msg);
	end
endtask

task automatic tim_bus(input bit w, input bit hc, input bit a2, input [3:0] b, input [31:0] d, output [31:0] q);
	@(posedge clk);
	tim_stb <= 1'b1; tim_we <= w; tim_hc <= hc; tim_a2 <= a2; tim_be <= b; tim_wdata <= d;
	@(posedge clk);
	tim_stb <= 1'b0; tim_we <= 1'b0; tim_be <= 4'd0;
	while (!tim_ack) @(posedge clk);
	q = tim_rdata;
endtask

task automatic tmc_bus(input bit w, input [15:0] a, input [3:0] b, input [31:0] d, output [31:0] q, output bit err);
	@(posedge clk);
	tmc_stb <= 1'b1; tmc_we <= w; tmc_addr <= a[15:2]; tmc_be <= b; tmc_wdata <= d;
	@(posedge clk);
	tmc_stb <= 1'b0; tmc_we <= 1'b0; tmc_be <= 4'd0;
	while (!tmc_ack) @(posedge clk);
	q   = tmc_rdata;
	err = tmc_berr;
endtask

initial begin : main
	reg [31:0] q0, q1;
	bit err;

	repeat (4) @(posedge clk);
	reset <= 1'b0;
	repeat (4) @(posedge clk);

	tim_bus(0, 1, 0, 4'b1100, 32'd0, q0);
	check(q0[31:16] == 16'hFFFF, $sformatf("hardclock reset counter = %04x", q0[31:16]));
	check(hreg == 32'h31048118 && vreg == 32'h10430340 && tmc_ctrl == 32'h0D17038F && !int_nmi,
	      "TMC reset registers match hardware");

	tim_bus(1, 0, 0, 4'b0111, 32'd0, q0);
	repeat (20) @(posedge clk);
	tim_bus(0, 0, 0, 4'b1000, 32'd0, q0);
	check(q0[19:0] != 20'd0, "evc ignored write without be[3]");
	tim_bus(1, 0, 0, 4'b1000, 32'd0, q0);
	tim_bus(0, 0, 0, 4'b1000, 32'd0, q0);
	check(q0[19:0] <= 20'd1, "evc cleared by write with be[3]");

	tim_bus(1, 1, 0, 4'b1100, 32'h000A_0000, q0);
	tim_bus(1, 1, 1, 4'b1000, 32'hC000_0000, q0);
	repeat (16) @(posedge clk);
	tim_bus(0, 1, 0, 4'b1100, 32'd0, q0);
	check(q0[31:16] > 16'd0 && q0[31:16] < 16'h000A, $sformatf("hardclock live countdown = %04x", q0[31:16]));
	repeat (40) @(posedge clk);
	check(int_timer, "hardclock raised int_timer");

	tim_bus(0, 1, 1, 4'b0100, 32'd0, q0);
	check(int_timer, "reading $02016005 (!be[3]) does not clear int_timer");
	tim_bus(1, 1, 1, 4'b1000, 32'h8000_0000, q0);
	check(!int_timer, "writing CSR $02016004 clears int_timer");

	tmc_bus(1, 16'h0080, 4'hF, 32'hFE00_0000, q0, err);
	tmc_bus(0, 16'h0080, 4'hF, 32'd0, q0, err);
	check(!err && q0 == 32'hFE00_0000 && video_enable, $sformatf("VIR stores full byte 0: %08x", q0));

	@(posedge clk);
	vbl_pulse <= 1'b1;
	tmc_stb <= 1'b1; tmc_we <= 1'b1; tmc_addr <= 14'h0020; tmc_be <= 4'hF; tmc_wdata <= 32'h0700_0000;
	@(posedge clk);
	vbl_pulse <= 1'b0;
	tmc_stb <= 1'b0; tmc_we <= 1'b0; tmc_be <= 4'd0;
	@(posedge clk);
	check(!int_video, "simultaneous CPU VIR clear wins over vbl_pulse");

	tmc_bus(0, 16'h8100, 4'hF, 32'd0, q0, err);
	check(!err && q0 == 32'd0, "$02208100 reads 0 without bus error");

	tmc_bus(1, 16'h8008, 4'b0001, 32'h0000_00FF, q0, err);
	check(err, "ADB byte write raises bus error");
	tmc_bus(1, 16'h8008, 4'b0011, 32'h0000_FFFF, q0, err);
	check(err, "ADB word write raises bus error");

	tmc_bus(1, 16'h8008, 4'hF, 32'hA5A5_000F, q0, err);
	tmc_bus(0, 16'h8008, 4'hF, 32'd0, q0, err);
	check(!err && q0 == 32'hA5A5_000F, $sformatf("ADB 32-bit intmask = %08x", q0));

	tmc_bus(0, 16'h8010, 4'hF, 32'd0, q0, err);
	check(err, "ADB read of write-only SETINT +10 raises bus error");
	tmc_bus(0, 16'h8020, 4'hF, 32'd0, q0, err);
	check(err, "ADB read of write-only CTRL +20 raises bus error");

	tmc_bus(1, 16'h8020, 4'hF, 32'h0000_0008, q0, err);
	tmc_bus(0, 16'h8028, 4'hF, 32'd0, q0, err);
	check((q0 & 32'h10) != 0, $sformatf("ADB RESET busy status = %08x", q0));
	tmc_bus(1, 16'h8020, 4'hF, 32'h0000_0001, q0, err);
	tmc_bus(0, 16'h8000, 4'hF, 32'd0, q0, err);
	check((q0 & 32'h01) != 0, "EN_POLL during RESET raises ADB_INT_REJECT");
	tmc_bus(1, 16'h8000, 4'hF, 32'h0000_0001, q0, err);

	repeat (80) @(posedge clk);
	tmc_bus(0, 16'h8000, 4'hF, 32'd0, q0, err);
	tmc_bus(0, 16'h8028, 4'hF, 32'd0, q1, err);
	check((q0 & 32'h08) != 0 && (q1 & 32'h10) == 0 && int_video, "ADB RESET completes -> INT_RESET + int_video");
	tmc_bus(1, 16'h8000, 4'hF, 32'h0000_0008, q0, err);

	tmc_bus(1, 16'h8020, 4'hF, 32'h0000_0004, q0, err);
	tmc_bus(0, 16'h8028, 4'hF, 32'd0, q0, err);
	check((q0 & 32'h20) != 0, "ADB XMIT_CMD busy sets ADB_STAT_ACCESS");
	repeat (80) @(posedge clk);
	tmc_bus(0, 16'h8000, 4'hF, 32'd0, q0, err);
	tmc_bus(0, 16'h8028, 4'hF, 32'd0, q1, err);
	check((q0 & 32'h04) != 0 && (q1 & 32'h2C) == 32'h04, "ADB XMIT_CMD times out -> STAT_TIMEOUT + INT_ACCESS");

	if (errors == 0) begin
		$display("PASS: tb_tc_timers_tmc (%0d checks)", checks);
		$finish;
	end else begin
		$display("FAIL: tb_tc_timers_tmc (%0d of %0d failed)", errors, checks);
		$fatal(1, "tb_tc_timers_tmc failed");
	end
end

endmodule
