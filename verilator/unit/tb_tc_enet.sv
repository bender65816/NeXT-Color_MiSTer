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
wire        er_req, er_ack, er_err, er_enable, er_room, er_eof, er_full;
wire [31:0] er_wdata;
wire  [2:0] er_n;
wire  [3:0] er_nibble;

wire        btx_req, btx_ack;
wire [10:0] btx_len;
reg  [10:0] btx_addr = 11'd0;
reg         btx_rd = 1'b0, btx_done = 1'b0;
wire  [7:0] btx_q;
wire [47:0] guest_mac;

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
	.er_enable(er_enable), .er_room(er_room), .er_eof(er_eof), .er_full(er_full), .er_nibble(er_nibble),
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
	.er_enable(er_enable), .er_room(er_room), .er_eof(er_eof), .er_full(er_full), .er_nibble(er_nibble),
	.int_en_tx(int_en_tx), .int_en_rx(int_en_rx),
	.connected(1'b1),
	.btx_req(btx_req), .btx_len(btx_len), .btx_addr(btx_addr), .btx_rd(btx_rd),
	.btx_q(btx_q), .btx_ack(btx_ack), .btx_done(btx_done),
	.brx_start(1'b0), .brx_len(11'd0), .brx_valid(1'b0), .brx_data(8'd0), .brx_ready(),
	.guest_mac(guest_mac)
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

	if (errors == 0) begin
		$display("PASS: tb_tc_enet (%0d checks)", checks);
		$finish;
	end else begin
		$display("FAIL: tb_tc_enet (%0d of %0d failed)", errors, checks);
		$fatal(1, "tb_tc_enet failed");
	end
end

endmodule
