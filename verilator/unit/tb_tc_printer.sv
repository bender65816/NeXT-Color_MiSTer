//============================================================================
//  tb_tc_printer -- self-checking unit test of rtl/tc_printer.sv + rtl/tc_tdma.sv
//  (NeXT 400/300 DPI Laser Printer controller & C_PRINTER TDMA channel).
//============================================================================

`timescale 1ns/1ps
module tb_tc_printer;

logic clk = 1'b0;
always #18 clk = ~clk;

logic        reset = 1'b1;
logic        prn_stb = 1'b0, prn_we = 1'b0, prn_addr2 = 1'b0;
logic  [3:0] prn_be = 4'h0;
logic [31:0] prn_wdata = 32'd0;
wire  [31:0] prn_rdata;
wire         prn_ack;
logic        printer_en = 1'b1, paper_a4 = 1'b0;
wire         int_printer;

logic        dma_stb = 1'b0, dma_we = 1'b0;
logic [16:2] dma_addr = 15'd0;
logic  [3:0] dma_be = 4'h0;
logic [31:0] dma_wdata = 32'd0;
wire  [31:0] dma_rdata;
wire         dma_ack;
wire         int_printer_dma;

wire         lp_req, lp_ack, lp_avail;
wire  [31:0] lp_rdata;

wire         m_req, m_we;
wire  [31:2] m_addr;
wire   [3:0] m_be;
wire  [31:0] m_wdata;
logic        m_ack = 1'b0, m_err = 1'b0;
logic [31:0] m_rdata = 32'd0;

logic [31:0] ram [0:255];
logic [31:0] rx_raster [$];

always_ff @(posedge clk) begin
	m_ack <= 1'b0;
	m_err <= 1'b0;
	if (m_req && !m_ack && !m_err) begin
		if (m_addr[31:10] == (32'h0400_0000 >> 10)) begin
			m_ack   <= 1'b1;
			m_rdata <= ram[m_addr[9:2]];
		end else begin
			m_err   <= 1'b1;
		end
	end
	if (lp_req && lp_ack) rx_raster.push_back(lp_rdata);
end

tc_printer #(.WORD_CLKS(4), .UNDR_CLKS(32)) dut (
	.clk(clk), .reset(reset),
	.stb(prn_stb), .we(prn_we), .addr2(prn_addr2), .be(prn_be), .wdata(prn_wdata),
	.rdata(prn_rdata), .ack(prn_ack),
	.printer_en(printer_en), .paper_a4(paper_a4),
	.int_printer(int_printer),
	.lp_req(lp_req), .lp_ack(lp_ack), .lp_rdata(lp_rdata), .lp_avail(lp_avail)
);

tc_tdma dma (
	.clk(clk), .reset(reset),
	.stb(dma_stb), .we(dma_we), .addr(dma_addr), .be(dma_be), .wdata(dma_wdata),
	.rdata(dma_rdata), .ack(dma_ack),
	.m_req(m_req), .m_we(m_we), .m_addr(m_addr), .m_be(m_be), .m_wdata(m_wdata),
	.m_ack(m_ack), .m_rdata(m_rdata), .m_err(m_err),
	.sc_req(1'b0), .sc_we(1'b0), .sc_wdata(32'd0), .sc_eval(1'b0),
	.sc_ack(), .sc_rdata(), .sc_err(), .sc_enable(), .sc_dev2m(), .sc_room(),
	.sc_at_limit(), .sc_bufreset(), .sc_bufofs(),
	.et_req(1'b0), .et_ack(), .et_rdata(), .et_n(), .et_err(), .et_enable(),
	.et_room(), .et_eop(), .et_done(1'b0),
	.er_req(1'b0), .er_wdata(32'd0), .er_n(3'd0), .er_ack(), .er_err(), .er_enable(),
	.er_room(), .er_eof(1'b0), .er_full(1'b0), .er_nibble(), .er_unarmed(),
	.so_req(1'b0), .so_ack(), .so_rdata(), .so_avail(),
	.si_req(1'b0), .si_wdata(32'd0), .si_eval(1'b0), .si_ack(), .si_blkend(), .si_avail(),
	.lp_req(lp_req), .lp_ack(lp_ack), .lp_rdata(lp_rdata), .lp_avail(lp_avail),
	.dd_req(1'b0), .dd_we(1'b0), .dd_wdata(8'd0), .dd_ack(), .dd_rdata(), .dd_avail(), .dd_blkend(),
	.int_scsi_dma(), .int_snd_out_dma(), .int_snd_in_dma(),
	.int_printer_dma(int_printer_dma),
	.int_dsp_dma(), .int_en_tx_dma(), .int_en_rx_dma()
);

int checks = 0, errors = 0;
task automatic check(input bit cond, input string msg);
	checks++;
	if (!cond) begin
		errors++;
		$display("FAIL: %s", msg);
	end
endtask

task automatic prn_wr(input logic a2, input logic [3:0] b, input logic [31:0] d);
	@(negedge clk);
	prn_stb = 1'b1; prn_we = 1'b1; prn_addr2 = a2; prn_be = b; prn_wdata = d;
	@(posedge clk);
	@(negedge clk);
	prn_stb = 1'b0; prn_we = 1'b0; prn_be = 4'h0;
	while (!prn_ack) @(negedge clk);
endtask

task automatic prn_rd(input logic a2, input logic [3:0] b, output logic [31:0] d);
	@(negedge clk);
	prn_stb = 1'b1; prn_we = 1'b0; prn_addr2 = a2; prn_be = b;
	@(posedge clk);
	@(negedge clk);
	prn_stb = 1'b0; prn_be = 4'h0;
	while (!prn_ack) @(negedge clk);
	d = prn_rdata;
endtask

task automatic prn_cmd(input logic [7:0] cmd, input logic [31:0] data);
	prn_wr(1'b0, 4'b0001, {24'd0, cmd});
	prn_wr(1'b1, 4'b1111, data);
endtask

task automatic tdma_wr(input logic [16:0] a, input logic [31:0] d);
	@(negedge clk);
	dma_stb = 1'b1; dma_we = 1'b1; dma_addr = a[16:2]; dma_be = 4'hF; dma_wdata = d;
	@(posedge clk);
	@(negedge clk);
	dma_stb = 1'b0; dma_we = 1'b0;
	while (!dma_ack) @(negedge clk);
endtask

task automatic tdma_rd(input logic [16:0] a, output logic [31:0] d);
	@(negedge clk);
	dma_stb = 1'b1; dma_we = 1'b0; dma_addr = a[16:2]; dma_be = 4'hF;
	@(posedge clk);
	@(negedge clk);
	dma_stb = 1'b0;
	while (!dma_ack) @(negedge clk);
	d = dma_rdata;
endtask

// Bit-bang 8-bit Canon serial command via LP_CMD_GPO ($C4) and clock back 8-bit status
task automatic serial_exchange(input logic [7:0] cmd_in, output logic [7:0] stat_out);
	logic [31:0] d;
	logic [7:0] gpo;
	stat_out = 8'd0;
	// Assert GPO_BUSY (0x01)
	gpo = 8'h01;
	prn_cmd(8'hC4, {~gpo, 24'd0});
	for (int b = 7; b >= 0; b--) begin
		gpo = 8'h01 | (cmd_in[b] ? 8'h02 : 8'h00);
		prn_cmd(8'hC4, {~gpo, 24'd0});
		gpo = gpo | 8'h04; // rising edge of GPO_CLOCK
		prn_cmd(8'hC4, {~gpo, 24'd0});
	end
	// Drop GPO_BUSY -> printer latches command and asserts GPI_BUSY (0x02)
	gpo = 8'h00;
	prn_cmd(8'hC4, {~gpo, 24'd0});
	prn_cmd(8'h04, 32'd0); // GPI_REQ
	prn_rd(1'b1, 4'hF, d);
	check(((~d[31:24]) & 8'h02) != 8'd0, "GPI_BUSY asserted after serial command");

	// Clock 8 status bits out MSB-first
	for (int b = 7; b >= 0; b--) begin
		prn_cmd(8'hC4, {~8'h00, 24'd0});
		prn_cmd(8'hC4, {~8'h04, 24'd0}); // rising edge of GPO_CLOCK
		prn_cmd(8'h04, 32'd0);           // sample GPI
		prn_rd(1'b1, 4'hF, d);
		stat_out[b] = (~d[24]);
		if (b == 0)
			check(((~d[31:24]) & 8'h02) == 8'd0, "GPI_BUSY cleared after 8th status bit");
	end
	prn_cmd(8'hC4, {~8'h00, 24'd0});
endtask

localparam [16:0] LP_DMA_CSR   = 17'h00090,
                  LP_DMA_NEXT  = 17'h04090,
                  LP_DMA_LIMIT = 17'h04094,
                  LP_DMA_START = 17'h04098,
                  LP_DMA_STOP  = 17'h0409C;

logic [31:0] v;
logic  [7:0] sb;

initial begin
	for (int i = 0; i < 256; i++) ram[i] = 32'hA500_0000 + i;
	repeat (5) @(posedge clk);
	reset = 1'b0;
	repeat (2) @(posedge clk);

	// 1. Disconnected printer: LP_ON + LP_TX_EN yields no boot sequence
	printer_en = 1'b0;
	prn_wr(1'b0, 4'b0110, 32'h0080_0200); // CSR1=LP_ON, CSR2=LP_TX_EN
	prn_rd(1'b0, 4'b1111, v);
	check(v == 32'h0080_0200 && !int_printer, $sformatf("offline printer silent: CSR=%08x", v));
	prn_wr(1'b0, 4'b0110, 32'h0000_0000);

	// 2. LP_TX_LOOP diagnostic loopback (GPI, OVERRUN, UNDERRUN)
	prn_wr(1'b0, 4'b0010, 32'h0000_0300); // LP_TX_EN | LP_TX_LOOP
	prn_cmd(8'hC4, 32'hDEAD_BEEF);
	prn_rd(1'b0, 4'b1111, v);
	check(v[23:16] == 8'h0C && v[7:0] == 8'hC4 && int_printer,
	      $sformatf("loopback GPI sets LP_INT|LP_DATA & cmd=C4: %08x", v));
	// Second word without reading LP_DATA -> LP_DATA_OVR
	prn_cmd(8'hE7, 32'hCAFE_BABE);
	prn_rd(1'b0, 4'b0100, v);
	check(v[23:16] == 8'h0E, $sformatf("loopback second word sets LP_DATA_OVR: %02x", v[23:16]));
	prn_wr(1'b0, 4'b0100, 32'h0002_0000); // W1C LP_DATA_OVR clears LP_DATA_OVR & LP_DATA
	check(!int_printer, "W1C LP_DATA_OVR releases INT_PRINTER");

	// Loopback UNDERRUN ($0F) -> LP_DMA_OUT_UNDR
	prn_cmd(8'h0F, 32'd0);
	prn_rd(1'b0, 4'b1111, v);
	check(v[31:24] == 8'h20 && v[7:0] == 8'h0F && int_printer,
	      $sformatf("loopback UNDERRUN sets LP_DMA_OUT_UNDR: %08x", v));
	prn_wr(1'b0, 4'b1000, 32'h2000_0000); // W1C LP_DMA_OUT_UNDR
	check(!int_printer, "W1C LP_DMA_OUT_UNDR releases INT_PRINTER");
	prn_wr(1'b0, 4'b0010, 32'h0000_0000); // LP_TX_EN=0 reset

	// 3. Online power-on & "COPY. NeXT 1987" 4-word identification handshake
	printer_en = 1'b1;
	paper_a4   = 1'b0;
	prn_wr(1'b0, 4'b0100, 32'h0080_0000); // LP_ON
	prn_wr(1'b0, 4'b0010, 32'h0000_0200); // LP_TX_EN -> starts boot sequence
	begin
		static logic [31:0] exp_copy [0:3] = '{
			32'h0043_4F50, 32'h522E_204E, 32'h6558_5420, 32'h3139_3837
		};
		for (int w = 0; w < 4; w++) begin
			prn_rd(1'b0, 4'b1111, v);
			check(int_printer && v[18] && v[7:0] == 8'hE7,
			      $sformatf("boot word %0d ready (CSR=%08x)", w, v));
			prn_rd(1'b1, 4'b1111, v);
			check(v == exp_copy[w], $sformatf("boot word %0d = %08x (want %08x)", w, v, exp_copy[w]));
		end
	end
	check(!int_printer, "INT_PRINTER released after 4th 'COPY. NeXT 1987' word");

	// 4. GPI status mask, VSREQ/VSYNC handshake, and serial CMD_STATUS0 / CMD_STATUS5 (Letter & A4)
	prn_cmd(8'h04, 32'd0); // LP_CMD_GPI_REQ
	prn_rd(1'b1, 4'hF, v);
	check(v == 32'hE700_0000, $sformatf("GPI_REQ reports PWR_RDY|RDY (~$18<<24): %08x", v));

	prn_cmd(8'hC5, {~8'h04, 24'd0}); // unmask GPI_VSREQ
	check(!int_printer, "no GPI interrupt before VSREQ changes");
	prn_cmd(8'hC4, {~8'h10, 24'd0}); // GPO_ENABLE -> sets GPI_VSREQ -> interrupt!
	check(int_printer, "GPO_ENABLE triggers masked GPI_VSREQ interrupt");
	prn_rd(1'b1, 4'hF, v);
	check(v == 32'hE300_0000 && !int_printer, $sformatf("GPI_VSREQ asserted (~$1C<<24): %08x", v));
	prn_cmd(8'hC4, {~8'h20, 24'd0}); // GPO_VSYNC -> clears GPI_VSREQ -> interrupt!
	check(int_printer, "GPO_VSYNC triggers masked GPI_VSREQ release interrupt");
	prn_rd(1'b1, 4'hF, v);
	check(v == 32'hE700_0000, $sformatf("GPI_VSREQ cleared (~$18<<24): %08x", v));
	prn_cmd(8'hC5, {~8'h00, 24'd0}); // mask GPI interrupts during polled serial test

	serial_exchange(8'h01, sb); // CMD_STATUS0 -> $00 | odd_parity = $01
	check(sb == 8'h01, $sformatf("CMD_STATUS0 = %02x (want 01)", sb));
	serial_exchange(8'h0B, sb); // CMD_STATUS5 (Letter) -> $08 | odd_parity = $08
	check(sb == 8'h08, $sformatf("CMD_STATUS5 Letter = %02x (want 08)", sb));
	paper_a4 = 1'b1;
	serial_exchange(8'h0B, sb); // CMD_STATUS5 (A4) -> $02 | odd_parity = $02
	check(sb == 8'h02, $sformatf("CMD_STATUS5 A4 = %02x (want 02)", sb));
	serial_exchange(8'h49, sb); // CMD_DRUM_ON -> $01
	check(sb == 8'h01, $sformatf("CMD_DRUM_ON = %02x (want 01)", sb));

	// 5. Misaligned C_PRINTER TDMA SETENABLE -> COMPLETE | BUSEXC
	tdma_wr(LP_DMA_CSR,   32'h0010_0000); // RESET
	tdma_wr(LP_DMA_NEXT,  32'h0400_0002);
	tdma_wr(LP_DMA_LIMIT, 32'h0400_0020);
	tdma_wr(LP_DMA_CSR,   32'h0001_0000); // SETENABLE
	tdma_rd(LP_DMA_CSR, v);
	check(v == 32'h1800_0000 && int_printer_dma,
	      $sformatf("misaligned C_PRINTER SETENABLE -> COMPLETE|BUSEXC: %08x", v));
	tdma_wr(LP_DMA_CSR,   32'h0010_0000); // RESET

	// 6. Chained C_PRINTER raster DMA page (8 words buf 1 + 8 words buf 2 = 16 words)
	rx_raster.delete();
	prn_cmd(8'hC2, 32'h0008_0000);        // LP_CMD_MARGINS (8 words/line)
	tdma_wr(LP_DMA_NEXT,  32'h0400_0000);
	tdma_wr(LP_DMA_LIMIT, 32'h0400_0020); // 8 words
	tdma_wr(LP_DMA_START, 32'h0400_0040);
	tdma_wr(LP_DMA_STOP,  32'h0400_0060); // 8 words
	tdma_wr(LP_DMA_CSR,   32'h0003_0000); // SETENABLE | SETSUPDATE
	prn_wr(1'b0, 4'b1000, 32'h8000_0000); // LP_CSR0 = LP_DMA_OUT_EN
	prn_cmd(8'h2F, 32'd0);                // LP_CMD_NODATA | LP_CMD_NORMAL | LP_CMD_DATA_EN (400 DPI)

	// Wait for first 8-word buffer to chain (INT_PRINTER_DMA asserts while ENABLE stays 1)
	begin : wait_chain
		int t;
		for (t = 0; t < 500 && !int_printer_dma; t++) @(posedge clk);
		check(int_printer_dma, "INT_PRINTER_DMA asserted after first chained raster buffer");
		tdma_rd(LP_DMA_CSR, v);
		check((v & 32'h0F00_0000) == 32'h0900_0000,
		      $sformatf("C_PRINTER chained to Start/Stop (CSR=%08x)", v));
		tdma_wr(LP_DMA_CSR, 32'h0008_0000); // CLRCOMPLETE while running
		check(!int_printer_dma, "CLRCOMPLETE clears INT_PRINTER_DMA during chained transfer");

		// Wait for second buffer to complete AND printer end-of-page UNDERRUN ($0F)
		for (t = 0; t < 500 && !(int_printer_dma && int_printer); t++) @(posedge clk);
		check(int_printer_dma && int_printer, "both INT_PRINTER_DMA and end-of-page INT_PRINTER asserted");
	end

	check(rx_raster.size() == 16, $sformatf("received %0d raster words (want 16)", rx_raster.size()));
	if (rx_raster.size() == 16) begin
		bit ok = 1'b1;
		for (int i = 0; i < 8; i++) begin
			if (rx_raster[i]     !== 32'hA500_0000 + i)      ok = 1'b0;
			if (rx_raster[8 + i] !== 32'hA500_0010 + i)      ok = 1'b0;
		end
		check(ok, "all 16 chained raster words match DRAM contents in exact order");
	end
	prn_rd(1'b0, 4'b1111, v);
	check(v[29] && v[7:0] == 8'h0F, $sformatf("end-of-page sets LP_DMA_OUT_UNDR & cmd=0F: %08x", v));
	prn_wr(1'b0, 4'b1000, 32'h2000_0000); // clear LP_DMA_OUT_UNDR, disable LP_DMA_OUT_EN
	tdma_wr(LP_DMA_CSR, 32'h0010_0000);   // RESET DMA

	// 7. Explicit LP_CMD_NODATA stop ($27, !LP_CMD_DATA_EN) halts transfer cleanly without underrun
	tdma_wr(LP_DMA_NEXT,  32'h0400_0080);
	tdma_wr(LP_DMA_LIMIT, 32'h0400_0100);
	tdma_wr(LP_DMA_CSR,   32'h0001_0000);
	prn_wr(1'b0, 4'b1000, 32'h8000_0000);
	prn_cmd(8'h3F, 32'd0);                // 300 DPI + DATA_EN
	repeat (15) @(posedge clk);
	prn_cmd(8'h37, 32'd0);                // 300 DPI + !DATA_EN (clean stop)
	repeat (60) @(posedge clk);
	check(!int_printer, "explicit !LP_CMD_DATA_EN stop does not raise underrun");

	if (errors == 0)
		$display("PASS (%0d checks)", checks);
	else begin
		$display("FAILED: %0d errors out of %0d checks", errors, checks);
		$fatal(1);
	end
	$finish;
end

endmodule
