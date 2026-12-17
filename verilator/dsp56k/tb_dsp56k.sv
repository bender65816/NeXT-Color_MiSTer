// tb_dsp56k -- directed test of rtl/tc_dsp56k.sv (the FPGA DSP56001 behind
// the NeXT host port): SCR2 start in mode 1, host bootstrap ended by HF0,
// PIO words both ways, the external RAM (X with A15, P / X aliasing), DMA
// in 24-bit mode both ways, the TRX0 pad byte of unpacked DMA, and a DSP
// reset through SCR2.
//
//   Build: verilator --binary --timing -Irtl/dsp56k verilator/dsp56k/tb_dsp56k.sv \
//       rtl/tc_dsp56k.sv rtl/dsp56k/*.sv --top-module tb_dsp56k && obj_dir/Vtb_dsp56k

`timescale 1ns/1ps
module tb_dsp56k;

reg clk = 0;
always #17.5 clk = ~clk;                 // 28.5 MHz

reg         reset = 1;
reg         stb = 0, we = 0, addr2 = 0;
reg   [3:0] be = 0;
reg  [31:0] wdata = 0;
wire [31:0] rdata;
wire        ack;
reg  [31:0] scr2 = 0;
wire        int_dsp;
wire        dd_req, dd_we;
wire  [7:0] dd_wdata;
reg         dd_ack = 0;
reg   [7:0] dd_rdata = 0;
reg         dd_avail = 0;
reg         dd_blkend = 0;
reg  signed [15:0] audio_in = 16'sd0;
wire signed [15:0] ssi_audio_l, ssi_audio_r;

tc_dsp56k #(.CLK_HZ(28500000)) dut (
	.clk(clk), .reset(reset),
	.stb(stb), .we(we), .addr2(addr2), .be(be), .wdata(wdata),
	.rdata(rdata), .ack(ack),
	.scr2(scr2), .dsp_ram96(1'b0), .int_dsp(int_dsp),
	.dd_req(dd_req), .dd_we(dd_we), .dd_wdata(dd_wdata), .dd_ack(dd_ack),
	.dd_rdata(dd_rdata), .dd_avail(dd_avail), .dd_blkend(dd_blkend),
	.audio_in(audio_in), .ssi_audio_l(ssi_audio_l), .ssi_audio_r(ssi_audio_r));

integer errors = 0;

task automatic cyc(input integer n);
	repeat (n) @(posedge clk);
endtask

task automatic wr(input a2, input [3:0] b, input [31:0] d);
	@(negedge clk); stb = 1; we = 1; addr2 = a2; be = b; wdata = d;
	@(negedge clk); stb = 0; we = 0;
endtask

task automatic rd(input a2, input [3:0] b, output [31:0] d);
	@(negedge clk); stb = 1; we = 0; addr2 = a2; be = b;
	@(negedge clk); stb = 0;
	d = rdata;
endtask

function automatic [7:0] isr_of(input [31:0] w0); isr_of = w0[15:8]; endfunction

task automatic wait_isr(input integer bitn, input integer tmo);
	reg [31:0] d; integer i;
	begin
		for (i = 0; i < tmo; i = i + 1) begin
			rd(1'b0, 4'b0010, d);
			if (d[8 + bitn]) i = tmo + 1;
		end
		if (i == tmo) begin $display("FAIL: ISR bit %0d timeout", bitn); errors = errors + 1; end
	end
endtask

task automatic tx(input [23:0] w);
	wait_isr(1, 1000);                   // TXDE
	wr(1'b1, 4'b0111, {8'd0, w});
endtask

task automatic rx(input [23:0] expect_w);
	reg [31:0] d;
	begin
		wait_isr(0, 5000);               // RXDF
		rd(1'b1, 4'b0111, d);
		if (d[23:0] !== expect_w) begin
			$display("FAIL: RX %06x, expected %06x", d[23:0], expect_w); errors = errors + 1;
		end else $display("ok: RX %06x", d[23:0]);
	end
endtask

task automatic rx_val(output [23:0] got_w);
	reg [31:0] d;
	begin
		wait_isr(0, 5000);               // RXDF
		rd(1'b1, 4'b0111, d);
		got_w = d[23:0];
	end
endtask

task automatic ssi_poke(input [15:0] addr, input [23:0] val);
	reg [23:0] ack_w;
	begin
		wr(1'b0, 4'b1000, 32'h0800_0000); // ICR HF0=1 (POKE)
		tx({8'd0, addr});
		tx(val);
		rx_val(ack_w);
		if (ack_w !== val) begin
			$display("FAIL: ssi_poke(%04x, %06x) ack %06x", addr, val, ack_w); errors = errors + 1;
		end
	end
endtask

task automatic ssi_peek(input [15:0] addr, output [23:0] val);
	begin
		wr(1'b0, 4'b1000, 32'h0000_0000); // ICR HF1=0, HF0=0 (PEEK)
		tx({8'd0, addr});
		rx_val(val);
	end
endtask

task automatic ssi_set_sr(input [15:0] sr_val);
	reg [23:0] ack_w;
	begin
		wr(1'b0, 4'b1000, 32'h1000_0000); // ICR HF1=1 (SET SR)
		tx({8'd0, sr_val});
		rx_val(ack_w);
		if (ack_w !== 24'h005a5a) begin
			$display("FAIL: ssi_set_sr(%04x) ack %06x", sr_val, ack_w); errors = errors + 1;
		end
	end
endtask

reg [23:0] ssi_prog [0:127];
initial begin
	for (integer p = 0; p < 128; p = p + 1) ssi_prog[p] = 24'h000000;
	// Reset & SSI interrupt vectors
	ssi_prog[7'h00] = 24'h0c0020;                           // P:$0000 JMP $0020
	ssi_prog[7'h0c] = 24'h0d0040; ssi_prog[7'h0d] = 24'h000000; // P:$000C SSI RX Data
	ssi_prog[7'h0e] = 24'h0d0050; ssi_prog[7'h0f] = 24'h000000; // P:$000E SSI RX Data w/ Exception (ROE)
	ssi_prog[7'h10] = 24'h0d0060; ssi_prog[7'h11] = 24'h000000; // P:$0010 SSI TX Data
	ssi_prog[7'h12] = 24'h0d0070; ssi_prog[7'h13] = 24'h000000; // P:$0012 SSI TX Data w/ Exception (TUE)

	// Host command loop at P:$0020
	ssi_prog[7'h20] = 24'h0aa980; ssi_prog[7'h21] = 24'h000020; // JCLR #0,X:$FFE9,$0020
	ssi_prog[7'h22] = 24'h60f000; ssi_prog[7'h23] = 24'h00ffeb; // MOVE X:$FFEB,R0
	ssi_prog[7'h24] = 24'h0aa984; ssi_prog[7'h25] = 24'h00002a; // JCLR #4,X:$FFE9,$002a
	ssi_prog[7'h26] = 24'h04d0b9;                               // MOVEC R0,SR
	ssi_prog[7'h27] = 24'h54f400; ssi_prog[7'h28] = 24'h005a5a; // MOVE #$005A5A,A1
	ssi_prog[7'h29] = 24'h0c0033;                               // JMP $0033
	ssi_prog[7'h2a] = 24'h0aa983; ssi_prog[7'h2b] = 24'h000032; // JCLR #3,X:$FFE9,$0032
	ssi_prog[7'h2c] = 24'h0aa980; ssi_prog[7'h2d] = 24'h00002c; // JCLR #0,X:$FFE9,$002c
	ssi_prog[7'h2e] = 24'h54f000; ssi_prog[7'h2f] = 24'h00ffeb; // MOVE X:$FFEB,A1
	ssi_prog[7'h30] = 24'h546000;                               // MOVE A1,X:(R0)
	ssi_prog[7'h31] = 24'h0c0033;                               // JMP $0033
	ssi_prog[7'h32] = 24'h54e000;                               // MOVE X:(R0),A1
	ssi_prog[7'h33] = 24'h0aa981; ssi_prog[7'h34] = 24'h000033; // JCLR #1,X:$FFE9,$0033
	ssi_prog[7'h35] = 24'h547000; ssi_prog[7'h36] = 24'h00ffeb; // MOVE A1,X:$FFEB
	ssi_prog[7'h37] = 24'h0c0020;                               // JMP $0020

	// P:$0040: SSI RX Normal ISR (P:$000C)
	ssi_prog[7'h40] = 24'h55f000; ssi_prog[7'h41] = 24'h00ffef; // MOVE X:$FFEF,B1
	ssi_prog[7'h42] = 24'h557000; ssi_prog[7'h43] = 24'h000010; // MOVE B1,X:$0010
	ssi_prog[7'h44] = 24'h55f400; ssi_prog[7'h45] = 24'h00000c; // MOVE #$000C,B1
	ssi_prog[7'h46] = 24'h557000; ssi_prog[7'h47] = 24'h000011; // MOVE B1,X:$0011
	ssi_prog[7'h48] = 24'h000004;                               // RTI

	// P:$0050: SSI RX Exception ISR (P:$000E, ROE=1): read SSISR -> read RX clears ROE
	ssi_prog[7'h50] = 24'h55f000; ssi_prog[7'h51] = 24'h00ffee; // MOVE X:$FFEE,B1
	ssi_prog[7'h52] = 24'h557000; ssi_prog[7'h53] = 24'h000012; // MOVE B1,X:$0012 (SSISR)
	ssi_prog[7'h54] = 24'h55f000; ssi_prog[7'h55] = 24'h00ffef; // MOVE X:$FFEF,B1
	ssi_prog[7'h56] = 24'h557000; ssi_prog[7'h57] = 24'h000013; // MOVE B1,X:$0013 (preserved RX)
	ssi_prog[7'h58] = 24'h55f400; ssi_prog[7'h59] = 24'h00000e; // MOVE #$000E,B1
	ssi_prog[7'h5a] = 24'h557000; ssi_prog[7'h5b] = 24'h000017; // MOVE B1,X:$0017 (exception vec)
	ssi_prog[7'h5c] = 24'h000004;                               // RTI

	// P:$0060: SSI TX Normal ISR (P:$0010)
	ssi_prog[7'h60] = 24'h55f000; ssi_prog[7'h61] = 24'h000014; // MOVE X:$0014,B1
	ssi_prog[7'h62] = 24'h557000; ssi_prog[7'h63] = 24'h00ffef; // MOVE B1,X:$FFEF
	ssi_prog[7'h64] = 24'h55f400; ssi_prog[7'h65] = 24'h000010; // MOVE #$0010,B1
	ssi_prog[7'h66] = 24'h557000; ssi_prog[7'h67] = 24'h000015; // MOVE B1,X:$0015
	ssi_prog[7'h68] = 24'h000004;                               // RTI

	// P:$0070: SSI TX Exception ISR (P:$0012, TUE=1): read SSISR -> write TX clears TUE
	ssi_prog[7'h70] = 24'h55f000; ssi_prog[7'h71] = 24'h00ffee; // MOVE X:$FFEE,B1
	ssi_prog[7'h72] = 24'h557000; ssi_prog[7'h73] = 24'h000016; // MOVE B1,X:$0016 (SSISR)
	ssi_prog[7'h74] = 24'h55f000; ssi_prog[7'h75] = 24'h000014; // MOVE X:$0014,B1
	ssi_prog[7'h76] = 24'h557000; ssi_prog[7'h77] = 24'h00ffef; // MOVE B1,X:$FFEF
	ssi_prog[7'h78] = 24'h55f400; ssi_prog[7'h79] = 24'h000012; // MOVE #$0012,B1
	ssi_prog[7'h7a] = 24'h557000; ssi_prog[7'h7b] = 24'h000018; // MOVE B1,X:$0018 (exception vec)
	ssi_prog[7'h7c] = 24'h000004;                               // RTI
end

// the DSP program: echo host words through X:$8100 (external RAM, X half)
// and P:$1100 / X:$1100 (aliased, A15 = 0)
reg [23:0] prog [0:15];
initial begin
	prog[0]  = 24'h0aa980; prog[1]  = 24'h000000;   // 0: JCLR #0,X:$FFE9,0   (HRDF)
	prog[2]  = 24'h54f000; prog[3]  = 24'h00ffeb;   // 2: MOVE X:$FFEB,A1     (HRX)
	prog[4]  = 24'h547000; prog[5]  = 24'h008100;   // 4: MOVE A1,X:$8100
	prog[6]  = 24'h54f000; prog[7]  = 24'h008100;   // 6: MOVE X:$8100,A1
	prog[8]  = 24'h0aa981; prog[9]  = 24'h000008;   // 8: JCLR #1,X:$FFE9,8   (HTDE)
	prog[10] = 24'h547000; prog[11] = 24'h00ffeb;   // a: MOVE A1,X:$FFEB     (HTX)
	prog[12] = 24'h0c0000;                          // c: JMP 0
end

reg [31:0] d;
reg [23:0] got;
integer i, k;

// a DMA channel model: grants a request after a few clocks
reg [7:0] dmabuf [0:15];
integer   dmai = 0;
reg [7:0] dmasrc [0:15];
integer   dmaj = 0;
always @(posedge clk) begin
	dd_ack <= 1'b0;
	if (dd_req && !dd_ack && dd_avail && ($random & 3) == 0) begin
		dd_ack <= 1'b1;
		if (dd_we) begin dmabuf[dmai] <= dd_wdata; dmai <= dmai + 1; end
		else begin dd_rdata <= dmasrc[dmaj]; dmaj <= dmaj + 1; end
	end
end

initial begin
	cyc(5); reset = 0; cyc(5);
	// SCR2: DSP_MEM_EN, mode 1 (bit 28 = 1, bit 27 = 0), then DSP_RESET 0 -> 1
	scr2 = 32'h1000_0020; cyc(3);
	scr2 = 32'h9000_0020; cyc(3);
	// host bootstrap: 13 words, then HF0 ends it
	for (i = 0; i < 13; i = i + 1) wr(1'b1, 4'b0111, {8'd0, prog[i]});
	wr(1'b0, 4'b1000, 32'h0800_0000);    // ICR HF0
	cyc(10);
	if (!dut.running) begin $display("FAIL: DSP not running after HF0"); errors = errors + 1; end
	wr(1'b0, 4'b1000, 32'h0000_0000);    // ICR 0

	// PIO echo
	tx(24'h123456); rx(24'h123456);
	tx(24'hABCDEF); rx(24'hABCDEF);
	if (dut.u_core.u_ext.mem[15'h1100] !== 24'hABCDEF) begin
		$display("FAIL: ext RAM X:$8100 -> ext[$1100] = %06x", dut.u_core.u_ext.mem[15'h1100]); errors = errors + 1;
	end else $display("ok: X:$8100 is ext[$1100]");

	// DSP -> host DMA, 24-bit (HM 01), RREQ: three bytes H M L per word
	dd_avail = 1;
	wr(1'b0, 4'b1000, 32'h2100_0000);    // ICR HM=01 RREQ
	tx(24'h010203);
	tx(24'h0A0B0C);
	cyc(400);
	if (dmai != 6 || dmabuf[0] != 8'h01 || dmabuf[1] != 8'h02 || dmabuf[2] != 8'h03 ||
	    dmabuf[3] != 8'h0A || dmabuf[4] != 8'h0B || dmabuf[5] != 8'h0C) begin
		$display("FAIL: DMA from DSP: %0d bytes %02x %02x %02x %02x %02x %02x", dmai,
		         dmabuf[0], dmabuf[1], dmabuf[2], dmabuf[3], dmabuf[4], dmabuf[5]);
		errors = errors + 1;
	end else $display("ok: DMA DSP -> host 6 bytes");
	if (int_dsp) begin $display("FAIL: int_dsp in DMA mode"); errors = errors + 1; end

	// host -> DSP DMA, 24-bit, TREQ alone: the DSP echoes in PIO
	wr(1'b0, 4'b1000, 32'h8000_0000 | 32'h0300_0000);   // INIT both sides (ICR 0 + INIT, RREQ|TREQ)
	dmasrc[0] = 8'h11; dmasrc[1] = 8'h22; dmasrc[2] = 8'h33;
	dmasrc[3] = 8'h44; dmasrc[4] = 8'h55; dmasrc[5] = 8'h66;
	dd_avail = 1;
	wr(1'b0, 4'b1000, 32'h2200_0000);    // ICR HM=01 TREQ
	k = 0;
	for (i = 0; i < 2000 && k < 2; i = i + 1) begin
		if (dmaj == 6) dd_avail = 0;
		rd(1'b0, 4'b0010, d);
		if (d[8]) begin
			rd(1'b1, 4'b0111, d);
			got = d[23:0];
			if (k == 0 && got !== 24'h112233) begin $display("FAIL: DMA to DSP word 0 %06x", got); errors = errors + 1; end
			if (k == 1 && got !== 24'h445566) begin $display("FAIL: DMA to DSP word 1 %06x", got); errors = errors + 1; end
			k = k + 1;
		end
	end
	if (k != 2) begin $display("FAIL: DMA to DSP: %0d words echoed", k); errors = errors + 1; end
	else $display("ok: DMA host -> DSP 2 words");

	// unpacked DMA from the DSP: TRX0 (0), H, M, L
	dd_avail = 0;
	wr(1'b0, 4'b1000, 32'h0000_0000);
	scr2 = scr2 | 32'h2000_0000;         // DSP_UNPKD
	dmai = 0;
	dd_avail = 1;
	wr(1'b0, 4'b1000, 32'h2100_0000);
	tx(24'h778899);
	cyc(400);
	if (dmai != 4 || dmabuf[0] != 8'h00 || dmabuf[1] != 8'h77 || dmabuf[2] != 8'h88 || dmabuf[3] != 8'h99) begin
		$display("FAIL: unpacked DMA %0d bytes %02x %02x %02x %02x", dmai, dmabuf[0], dmabuf[1], dmabuf[2], dmabuf[3]);
		errors = errors + 1;
	end else $display("ok: unpacked DMA pad H M L");

	// DSP reset through SCR2: host side back to its reset values
	scr2 = 32'h1000_0020; cyc(5);
	rd(1'b0, 4'b1111, d);
	if (d !== 32'h0012_060F) begin $display("FAIL: after DSP reset ICR..IVR %08x", d); errors = errors + 1; end
	else $display("ok: DSP reset -> ICR 00 CVR 12 ISR 06 IVR 0F");
	if (dut.running) begin $display("FAIL: running after DSP reset"); errors = errors + 1; end

	// ====================================================================
	// Wave 4.1: DSP56001 SSI Digital Audio (X:$FFEC..$FFEF + P:$000C..$0012)
	// ====================================================================
	dd_avail = 0;
	scr2 = 32'h9000_0020; cyc(3);
	for (i = 0; i < 128; i = i + 1) wr(1'b1, 4'b0111, {8'd0, ssi_prog[i]});
	wr(1'b0, 4'b1000, 32'h0800_0000);    // ICR HF0 ends bootstrap
	cyc(10);
	wr(1'b0, 4'b1000, 32'h0000_0000);

	// 1. Verify initial SSISR ($40 = TDE) and 16-bit CRA/CRB masking
	ssi_peek(16'hffee, got);
	if (got !== 24'h000040) begin $display("FAIL: reset SSISR %06x != 000040", got); errors = errors + 1; end
	else $display("ok: SSI reset SSISR = 000040 (TDE=1)");

	// 2. Test WL = 8, 12, 16, 24 bits (SHFD=0 & SHFD=1) via internal SCKD=1 Normal mode
	// WL=24 (3<<13 = $6000), DC=0, PM=1 -> slot every 96 clks
	audio_in = 16'sh5A3C;
	ssi_poke(16'hffec, 24'hff6001);      // top 8 bits ignored -> CRA=$6001 (WL=24, DC=0, PM=1)
	ssi_peek(16'hffec, got);
	if (got !== 24'h006001) begin $display("FAIL: CRA readback %06x != 006001", got); errors = errors + 1; end
	ssi_poke(16'hffef, 24'h345678);      // pre-load TX (clears TDE)
	ssi_poke(16'hffed, 24'h003020);      // CRB: RE=1, TE=1, MOD=0, SCKD=1
	cyc(150);
	if (ssi_audio_l !== 16'sh3456 || ssi_audio_r !== 16'sh3456 || dut.u_periph.ssi_tval !== 24'h345678) begin
		$display("FAIL: WL=24 TX audio=%04x/%04x tval=%06x", ssi_audio_l, ssi_audio_r, dut.u_periph.ssi_tval);
		errors = errors + 1;
	end else $display("ok: SSI WL=24 mono TX -> L/R=3456, wire=345678");
	ssi_peek(16'hffef, got);             // read RX
	if (got !== 24'h5A3C00) begin $display("FAIL: WL=24 RX %06x != 5A3C00", got); errors = errors + 1; end
	else $display("ok: SSI WL=24 RX = 5A3C00");

	// WL=12 (1<<13 = $2000), SHFD=0
	ssi_poke(16'hffed, 24'h000000);
	ssi_poke(16'hffec, 24'h002001);      // WL=12, DC=0, PM=1
	ssi_poke(16'hffef, 24'hABCDEF);
	ssi_poke(16'hffed, 24'h003020);
	cyc(100);
	if (ssi_audio_l !== 16'shABC0 || dut.u_periph.ssi_tval !== 24'hABC000) begin
		$display("FAIL: WL=12 TX audio=%04x tval=%06x", ssi_audio_l, dut.u_periph.ssi_tval); errors = errors + 1;
	end else $display("ok: SSI WL=12 TX = ABC000");
	ssi_peek(16'hffef, got);
	if (got !== 24'h5A3000) begin $display("FAIL: WL=12 RX %06x != 5A3000", got); errors = errors + 1; end
	else $display("ok: SSI WL=12 RX = 5A3000");

	// WL=8 (0<<13 = $0000), SHFD=1 (LSB-first right-aligned in TX[7:0]/RX[7:0])
	ssi_poke(16'hffed, 24'h000000);
	audio_in = 16'shB400;                // wire top 8 bits = 8'hB4 (1011_0100) -> LSB-first RX[7:0] = 8'h2D
	ssi_poke(16'hffec, 24'h000001);      // WL=8, DC=0, PM=1
	ssi_poke(16'hffef, 24'h0000B4);      // TX[7:0] = 8'hB4 -> wire top 8 bits = 8'h2D (24'h2D0000)
	ssi_poke(16'hffed, 24'h003060);      // RE=1, TE=1, SHFD=1, SCKD=1
	cyc(100);
	if (dut.u_periph.ssi_tval !== 24'h2D0000) begin
		$display("FAIL: WL=8 SHFD=1 TX wire %06x != 2D0000", dut.u_periph.ssi_tval); errors = errors + 1;
	end
	ssi_peek(16'hffef, got);
	if (got !== 24'h00002D) begin $display("FAIL: WL=8 SHFD=1 RX %06x != 00002D", got); errors = errors + 1; end
	else $display("ok: SSI WL=8 SHFD=1 TX/RX bit order");

	// 3. External 44.1 kHz stereo Network mode (SCKD=0, MOD=1, WL=16): distinct L/R DAC output
	ssi_poke(16'hffed, 24'h000000);
	ssi_poke(16'hffec, 24'h004100);      // WL=16, DC=1
	ssi_poke(16'hffef, 24'h135700);      // Left sample = 16'h1357
	ssi_poke(16'hffed, 24'h001800);      // TE=1, MOD=1, SCKD=0 (external 88.2 kHz stereo clock)
	// Wait until first frame sync slot (TFS=1) consumes Left sample (TDE becomes 1)
	for (i = 0; i < 40; i = i + 1) begin
		ssi_peek(16'hffee, got);
		if (got[6] && got[2]) i = 100;   // TDE=1 and TFS=1
		else cyc(30);
	end
	ssi_poke(16'hffef, 24'h246800);      // Right sample = 16'h2468
	cyc(400);                            // wait past Right slot
	if (ssi_audio_l !== 16'sh1357 || ssi_audio_r !== 16'sh2468) begin
		$display("FAIL: 44.1kHz stereo L=%04x R=%04x (expected 1357 / 2468)", ssi_audio_l, ssi_audio_r);
		errors = errors + 1;
	end else $display("ok: 44.1 kHz external stereo Network mode L=1357 R=2468");

	// 4. SSI RX interrupts: P:$000C (normal) and P:$000E (ROE overrun exception + clear)
	ssi_poke(16'hffed, 24'h000000);
	ssi_poke(16'h0010, 24'h000000);
	ssi_poke(16'h0011, 24'h000000);
	ssi_poke(16'h0012, 24'h000000);
	ssi_poke(16'hffff, 24'h002000);      // IPR: SSI IPL = 2 (bits 13:12 = 2'b10)
	ssi_poke(16'hffec, 24'h004003);      // WL=16, DC=0, PM=3 (128 clks/word)
	audio_in = 16'sh4321;
	ssi_set_sr(16'h0000);                // unmask DSP interrupts (SR.I = 0)
	ssi_poke(16'hffed, 24'h00A020);      // RIE=1, RE=1, SCKD=1
	cyc(200);
	ssi_set_sr(16'h0300);                // mask DSP interrupts to inspect & induce overrun
	ssi_peek(16'h0011, got);
	if (got !== 24'h00000c) begin $display("FAIL: expected RX vec 000C, got %06x", got); errors = errors + 1; end
	ssi_peek(16'h0010, got);
	if (got !== 24'h432100) begin $display("FAIL: RX ISR data %06x != 432100", got); errors = errors + 1; end
	else $display("ok: SSI RX interrupt vector P:$000C");

	// Induce ROE overrun while SR.I=3: first slot loads 678900, second slot sets ROE=1 preserving 678900
	// Clear any pending RX word after masking, then induce ROE: slot 1 loads 678900, slot 2 overruns with 7FFF00
	ssi_poke(16'h0013, 24'h000000);
	ssi_poke(16'h0017, 24'h000000);
	audio_in = 16'sh6789;
	ssi_peek(16'hffef, got);             // drain RDF so next slot loads 678900 cleanly
	cyc(160);
	audio_in = 16'sh7FFF;
	cyc(200);
	ssi_set_sr(16'h0000);                // unmask -> takes P:$000E (ROE=1), clears ROE, then resumes P:$000C
	cyc(200);
	ssi_poke(16'hffed, 24'h000000);      // stop SSI
	ssi_set_sr(16'h0300);
	ssi_peek(16'h0017, got);
	if (got !== 24'h00000e) begin $display("FAIL: expected RX ROE vec 000E, got %06x", got); errors = errors + 1; end
	ssi_peek(16'h0013, got);
	if (got !== 24'h678900) begin $display("FAIL: ROE preserved RX %06x != 678900", got); errors = errors + 1; end
	ssi_peek(16'h0012, got);
	if (!got[5]) begin $display("FAIL: ROE bit 5 not set in SSISR (%06x)", got); errors = errors + 1; end
	ssi_peek(16'h0010, got);
	if (got !== 24'h7FFF00) begin $display("FAIL: post-ROE normal RX %06x != 7FFF00", got); errors = errors + 1; end
	else $display("ok: SSI RX Overrun -> P:$000E, preserved unread RX, cleared ROE & resumed P:$000C");

	// 5. SSI TX interrupts: P:$0010 (normal) and P:$0012 (TUE underrun exception + clear)
	ssi_poke(16'h0014, 24'h3A5C00);      // TX sample for ISR
	ssi_poke(16'h0015, 24'h000000);
	ssi_poke(16'h0016, 24'h000000);
	ssi_poke(16'h0018, 24'h000000);
	ssi_poke(16'hffec, 24'h004003);      // WL=16, DC=0, PM=3 (128 clks/word)
	ssi_set_sr(16'h0000);                // unmask interrupts
	ssi_poke(16'hffed, 24'h005020);      // TIE=1, TE=1, SCKD=1 -> fires P:$0010 immediately!
	cyc(180);
	ssi_set_sr(16'h0300);                // mask interrupts so next TX slot underruns (TDE=1 -> TUE=1)
	ssi_peek(16'h0015, got);
	if (got !== 24'h000010 || ssi_audio_l !== 16'sh3A5C) begin
		$display("FAIL: expected TX vec 0010 & audio 3A5C, got vec=%06x audio=%04x", got, ssi_audio_l);
		errors = errors + 1;
	end else $display("ok: SSI TX interrupt vector P:$0010 -> audio=3A5C");

	cyc(300);                            // let 2 TX slots pass while masked -> TUE=1
	ssi_poke(16'h0014, 24'h512300);
	ssi_poke(16'h0015, 24'h000000);
	ssi_set_sr(16'h0000);                // unmask -> takes P:$0012 (TUE=1), clears TUE, then resumes P:$0010
	cyc(200);
	ssi_set_sr(16'h0300);
	if (ssi_audio_l !== 16'sh5123) begin
		$display("FAIL: post-TUE audio=%04x != 5123", ssi_audio_l); errors = errors + 1;
	end
	ssi_poke(16'hffed, 24'h000000);
	if (ssi_audio_l !== 16'sd0) begin
		$display("FAIL: TE=0 did not mute audio (%04x)", ssi_audio_l); errors = errors + 1;
	end
	ssi_peek(16'h0018, got);
	if (got !== 24'h000012) begin $display("FAIL: expected TX TUE vec 0012, got %06x", got); errors = errors + 1; end
	ssi_peek(16'h0016, got);
	if (!got[4]) begin $display("FAIL: TUE bit 4 not set in SSISR (%06x)", got); errors = errors + 1; end
	ssi_peek(16'h0015, got);
	if (got !== 24'h000010) begin
		$display("FAIL: post-TUE normal TX vec=%06x", got); errors = errors + 1;
	end
	ssi_peek(16'hffee, got);
	if (got[4]) begin $display("FAIL: TUE bit 4 did not clear after read SSISR + write TX (%06x)", got); errors = errors + 1; end
	else $display("ok: SSI TX Underrun -> P:$0012, cleared TUE & resumed P:$0010 -> audio=5123");

	// SSI/SCI reset & disabled-SSI register behaviour:
	//   SSISR ($FFEE) starts at $40, clears TDE on TX ($FFEF) write;
	//   RX ($FFEF) reads 0 (does not fall through to u_pstore);
	//   SSR ($FFF1) starts at $00 and becomes $03 after RESET ($000084).
	begin : ssi_stub_chk
		reg [23:0] p2 [0:28];
		p2[0]  = 24'h54f000; p2[1]  = 24'h00ffee;   // MOVE X:$FFEE,A1  (SSISR -> $40)
		p2[2]  = 24'h0aa981; p2[3]  = 24'h000002;   // JCLR #1,X:$FFE9,2
		p2[4]  = 24'h547000; p2[5]  = 24'h00ffeb;   // MOVE A1,X:$FFEB
		p2[6]  = 24'h54f000; p2[7]  = 24'h00fff1;   // MOVE X:$FFF1,A1  (SSR -> $00)
		p2[8]  = 24'h0aa981; p2[9]  = 24'h000008;
		p2[10] = 24'h547000; p2[11] = 24'h00ffeb;
		p2[12] = 24'h0aa980; p2[13] = 24'h00000c;   // JCLR #0,X:$FFE9,12
		p2[14] = 24'h54f000; p2[15] = 24'h00ffeb;   // MOVE X:$FFEB,A1  ($CAFE77)
		p2[16] = 24'h547000; p2[17] = 24'h00ffef;   // MOVE A1,X:$FFEF  (SSI TX)
		p2[18] = 24'h54f000; p2[19] = 24'h00ffee;   // MOVE X:$FFEE,A1  (SSISR -> $00)
		p2[20] = 24'h0aa981; p2[21] = 24'h000014;
		p2[22] = 24'h547000; p2[23] = 24'h00ffeb;
		p2[24] = 24'h54f000; p2[25] = 24'h00ffef;   // MOVE X:$FFEF,A1  (SSI RX -> $00)
		p2[26] = 24'h0aa981; p2[27] = 24'h00001a;
		p2[28] = 24'h547000;
		scr2 = 32'h0000_0000; cyc(3);                // hardware reset clears SSR -> 0
		scr2 = 32'h9000_0020; cyc(3);
		for (i = 0; i < 29; i = i + 1) wr(1'b1, 4'b0111, {8'd0, p2[i]});
		wr(1'b1, 4'b0111, {8'd0, 24'h00ffeb});
		wr(1'b1, 4'b0111, {8'd0, 24'h000084});       // RESET
		wr(1'b1, 4'b0111, {8'd0, 24'h54f000});       // MOVE X:$FFF1,A1  (SSR -> $03)
		wr(1'b1, 4'b0111, {8'd0, 24'h00fff1});
		wr(1'b1, 4'b0111, {8'd0, 24'h0aa981});
		wr(1'b1, 4'b0111, {8'd0, 24'h000021});
		wr(1'b1, 4'b0111, {8'd0, 24'h547000});
		wr(1'b1, 4'b0111, {8'd0, 24'h00ffeb});
		wr(1'b1, 4'b0111, {8'd0, 24'h0c0026});       // JMP self
		wr(1'b0, 4'b1000, 32'h0800_0000);            // ICR HF0
		cyc(10);
		wr(1'b0, 4'b1000, 32'h0000_0000);
		rx(24'h000040);                              // SSISR initial TDE=1
		rx(24'h000000);                              // SSR initial = 0
		tx(24'hCAFE77);                              // written to X:$FFEF
		rx(24'h000000);                              // SSISR TDE cleared
		rx(24'h000000);                              // RX reads 0, not $CAFE77
		rx(24'h000003);                              // SSR after RESET = 3
	end

	// ====================================================================
	// Wave 4.2: Illegal ALU P:$003E trap, 2-word fast-IRQ slot 2 + SCI timer,
	//           ORI/RTI SR mask (16'hAF7F), MOVEC SSH,SSH / SSH,SP guard,
	//           and Mode 1 32-word Bootstrap P ROM execution
	// ====================================================================
	begin : parity_chk
		reg [23:0] p3 [0:159];
		reg [23:0] p_boot_img [0:6];
		for (k = 0; k < 160; k = k + 1) p3[k] = 24'h000000;

		p3[8'h00] = 24'h0c0040;                               // P:$0000 -> JMP $0040
		p3[8'h02] = 24'h0d0059;                               // P:$0002 (Stack Error) -> JSR $0059
		p3[8'h1c] = 24'h000000;                               // P:$001C (SCI Timer fast IRQ slot 1): NOP
		p3[8'h1d] = 24'h44f400;                               // P:$001D..$001E (slot 2, 2-word!): MOVE #$13579B,X0
		p3[8'h1e] = 24'h13579b;
		p3[8'h3e] = 24'h0d005c;                               // P:$003E (Illegal Instruction) -> JSR $005C

		// 1) MOVEC SSH,SSH and MOVEC SSH,SP at SP=0 -> no underflow, SP stays 0
		p3[8'h40] = 24'h047cbc;                               // MOVEC SSH,SSH
		p3[8'h41] = 24'h047bbc;                               // MOVEC SSH,SP
		p3[8'h42] = 24'h044cbb;                               // MOVEC SP,A1 -> expect $000000
		p3[8'h43] = 24'h0d0054;                               // JSR send_a1

		// 2) ORI #$FF,MR & ORI #$FF,CCR mask unimplemented SR bits 14, 12, 7
		p3[8'h44] = 24'h00fff8;                               // ORI #$FF,MR  -> MR &= $AF
		p3[8'h45] = 24'h00fff9;                               // ORI #$FF,CCR -> CCR &= $7F
		p3[8'h46] = 24'h00dfb8;                               // ANDI #$DF,MR (clear T bit 13 only; bits 14,12 remain 0 -> $8F)
		p3[8'h47] = 24'h044cb9;                               // MOVEC SR,A1  -> expect $008F7F
		p3[8'h48] = 24'h0d0054;                               // JSR send_a1

		// 3) RTI SR mask: push SSH=$004E, SSL=$5FFF (bits 14,12,7 set, T=0), RTI -> SR=$0F7F
		p3[8'h49] = 24'h054ebc;                               // MOVEC #$4E,SSH
		p3[8'h4a] = 24'h54f400; p3[8'h4b] = 24'h005fff;       // MOVE #$5FFF,A1
		p3[8'h4c] = 24'h04ccbd;                               // MOVEC A1,SSL
		p3[8'h4d] = 24'h000004;                               // RTI -> P:$004E
		p3[8'h4e] = 24'h044cb9;                               // MOVEC SR,A1 -> expect $000F7F
		p3[8'h4f] = 24'h0d0054;                               // JSR send_a1
		p3[8'h50] = 24'h0c0060;                               // JMP $0060

		p3[8'h54] = 24'h0aa981; p3[8'h55] = 24'h000054;       // send_a1: JCLR #1,X:$FFE9,$0054
		p3[8'h56] = 24'h547000; p3[8'h57] = 24'h00ffeb;       // MOVE A1,X:$FFEB
		p3[8'h58] = 24'h00000c;                               // RTS

		p3[8'h59] = 24'h55f400; p3[8'h5a] = 24'hbad57a;       // stack error ISR: B1 = $BAD57A
		p3[8'h5b] = 24'h000004;                               // RTI
		p3[8'h5c] = 24'h45f400; p3[8'h5d] = 24'hcafe3e;       // illegal ISR: X1 = $CAFE3E
		p3[8'h5e] = 24'h000004;                               // RTI

		// 4) Illegal parallel ALU opcode ($545804 = MOVE A1,X:(R0)+ with undef ALU $04)
		p3[8'h60] = 24'h0000b8;                               // ANDI #$00,MR (SR.I=0, S=0, LF=0)
		p3[8'h61] = 24'h0000b9;                               // ANDI #$00,CCR
		p3[8'h62] = 24'h54f400; p3[8'h63] = 24'h111111;       // MOVE #$111111,A1
		p3[8'h64] = 24'h547000; p3[8'h65] = 24'h000020;       // MOVE A1,X:$0020
		p3[8'h66] = 24'h60f400; p3[8'h67] = 24'h000020;       // MOVE #$0020,R0
		p3[8'h68] = 24'h45f400; p3[8'h69] = 24'h000000;       // MOVE #$000000,X1
		p3[8'h6a] = 24'h54f400; p3[8'h6b] = 24'h999999;       // MOVE #$999999,A1
		p3[8'h6c] = 24'h545804;                               // ILLEGAL parallel ALU -> traps to P:$003E
		p3[8'h6d] = 24'h000000;                               // NOP
		p3[8'h6e] = 24'h000000;                               // NOP
		p3[8'h6f] = 24'h457000; p3[8'h70] = 24'h000021;       // MOVE X1,X:$0021
		p3[8'h71] = 24'h54f000; p3[8'h72] = 24'h000021;       // MOVE X:$0021,A1 -> expect $CAFE3E
		p3[8'h73] = 24'h0d0054;                               // JSR send_a1
		p3[8'h74] = 24'h54f000; p3[8'h75] = 24'h000020;       // MOVE X:$0020,A1 -> expect $111111
		p3[8'h76] = 24'h0d0054;                               // JSR send_a1
		p3[8'h77] = 24'h607000; p3[8'h78] = 24'h000022;       // MOVE R0,X:$0022
		p3[8'h79] = 24'h54f000; p3[8'h7a] = 24'h000022;       // MOVE X:$0022,A1 -> expect $000020
		p3[8'h7b] = 24'h0d0054;                               // JSR send_a1

		// 5) SCI Timer + 2-word fast-IRQ slot 2 (P:$001C..$001E sets X0 = $13579B and wakes WAIT)
		p3[8'h7c] = 24'h44f400; p3[8'h7d] = 24'h000000;       // MOVE #0,X0
		p3[8'h7e] = 24'h54f400; p3[8'h7f] = 24'h008000;       // MOVE #$008000,A1 (IPR[15:14]=2'b10)
		p3[8'h80] = 24'h547000; p3[8'h81] = 24'h00ffff;       // MOVE A1,X:$FFFF (IPR)
		p3[8'h82] = 24'h54f400; p3[8'h83] = 24'h000000;       // MOVE #0,A1 (CD=0, SCP=0 -> 64 clks)
		p3[8'h84] = 24'h547000; p3[8'h85] = 24'h00fff2;       // MOVE A1,X:$FFF2 (SCCR)
		p3[8'h86] = 24'h54f400; p3[8'h87] = 24'h002000;       // MOVE #$002000,A1 (SCR.TMIE=1)
		p3[8'h88] = 24'h547000; p3[8'h89] = 24'h00fff0;       // MOVE A1,X:$FFF0 (SCR)
		p3[8'h8a] = 24'h000086;                               // WAIT (woken by SCI Timer)
		p3[8'h8b] = 24'h000000;                               // NOP (interrupt pipeline slot 0)
		p3[8'h8c] = 24'h000000;                               // NOP (interrupt pipeline slot 1)
		p3[8'h8d] = 24'h000000;                               // NOP (interrupt pipeline slot 2 -> fast IRQ runs!)
		p3[8'h8e] = 24'h54f400; p3[8'h8f] = 24'h000000;       // MOVE #0,A1 (disable TMIE)
		p3[8'h90] = 24'h547000; p3[8'h91] = 24'h00fff0;       // MOVE A1,X:$FFF0
		p3[8'h92] = 24'h447000; p3[8'h93] = 24'h000023;       // MOVE X0,X:$0023
		p3[8'h94] = 24'h54f000; p3[8'h95] = 24'h000023;       // MOVE X:$0023,A1 -> expect $13579B
		p3[8'h96] = 24'h0d0054;                               // JSR send_a1

		// 6) Software soft-reboot into Mode 1 32-word Bootstrap P ROM:
		//    MOVEC #1,OMR -> 2 delay slots (ORI #$03,MR; JMP $0000) -> P:$0000 fetched from Bootstrap P ROM!
		p3[8'h97] = 24'h0501ba;                               // MOVEC #1,OMR
		p3[8'h98] = 24'h0003f8;                               // delay slot 1: ORI #$03,MR (mask IRQs)
		p3[8'h99] = 24'h0c0000;                               // delay slot 2: JMP $0000 -> enters p_rom[0]!

		// Program uploaded through the running 32-word Bootstrap P ROM:
		p_boot_img[0] = 24'h54f400; p_boot_img[1] = 24'hb00756; // MOVE #$B00756,A1
		p_boot_img[2] = 24'h0aa981; p_boot_img[3] = 24'h000002; // JCLR #1,X:$FFE9,$0002
		p_boot_img[4] = 24'h547000; p_boot_img[5] = 24'h00ffeb; // MOVE A1,X:$FFEB
		p_boot_img[6] = 24'h0c0006;                             // JMP $0006

		scr2 = 32'h0000_0000; cyc(5);
		scr2 = 32'h9000_0020; cyc(3);
		for (i = 0; i < 160; i = i + 1) wr(1'b1, 4'b0111, {8'd0, p3[i]});
		wr(1'b0, 4'b1000, 32'h0800_0000);            // ICR HF0
		cyc(10);
		wr(1'b0, 4'b1000, 32'h0000_0000);            // clear HF0 before soft-boot test!

		rx(24'h000000);                              // 1) MOVEC SSH,SSH + SSH,SP -> SP=0
		if (dut.u_core.b1 === 24'hbad57a) begin
			$display("FAIL: spurious stack error P:$0002 fired"); errors = errors + 1;
		end else $display("ok: MOVEC SSH,SSH / SSH,SP at SP=0 without underflow");
		rx(24'h008f7f);                              // 2) ORI SR reserved bits masked ($AF7F)
		rx(24'h000f7f);                              // 3) RTI SR reserved bits masked ($AF7F)
		$display("ok: ORI and RTI mask SR with 16'hAF7F");
		rx(24'hcafe3e);                              // 4a) Illegal parallel ALU trapped to P:$003E
		rx(24'h111111);                              // 4b) X:$0020 was NOT overwritten
		rx(24'h000020);                              // 4c) R0 was NOT post-incremented
		$display("ok: illegal parallel ALU traps to P:$003E without side effects");
		rx(24'h13579b);                              // 5) SCI Timer + 2-word fast-IRQ slot 2 returned cleanly!
		$display("ok: SCI timer P:$001C + 2-word fast-IRQ slot 2 return");

		// 6) Feed p_boot_img[0..6] via normal Host TX (polling TXDE) into the running 32-word Bootstrap P ROM,
		//    then assert ICR.HF0 so P_13..P_1E exits DO loop, switches to Mode 2, and jumps to P:$0000!
		cyc(60);
		for (i = 0; i < 7; i = i + 1) tx(p_boot_img[i]);
		cyc(60);
		wr(1'b0, 4'b1000, 32'h0800_0000);            // ICR HF0=1 terminates P ROM bootstrap loop!
		rx(24'hb00756);
		$display("ok: Mode 1 32-word Bootstrap P ROM uploaded and launched program");
	end

	if (errors == 0) $display("PASS");
	else $display("FAILED: %0d errors", errors);
	$finish;
end

initial begin
	#20ms $display("FAIL: timeout"); $finish;
end

endmodule
