`timescale 1ns/1ps

module tb_tc_enet;

reg clk = 1'b0;
always #5 clk = ~clk;

reg         reset = 1'b1;
reg         en_stb = 1'b0, en_we = 1'b0;
reg   [3:2] en_addr = 2'd0;
reg   [3:0] en_be = 4'd0;
reg  [31:0] en_wdata = 32'd0;
wire [31:0] en_rdata;
wire        en_ack, en_berr, int_en_tx, int_en_rx;

reg         dma_stb = 1'b0, dma_we = 1'b0;
reg  [16:2] dma_addr = 15'd0;
reg   [3:0] dma_be = 4'd0;
reg  [31:0] dma_wdata = 32'd0;
wire [31:0] dma_rdata;
wire        dma_ack, int_en_tx_dma, int_en_rx_dma;

wire        m_req, m_we;
wire [31:2] m_addr;
wire  [3:0] m_be;
wire [31:0] m_wdata;
reg         m_ack = 1'b0;
reg  [31:0] m_rdata = 32'd0;

wire        et_req, et_ack, et_err, et_enable, et_room, et_eop, et_done;
wire [31:0] et_rdata;
wire  [2:0] et_n;
wire        er_req, er_ack, er_err, er_enable, er_room, er_eof, er_full, er_unarmed;
wire [31:0] er_wdata;
wire  [2:0] er_n;
wire  [3:0] er_nibble;

wire        btx_req, btx_ack;
wire [10:0] btx_len;
reg  [10:0] btx_addr = 11'd0;
reg         btx_rd = 1'b0, btx_done = 1'b0;
wire  [7:0] btx_q;
reg         brx_start = 1'b0, brx_valid = 1'b0;
reg  [10:0] brx_len = 11'd0;
reg   [7:0] brx_data = 8'd0;
wire        brx_ready;
wire [47:0] guest_mac;
wire  [1:0] guest_rx_mode;
wire        guest_mac_valid, guest_mac_stb;

reg  [7:0] mem [0:4095];
integer mi;
initial for (mi = 0; mi < 4096; mi = mi + 1) mem[mi] = 8'h00;

always @(posedge clk) begin
	m_ack <= 1'b0;
	if (!reset && m_req && !m_ack) begin
		m_ack <= 1'b1;
		m_rdata <= {mem[{m_addr[11:2], 2'd0}], mem[{m_addr[11:2], 2'd1}],
		            mem[{m_addr[11:2], 2'd2}], mem[{m_addr[11:2], 2'd3}]};
		if (m_we) begin
			if (m_be[3]) mem[{m_addr[11:2], 2'd0}] <= m_wdata[31:24];
			if (m_be[2]) mem[{m_addr[11:2], 2'd1}] <= m_wdata[23:16];
			if (m_be[1]) mem[{m_addr[11:2], 2'd2}] <= m_wdata[15:8];
			if (m_be[0]) mem[{m_addr[11:2], 2'd3}] <= m_wdata[7:0];
		end
	end
end

tc_tdma u_dma (
	.clk(clk), .reset(reset),
	.stb(dma_stb), .we(dma_we), .addr(dma_addr), .be(dma_be), .wdata(dma_wdata),
	.rdata(dma_rdata), .ack(dma_ack),
	.m_req(m_req), .m_we(m_we), .m_addr(m_addr), .m_be(m_be), .m_wdata(m_wdata),
	.m_ack(m_ack), .m_rdata(m_rdata), .m_err(1'b0),
	.sc_req(1'b0), .sc_we(1'b0), .sc_wdata(32'd0), .sc_eval(1'b0),
	.sc_ack(), .sc_rdata(), .sc_err(), .sc_enable(), .sc_dev2m(), .sc_room(), .sc_at_limit(),
	.sc_bufreset(), .sc_bufofs(),
	.et_req(et_req), .et_ack(et_ack), .et_rdata(et_rdata), .et_n(et_n), .et_err(et_err),
	.et_enable(et_enable), .et_room(et_room), .et_eop(et_eop), .et_done(et_done),
	.er_req(er_req), .er_wdata(er_wdata), .er_n(er_n), .er_ack(er_ack), .er_err(er_err),
	.er_enable(er_enable), .er_room(er_room), .er_eof(er_eof), .er_full(er_full),
	.er_nibble(er_nibble), .er_unarmed(er_unarmed),
	.so_req(1'b0), .so_ack(), .so_rdata(), .so_avail(),
	.si_req(1'b0), .si_wdata(32'd0), .si_eval(1'b0), .si_ack(), .si_blkend(), .si_avail(),
	.lp_req(1'b0), .lp_ack(), .lp_rdata(), .lp_avail(),
	.dd_req(1'b0), .dd_we(1'b0), .dd_wdata(8'd0), .dd_ack(), .dd_rdata(), .dd_avail(), .dd_blkend(),
	.int_scsi_dma(), .int_snd_out_dma(), .int_snd_in_dma(), .int_printer_dma(),
	.int_dsp_dma(), .int_en_tx_dma(int_en_tx_dma), .int_en_rx_dma(int_en_rx_dma)
);

tc_enet u_enet (
	.clk(clk), .reset(reset),
	.stb(en_stb), .we(en_we), .addr(en_addr), .be(en_be), .wdata(en_wdata),
	.rdata(en_rdata), .ack(en_ack), .berr(en_berr),
	.et_req(et_req), .et_ack(et_ack), .et_rdata(et_rdata), .et_n(et_n), .et_err(et_err),
	.et_enable(et_enable), .et_room(et_room), .et_eop(et_eop), .et_done(et_done),
	.er_req(er_req), .er_wdata(er_wdata), .er_n(er_n), .er_ack(er_ack), .er_err(er_err),
	.er_enable(er_enable), .er_room(er_room), .er_eof(er_eof), .er_full(er_full),
	.er_nibble(er_nibble), .er_unarmed(er_unarmed),
	.int_en_tx(int_en_tx), .int_en_rx(int_en_rx),
	.connected(1'b1),
	.btx_req(btx_req), .btx_len(btx_len), .btx_addr(btx_addr), .btx_rd(btx_rd),
	.btx_q(btx_q), .btx_ack(btx_ack), .btx_done(btx_done),
	.brx_start(brx_start), .brx_len(brx_len), .brx_valid(brx_valid), .brx_data(brx_data),
	.brx_ready(brx_ready),
	.guest_mac(guest_mac), .guest_rx_mode(guest_rx_mode),
	.guest_mac_valid(guest_mac_valid), .guest_mac_stb(guest_mac_stb)
);

int checks = 0, errors = 0;

task automatic check(input bit cond, input string msg);
	checks++;
	if (!cond) begin
		errors++;
		$display("FAIL: %s", msg);
	end
endtask

task automatic en_wr8(input [3:0] off, input [7:0] v);
	@(posedge clk);
	en_stb <= 1'b1; en_we <= 1'b1; en_addr <= off[3:2];
	en_be <= 4'b1000 >> off[1:0]; en_wdata <= {4{v}};
	@(posedge clk);
	en_stb <= 1'b0; en_we <= 1'b0; en_be <= 4'd0;
	while (!en_ack) @(posedge clk);
endtask

task automatic en_rd8(input [3:0] off, output [7:0] v, output bit err);
	@(posedge clk);
	en_stb <= 1'b1; en_we <= 1'b0; en_addr <= off[3:2];
	en_be <= 4'b1000 >> off[1:0]; en_wdata <= 32'd0;
	@(posedge clk);
	en_stb <= 1'b0; en_be <= 4'd0;
	while (!en_ack) @(posedge clk);
	v   = en_rdata[31 - 8 * off[1:0] -: 8];
	err = en_berr;
endtask

task automatic dma_wr32(input [16:0] a, input [31:0] v);
	@(posedge clk);
	dma_stb <= 1'b1; dma_we <= 1'b1; dma_addr <= a[16:2]; dma_be <= 4'hF; dma_wdata <= v;
	@(posedge clk);
	dma_stb <= 1'b0; dma_we <= 1'b0; dma_be <= 4'd0;
	while (!dma_ack) @(posedge clk);
endtask

task automatic dma_rd32(input [16:0] a, output [31:0] v);
	@(posedge clk);
	dma_stb <= 1'b1; dma_we <= 1'b0; dma_addr <= a[16:2]; dma_be <= 4'hF; dma_wdata <= 32'd0;
	@(posedge clk);
	dma_stb <= 1'b0; dma_be <= 4'd0;
	while (!dma_ack) @(posedge clk);
	v = dma_rdata;
endtask

function automatic [31:0] crc32_calc(input int base, input int len);
	reg [31:0] c;
	int i, b;
	begin
		c = 32'hFFFF_FFFF;
		for (i = 0; i < len; i++) begin
			c = c ^ {24'd0, mem[base + i]};
			for (b = 0; b < 8; b++)
				c = c[0] ? ((c >> 1) ^ 32'hEDB8_8320) : (c >> 1);
		end
		crc32_calc = c;
	end
endfunction

initial begin : main
	reg [7:0] b;
	reg [31:0] sl, rem;
	bit err, ok;
	int k;

	repeat (4) @(posedge clk);
	reset <= 1'b0;
	repeat (4) @(posedge clk);

	en_wr8(4'h6, 8'h00);
	en_rd8(4'h2, b, err);
	check(err, "RX status read without TPE|LOOP raises bus error");

	en_wr8(4'h8, 8'h00); en_wr8(4'h9, 8'h00); en_wr8(4'hA, 8'h0F);
	en_wr8(4'hB, 8'h12); en_wr8(4'hC, 8'h34); en_wr8(4'hD, 8'h56);
	en_wr8(4'h4, 8'h02);
	en_rd8(4'h2, b, err);
	check(!err, "RX status read with LOOP=1 succeeds");

	mem['h100 + 0]  = 8'h00; mem['h100 + 1]  = 8'h00; mem['h100 + 2]  = 8'h0F;
	mem['h100 + 3]  = 8'h12; mem['h100 + 4]  = 8'h34; mem['h100 + 5]  = 8'h56;
	mem['h100 + 6]  = 8'h00; mem['h100 + 7]  = 8'h00; mem['h100 + 8]  = 8'h0F;
	mem['h100 + 9]  = 8'hAA; mem['h100 + 10] = 8'hBB; mem['h100 + 11] = 8'hCC;
	mem['h100 + 12] = 8'h08; mem['h100 + 13] = 8'h00;

	for (k = 0; k < 24; k++) mem['h202 + k] = 8'h30 + k[7:0];

	dma_wr32(17'h00150, 32'h0014_0000);
	dma_wr32(17'h04150, 32'h0400_0400);
	dma_wr32(17'h04154, 32'h0400_0800);
	dma_wr32(17'h00150, 32'h0005_0000);
	en_wr8(4'h5, 8'h82);

	dma_wr32(17'h00110, 32'h0010_0000);
	dma_wr32(17'h04110, 32'h0400_0100);
	dma_wr32(17'h04114, 32'h0400_010E);
	dma_wr32(17'h04118, 32'h0400_0202);
	dma_wr32(17'h0411C, 32'h8400_021A);
	dma_wr32(17'h00110, 32'h0003_0000);

	en_wr8(4'h1, 8'hBE);
	en_wr8(4'h3, 8'hDF);
	en_wr8(4'h4, 8'h82);

	k = 0;
	while (!int_en_rx && k < 2000) begin @(posedge clk); k++; end
	repeat (4) @(posedge clk);
	check(int_en_rx && int_en_tx && int_en_tx_dma && int_en_rx_dma,
	      "2-segment !EN_EOP -> EN_EOP loopback TX+RX completed");

	dma_rd32(17'h04050, sl);
	check(sl == 32'h0400_0440, $sformatf("saved limit = %08x (expected 04000440 = 64 bytes)", sl));

	ok = 1'b1;
	for (k = 0; k < 14; k++) if (mem['h400 + k] !== mem['h100 + k]) ok = 1'b0;
	for (k = 0; k < 24; k++) if (mem['h400 + 14 + k] !== mem['h202 + k]) ok = 1'b0;
	for (k = 38; k < 60; k++) if (mem['h400 + k] !== 8'h00) ok = 1'b0;
	check(ok, "14-byte header + unaligned 24-byte payload + 22 zero-pad bytes gathered intact");

	rem = crc32_calc('h400, 64);
	check(rem == 32'hDEBB_20E3, $sformatf("64-byte received frame passes IEEE 802.3 FCS residue (%08x)", rem));

	// Check 7: Turbo ROM post_enet_test single-descriptor TX without EN_EOP or SUPDATE
	en_wr8(4'h0, 8'hBE);
	en_wr8(4'h2, 8'hDF);
	dma_wr32(17'h00150, 32'h0014_0000);
	dma_wr32(17'h04150, 32'h0400_0500);
	dma_wr32(17'h04154, 32'h0400_0800);
	dma_wr32(17'h00150, 32'h0005_0000);
	dma_wr32(17'h00110, 32'h0014_0000);
	dma_wr32(17'h04110, 32'h0400_0100);
	dma_wr32(17'h04114, 32'h0400_0110); // EN_EOP (bit 31) = 0!
	dma_wr32(17'h00110, 32'h0001_0000); // ENABLE=1, SUPDATE=0!
	k = 0;
	while (!int_en_rx && k < 2000) begin @(posedge clk); k++; end
	repeat (4) @(posedge clk);
	en_rd8(4'h0, b, err);
	check(int_en_rx && (b[7] == 1'b1),
	      "Turbo single-buffer !EN_EOP & !SUPDATE TX completes with TX_READY");

	// Check 8: 3-mbuf TX chain (Mbuf 1 !EOP + Mbuf 2 !EOP via SUPDATE + Mbuf 3 EOP chained by delayed ISR)
	//          AND 60-byte wire TX runt zero-padding + guest_mac_valid / guest_rx_mode
	check(guest_mac_valid && (guest_rx_mode == 2'b10), "guest_mac_valid and guest_rx_mode published");
	en_wr8(4'h0, 8'hBE);
	en_wr8(4'h2, 8'hDF);
	en_wr8(4'h4, 8'h84);                         // TX_ENABLE | TPE (on_wire = 1, loopback = 0)
	for (k = 0; k < 16; k++) mem['h300 + k] = 8'hA0 + k[7:0];
	dma_wr32(17'h00110, 32'h0010_0000);          // EN_TX RESET
	dma_wr32(17'h04110, 32'h0400_0100);          // Mbuf 1: 14B (!EOP)
	dma_wr32(17'h04114, 32'h0400_010E);
	dma_wr32(17'h04118, 32'h0400_0202);          // Mbuf 2: 12B (!EOP)
	dma_wr32(17'h0411C, 32'h0400_020E);
	dma_wr32(17'h00110, 32'h0003_0000);          // ENABLE | SUPDATE
	// Simulate 68040 ISR latency (~80 clocks after Mbuf 2 finishes) before chaining Mbuf 3 (16B, EOP=1 -> 42B total)
	repeat (140) @(posedge clk);
	check(!btx_req, "3-mbuf TX waits for ISR instead of prematurely sending 2-mbuf fragment");
	dma_wr32(17'h04110, 32'h0400_0300);          // Mbuf 3: 16B (EOP=1) -> total 42B runt!
	dma_wr32(17'h04114, 32'h8400_0310);
	dma_wr32(17'h00110, 32'h0009_0000);          // SETENABLE | CLRCOMPLETE
	k = 0;
	while (!btx_req && k < 500) begin @(posedge clk); k++; end
	check(btx_req && (btx_len == 11'd60), $sformatf("3-mbuf 42B wire TX padded to 60B (got len=%0d)", btx_len));
	ok = 1'b1;
	for (k = 0; k < 60; k++) begin
		@(posedge clk); btx_addr <= k[10:0]; btx_rd <= 1'b1;
		@(posedge clk); btx_rd <= 1'b0;
		while (!btx_ack) @(posedge clk);
		if (k < 14  && btx_q !== mem['h100 + k]) ok = 1'b0;
		if (k >= 14 && k < 26 && btx_q !== mem['h202 + (k - 14)]) ok = 1'b0;
		if (k >= 26 && k < 42 && btx_q !== mem['h300 + (k - 26)]) ok = 1'b0;
		if (k >= 42 && btx_q !== 8'h00) ok = 1'b0;
	end
	@(posedge clk); btx_done <= 1'b1;
	@(posedge clk); btx_done <= 1'b0;
	repeat (2) @(posedge clk);
	check(ok, "3-mbuf 42B payload + 18 zero-pad bytes streamed cleanly to wire bridge");

	// Check 9: External wire <60B short packet sets RX_SHORT_PKT (0x08) when !rx_mode[3]
	en_wr8(4'h2, 8'hDF);
	while (!brx_ready) @(posedge clk);
	@(posedge clk); brx_start <= 1'b1; brx_len <= 11'd42;
	@(posedge clk); brx_start <= 1'b0;
	for (k = 0; k < 42; k++) begin
		@(posedge clk); brx_valid <= 1'b1; brx_data <= (k < 6) ? 8'hFF : 8'h55;
	end
	@(posedge clk); brx_valid <= 1'b0;
	repeat (6) @(posedge clk);
	en_rd8(4'h2, b, err);
	check(b == 8'h08, $sformatf("short 42B wire RX with !ENA_SHORT sets RX_SHORT_PKT (got %02x)", b));
	en_wr8(4'h2, 8'hDF);

	// Check 10: Late-ISR EN_RX chain promotion (SETSUPDATE|CLRCOMPLETE when COMPLETE && !ENABLE)
	dma_wr32(17'h00150, 32'h0010_0000);          // RESET
	dma_wr32(17'h04150, 32'h0400_0600);
	dma_wr32(17'h04154, 32'h0400_0700);
	dma_wr32(17'h00150, 32'h0001_0000);          // ENABLE=1, SUPDATE=0
	// Deliver 1 valid 60B broadcast frame from wire so EN_RX completes -> COMPLETE=1, ENABLE=0
	while (!brx_ready) @(posedge clk);
	@(posedge clk); brx_start <= 1'b1; brx_len <= 11'd60;
	@(posedge clk); brx_start <= 1'b0;
	for (k = 0; k < 60; k++) begin
		@(posedge clk); brx_valid <= 1'b1; brx_data <= (k < 6) ? 8'hFF : k[7:0];
	end
	@(posedge clk); brx_valid <= 1'b0;
	k = 0;
	while (!int_en_rx_dma && k < 500) begin @(posedge clk); k++; end
	check(int_en_rx_dma && !er_enable, "EN_RX single buffer completed (COMPLETE=1, ENABLE=0)");
	// Late ISR prepares Buffer 3 in Start/Stop and issues SETSUPDATE | CLRCOMPLETE (0x000A_0000)
	dma_wr32(17'h04158, 32'h0400_0700);
	dma_wr32(17'h0415C, 32'h0400_0800);
	dma_wr32(17'h00150, 32'h000A_0000);
	dma_rd32(17'h00150, sl);
	check((sl == 32'h0900_0000) && er_enable, $sformatf("late ISR chain promoted Buffer 3 (CSR=%08x)", sl));

	// Check 11: EN_RESET mid-TX aborts btx_req cleanly
	en_wr8(4'h0, 8'hBE);
	dma_wr32(17'h00110, 32'h0010_0000);
	dma_wr32(17'h04110, 32'h0400_0100);
	dma_wr32(17'h04114, 32'h8400_0110);
	dma_wr32(17'h00110, 32'h0001_0000);
	k = 0;
	while (!btx_req && k < 200) begin @(posedge clk); k++; end
	check(btx_req, "wire TX entered E_BTX");
	en_wr8(4'h6, 8'h80);                         // EN_RESET = 1
	@(posedge clk);
	check(!btx_req, "EN_RESET aborted in-flight btx_req");

	if (errors == 0) begin
		$display("PASS: tb_tc_enet (%0d checks)", checks);
		$finish;
	end else begin
		$display("FAIL: tb_tc_enet (%0d of %0d failed)", errors, checks);
		$fatal(1, "tb_tc_enet failed");
	end
end

endmodule
