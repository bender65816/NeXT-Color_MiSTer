module tc_scc
#(
	parameter CLK_HZ = 33000000
)
(
	input             clk,
	input             reset,

	input             stb,
	input             we,
	input             a2,
	input       [3:0] be,
	input      [31:0] wdata,
	output reg [31:0] rdata,
	output reg        ack,

	output            irq,

	output            txd_a,
	input             rxd_a,
	input             cts_a_n,
	input             dcd_a_n,
	output            rts_a_n,
	output            dtr_a_n,

	output            txd_b,
	input             rxd_b,
	input             cts_b_n,
	input             dcd_b_n,
	output            rts_b_n,
	output            dtr_b_n
);

reg [7:0] clkb;

reg        busy;
reg        pend_we;
reg  [3:0] pend_be;
reg [31:0] pend_wdata;
reg [31:0] pend_rdata;
reg        gap_wait;

reg  [1:0] last_reg_i;

wire [3:0]  act_be    = busy ? pend_be    : (stb && !a2 ? be : 4'd0);
wire        act_we    = busy ? pend_we    : we;
wire [31:0] act_wdata = busy ? pend_wdata : wdata;
wire [1:0]  reg_i     = act_be[3] ? 2'd0 : act_be[2] ? 2'd1 : act_be[1] ? 2'd2 : 2'd3;
wire [3:0]  lane_mask = 4'b1000 >> reg_i;
wire [3:0]  rem_be    = act_be & ~lane_mask;
wire [7:0]  wb        = (reg_i == 2'd0) ? act_wdata[31:24] :
                        (reg_i == 2'd1) ? act_wdata[23:16] :
                        (reg_i == 2'd2) ? act_wdata[15:8]  : act_wdata[7:0];

wire       chip = ((stb && !a2 && !busy && be != 4'd0) || (busy && !gap_wait));
wire [1:0] eff_reg_i = chip ? reg_i : last_reg_i;
wire [7:0] scc_dout;

reg en_3684, en_4000, en_10m;
generate if (CLK_HZ == 28000000) begin : g_clk28m
	reg [12:0] acc_3684;
	reg  [2:0] cnt_4000;
	reg  [3:0] acc_10m;
	always @(posedge clk) begin
		if (reset) begin
			acc_3684 <= 13'd0; cnt_4000 <= 3'd0; acc_10m <= 4'd0;
			en_3684  <= 1'b0;  en_4000  <= 1'b0; en_10m  <= 1'b0;
		end else begin
			if (acc_3684 >= 13'd3799) begin
				acc_3684 <= acc_3684 - 13'd3799;
				en_3684  <= 1'b1;
			end else begin
				acc_3684 <= acc_3684 + 13'd576;
				en_3684  <= 1'b0;
			end
			if (cnt_4000 == 3'd6) begin
				cnt_4000 <= 3'd0;
				en_4000  <= 1'b1;
			end else begin
				cnt_4000 <= cnt_4000 + 3'd1;
				en_4000  <= 1'b0;
			end
			if (acc_10m >= 4'd9) begin
				acc_10m <= acc_10m - 4'd9;
				en_10m  <= 1'b1;
			end else begin
				acc_10m <= acc_10m + 4'd5;
				en_10m  <= 1'b0;
			end
		end
	end
end else if (CLK_HZ == 29000000) begin : g_clk29m
	// Exact reduced ratios at 29 MHz: 3.6864M = 2304/18125, 4M = 4/29, 10M = 10/29
	reg [14:0] acc_3684;
	reg  [4:0] acc_4000, acc_10m;
	always @(posedge clk) begin
		if (reset) begin
			acc_3684 <= 15'd0; acc_4000 <= 5'd0; acc_10m <= 5'd0;
			en_3684  <= 1'b0;  en_4000  <= 1'b0; en_10m  <= 1'b0;
		end else begin
			if (acc_3684 >= 15'd15821) begin
				acc_3684 <= acc_3684 - 15'd15821;
				en_3684  <= 1'b1;
			end else begin
				acc_3684 <= acc_3684 + 15'd2304;
				en_3684  <= 1'b0;
			end
			if (acc_4000 >= 5'd25) begin
				acc_4000 <= acc_4000 - 5'd25;
				en_4000  <= 1'b1;
			end else begin
				acc_4000 <= acc_4000 + 5'd4;
				en_4000  <= 1'b0;
			end
			if (acc_10m >= 5'd19) begin
				acc_10m <= acc_10m - 5'd19;
				en_10m  <= 1'b1;
			end else begin
				acc_10m <= acc_10m + 5'd10;
				en_10m  <= 1'b0;
			end
		end
	end
end else if (CLK_HZ == 30000000) begin : g_clk30m
	// Exact reduced ratios at 30 MHz: 3.6864M = 384/3125, 4M = 2/15, 10M = 1/3
	reg [11:0] acc_3684;
	reg  [3:0] acc_4000;
	reg  [1:0] cnt_10m;
	always @(posedge clk) begin
		if (reset) begin
			acc_3684 <= 12'd0; acc_4000 <= 4'd0; cnt_10m <= 2'd0;
			en_3684  <= 1'b0;  en_4000  <= 1'b0; en_10m  <= 1'b0;
		end else begin
			if (acc_3684 >= 12'd2741) begin
				acc_3684 <= acc_3684 - 12'd2741;
				en_3684  <= 1'b1;
			end else begin
				acc_3684 <= acc_3684 + 12'd384;
				en_3684  <= 1'b0;
			end
			if (acc_4000 >= 4'd13) begin
				acc_4000 <= acc_4000 - 4'd13;
				en_4000  <= 1'b1;
			end else begin
				acc_4000 <= acc_4000 + 4'd2;
				en_4000  <= 1'b0;
			end
			if (cnt_10m == 2'd2) begin
				cnt_10m <= 2'd0;
				en_10m  <= 1'b1;
			end else begin
				cnt_10m <= cnt_10m + 2'd1;
				en_10m  <= 1'b0;
			end
		end
	end
end else begin : g_clk_gen
	localparam [25:0] HZ_3684 = 26'd3686400;
	localparam [25:0] HZ_4000 = 26'd4000000;
	localparam [25:0] HZ_10M  = 26'd10000000;
	localparam [25:0] HZ_CLK  = CLK_HZ;
	reg [25:0] acc_3684, acc_4000, acc_10m;
	always @(posedge clk) begin
		if (reset) begin
			acc_3684 <= 26'd0; acc_4000 <= 26'd0; acc_10m <= 26'd0;
			en_3684  <= 1'b0;  en_4000  <= 1'b0;  en_10m  <= 1'b0;
		end else begin
			en_3684 <= 1'b0;
			en_4000 <= 1'b0;
			en_10m  <= 1'b0;
			if (acc_3684 + HZ_3684 >= HZ_CLK) begin acc_3684 <= acc_3684 + HZ_3684 - HZ_CLK; en_3684 <= 1'b1; end
			else acc_3684 <= acc_3684 + HZ_3684;
			if (acc_4000 + HZ_4000 >= HZ_CLK) begin acc_4000 <= acc_4000 + HZ_4000 - HZ_CLK; en_4000 <= 1'b1; end
			else acc_4000 <= acc_4000 + HZ_4000;
			if (acc_10m + HZ_10M >= HZ_CLK) begin acc_10m <= acc_10m + HZ_10M - HZ_CLK; en_10m <= 1'b1; end
			else acc_10m <= acc_10m + HZ_10M;
		end
	end
end endgenerate

reg [1:0] div_4m;
always @(posedge clk) begin
	if (reset) div_4m <= 2'd0;
	else if (en_4000) div_4m <= div_4m + 2'd1;
end
wire en_2000   = en_4000 && div_4m[0];
wire clk_2m_sq = div_4m[0];
wire clk_1m_sq = div_4m[1];

wire [7:0] clk_wbyte = (be[3] ? wdata[31:24] : 8'h00) | (be[2] ? wdata[23:16] : 8'h00) |
                       (be[1] ? wdata[15:8]  : 8'h00) | (be[0] ? wdata[7:0]   : 8'h00);
wire       pclk_en  = (clkb[5:4] == 2'd3) ? en_10m  :
                      (clkb[5:4] != 2'd0) ? en_4000 : en_3684;
wire       rtxca_en = (clkb[1:0] == 2'd0) ? en_3684 :
                      (clkb[1:0] == 2'd1) ? en_10m  :
                      (clkb[1:0] == 2'd2) ? en_4000 : en_2000;
wire       rtxcb_en = (clkb[3:2] == 2'd0) ? en_3684 :
                      (clkb[3:2] == 2'd1) ? en_10m  :
                      (clkb[3:2] == 2'd2) ? en_4000 : en_2000;
wire       trxc_a   = (clkb[1:0] == 2'd3) ? clk_2m_sq :
                      (clkb[1:0] == 2'd1) ? clk_1m_sq : 1'b0;
wire       trxc_b   = (clkb[3:2] == 2'd3) ? clk_2m_sq :
                      (clkb[3:2] == 2'd1) ? clk_1m_sq : 1'b0;

reg clk_rst;
reg scc_rst_n;
always @(posedge clk) begin
	clk_rst   <= stb && a2 && we && (be != 4'd0) && clkb[7] && !clk_wbyte[7];
	scc_rst_n <= !(reset || clk_rst);
end

always @(posedge clk) begin : bus_seq
	reg [31:0] rmerge;
	ack <= 1'b0;
	if (reset) begin
		clkb       <= 8'd0;
		rdata      <= 32'd0;
		busy       <= 1'b0;
		pend_we    <= 1'b0;
		pend_be    <= 4'd0;
		pend_wdata <= 32'd0;
		pend_rdata <= 32'd0;
		gap_wait   <= 1'b0;
		last_reg_i <= 2'd0;
	end
	else if (stb && a2) begin
		ack   <= 1'b1;
		rdata <= {4{clkb}};
		if (we && be != 4'd0) clkb <= clk_wbyte;
	end
	else if (stb && !a2 && !busy && be == 4'd0) begin
		ack   <= 1'b1;
		rdata <= 32'd0;
	end
	else if (busy && gap_wait) begin
		gap_wait <= 1'b0;
	end
	else if (chip) begin
		last_reg_i <= reg_i;
		rmerge = busy ? pend_rdata : 32'd0;
		case (reg_i)
		2'd0: rmerge[31:24] = scc_dout;
		2'd1: rmerge[23:16] = scc_dout;
		2'd2: rmerge[15:8]  = scc_dout;
		2'd3: rmerge[7:0]   = scc_dout;
		endcase
		if (!busy && rem_be == 4'd0) begin
			rdata <= {4{scc_dout}};
			ack   <= 1'b1;
		end
		else if (rem_be == 4'd0) begin
			busy  <= 1'b0;
			rdata <= rmerge;
			ack   <= 1'b1;
		end
		else begin
			busy       <= 1'b1;
			pend_we    <= act_we;
			pend_be    <= rem_be;
			pend_wdata <= act_wdata;
			pend_rdata <= rmerge;
			gap_wait   <= 1'b1;
		end
	end
end

wire int_n;
assign irq = !int_n;

z8530_scc #(
	.SOFT_RESET_EN(1),
	.RR8_CTRL_POP(1),
	.UNIPLUS_BAUD_PATCH_B(0),
	.AUTO_ENABLES_EN(1),
	.RTXC_XTAL_FULLRATE_A(1),
	.RTXC_XTAL_FULLRATE_B(1),
	.BRG_SRC_RUNTIME(1),
	.SHARED_WR2_WR9_B(1),
	.IP_DATASHEET(1),
	.TX_DATASHEET(1),
	.SINGLE_CLOCK(1)
) scc (
	.clk(clk), .pclk(clk), .sclk(clk),
	.pclk_en(pclk_en), .sclk_en(pclk_en),
	.rtxca_en(rtxca_en), .rtxcb_en(rtxcb_en),
	.reset_n(scc_rst_n),

	.cs_n(!chip), .rd_n(!(chip && !act_we)), .wr_n(!(chip && act_we)),
	.a_b(eff_reg_i[0]), .d_c(eff_reg_i[1]),
	.data_in(wb), .data_out(scc_dout), .data_oe(),

	.int_n(int_n), .intack_n(1'b1),

	.rxca(trxc_a), .txca(trxc_a), .rxda(rxd_a), .txda(txd_a),
	.ctsa_n(cts_a_n), .dcda_n(dcd_a_n), .synca_n(1'b1), .rtsa_n(rts_a_n), .dtra_n(dtr_a_n),

	.rxcb(trxc_b), .txcb(trxc_b), .rxdb(rxd_b), .txdb(txd_b),
	.ctsb_n(cts_b_n), .dcdb_n(dcd_b_n), .syncb_n(1'b1), .rtsb_n(rts_b_n), .dtrb_n(dtr_b_n)
);

endmodule
