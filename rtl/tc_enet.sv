module tc_enet
(
	input             clk,
	input             reset,

	input             stb,
	input             we,
	input       [3:2] addr,
	input       [3:0] be,
	input      [31:0] wdata,
	output reg [31:0] rdata,
	output reg        ack,
	output reg        berr,

	output reg        et_req,
	input             et_ack,
	input      [31:0] et_rdata,
	input       [2:0] et_n,
	input             et_err,
	input             et_enable,
	input             et_room,
	input             et_eop,
	output reg        et_done,

	output reg        er_req,
	output reg [31:0] er_wdata,
	output reg  [2:0] er_n,
	input             er_ack,
	input             er_err,
	input             er_enable,
	input             er_room,
	output reg        er_eof,
	output reg        er_full,
	input       [3:0] er_nibble,
	input             er_unarmed,

	output            int_en_tx,
	output            int_en_rx,

	input             connected,
	output reg        btx_req,
	output reg [10:0] btx_len,
	input      [10:0] btx_addr,
	input             btx_rd,
	output      [7:0] btx_q,
	output            btx_ack,
	input             btx_done,
	input             brx_start,
	input      [10:0] brx_len,
	input             brx_valid,
	input       [7:0] brx_data,
	output            brx_ready,
	output     [47:0] guest_mac,
	output      [1:0] guest_rx_mode,
	output reg        guest_mac_valid,
	output reg        guest_mac_stb
);

localparam [7:0] TX_READY = 8'h80, TX_NET_BUSY = 8'h40, TX_RECVD = 8'h20,
                 TX_16COLLS = 8'h02;
localparam [7:0] RX_PKT_OK = 8'h80, RX_SHORT_PKT = 8'h08, RX_OVERFLOW = 8'h01;

reg  [7:0] tx_status, tx_mask, rx_status, rx_mask, tx_mode, rx_mode;
reg        in_reset;
reg  [7:0] mac [0:5];

wire loopback = tx_mode[1];
wire badtpe   = tx_mode[2] && !connected;
wire on_wire  = !loopback && tx_mode[2] && connected;

assign guest_mac     = {mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]};
assign guest_rx_mode = rx_mode[1:0];

assign int_en_tx = |(tx_status & tx_mask);
assign int_en_rx = |(rx_status & rx_mask);

reg  [31:0] fbuf [0:511];
reg  [31:0] fq;
reg         f_we;
reg   [8:0] f_waddr, f_raddr;
reg  [31:0] f_wdata;
always @(posedge clk) begin
	if (f_we) fbuf[f_waddr] <= f_wdata;
	fq <= fbuf[f_raddr];
end

function automatic [7:0] reg_read;
	input [3:0] a;
	begin
		case (a)
		4'h0: reg_read = tx_status;
		4'h1: reg_read = tx_mask;
		4'h2: reg_read = rx_status;
		4'h3: reg_read = rx_mask;
		4'h4: reg_read = tx_mode;
		4'h5: reg_read = rx_mode;
		4'h6: reg_read = {in_reset, badtpe, 6'd0};
		4'h7: reg_read = {4'd0, er_nibble};
		4'h8: reg_read = mac[0];
		4'h9: reg_read = mac[1];
		4'hA: reg_read = mac[2];
		4'hB: reg_read = mac[3];
		4'hC: reg_read = mac[4];
		4'hD: reg_read = mac[5];
		default: reg_read = 8'h00;
		endcase
	end
endfunction

function automatic [31:0] crc32_step(input [31:0] c_in, input [7:0] b_in);
	reg [31:0] c;
	integer k;
	begin
		c = c_in ^ {24'd0, b_in};
		for (k = 0; k < 8; k = k + 1)
			c = c[0] ? ((c >> 1) ^ 32'hEDB8_8320) : (c >> 1);
		crc32_step = c;
	end
endfunction

localparam [3:0] E_IDLE = 4'd0, E_TX = 4'd1, E_SEND = 4'd2, E_RXRD = 4'd3,
                 E_RXREQ = 4'd4, E_RXCHK = 4'd5, E_RXWAIT = 4'd6,
                 E_BTX = 4'd7, E_BRX = 4'd8, E_BRXEND = 4'd9,
                 E_TX_UNPACK = 4'd10, E_TX_CHAIN = 4'd11, E_PAD_FCS = 4'd12;
(* syn_encoding = "user" *) reg   [3:0] est;
reg  [11:0] tx_len;
reg  [11:0] rx_len;
reg  [11:0] pos;
reg  [31:0] tx_sh;
reg   [2:0] tx_rem;
reg  [31:0] crc;
reg   [2:0] fcs_cnt;

reg         dst_bc0, dst_me0, bcast, mcast, me;

wire for_me = rx_mode[7] && (rx_mode[0] || bcast || (rx_mode[2] && mcast) ||
                             (rx_mode[1] && (me || mcast)));

wire [11:0] left  = rx_len - pos;
wire  [2:0] n_now = (left >= 12'd4) ? 3'd4 : left[2:0];

reg        b_p1, b_p2, b_zero1, b_zero2;
reg  [1:0] b_lane1, b_lane2;
reg        rx_is_wire;
reg  [8:0] tx_chain_wait;
reg [10:0] rx_hold_cnt;
assign btx_ack = b_p2;
assign btx_q   = b_zero2 ? 8'h00 :
                 ((b_lane2 == 2'd0) ? fq[31:24] : (b_lane2 == 2'd1) ? fq[23:16] :
                  (b_lane2 == 2'd2) ? fq[15:8]  : fq[7:0]);

assign brx_ready = on_wire && !in_reset && est == E_IDLE &&
                   !(er_unarmed && rx_hold_cnt != 11'd0);
reg  [31:8] bw;
reg  [10:0] brx_n;

wire        need_pad60 = !rx_is_wire && (pos < 12'd60);
wire  [7:0] strm_byte = (est == E_TX_UNPACK) ? tx_sh[31:24] :
                        (est == E_PAD_FCS)   ? (need_pad60 ? 8'h00 : ~crc[7:0]) :
                                               brx_data;
wire [11:0] strm_pos  = (est == E_TX_UNPACK) ? tx_len : pos;
wire [31:0] bw_next   = (strm_pos[1:0] == 2'd0) ? {strm_byte, 24'd0} :
                        (strm_pos[1:0] == 2'd1) ? {bw[31:24], strm_byte, 16'd0} :
                        (strm_pos[1:0] == 2'd2) ? {bw[31:16], strm_byte, 8'd0} :
                                                  {bw[31:8],  strm_byte};

wire        d_step1 = (strm_pos == 12'd5);
wire [15:0] d_mac_h = d_step1 ? {mac[4], mac[5]} : {mac[0], mac[1]};
wire        d_eq_h  = (bw_next[31:16] == d_mac_h);
wire        d_eq_l  = (bw_next[15:0]  == {mac[2], mac[3]});
wire        d_ff_h  = &bw_next[31:16];
wire        d_ff_l  = &bw_next[15:0];
wire [31:0] crc_next    = crc32_step(crc, strm_byte);
wire        strm_unpack = (est == E_TX_UNPACK);
wire        strm_brx    = (est == E_BRX) && brx_valid;
wire        strm_pad    = (est == E_PAD_FCS) && need_pad60;
wire        strm_fcs    = (est == E_PAD_FCS) && !need_pad60 && (fcs_cnt < 3'd4);
wire        strm_push   = strm_unpack || strm_brx || strm_pad || strm_fcs;
wire        strm_crc    = strm_unpack || strm_brx || strm_pad;
wire        strm_hdr    = strm_unpack || strm_brx;

integer i;
always @(posedge clk) begin
	ack     <= 1'b0;
	berr    <= 1'b0;
	f_we    <= 1'b0;
	et_done <= 1'b0;
	er_eof  <= 1'b0;
	er_full <= 1'b0;
	guest_mac_stb <= 1'b0;
	if (reset) begin
		tx_status <= 8'd0; tx_mask <= 8'd0; rx_status <= 8'd0; rx_mask <= 8'd0;
		tx_mode <= 8'd0; rx_mode <= 8'd0; in_reset <= 1'b1;
		for (i = 0; i < 6; i = i + 1) mac[i] <= 8'd0;
		guest_mac_valid <= 1'b0;
		est <= E_IDLE;
		et_req <= 1'b0; er_req <= 1'b0; er_wdata <= 32'd0; er_n <= 3'd0;
		tx_len <= 12'd0; rx_len <= 12'd0; pos <= 12'd0;
		tx_sh <= 32'd0; tx_rem <= 3'd0; crc <= 32'hFFFF_FFFF; fcs_cnt <= 3'd0;
		dst_bc0 <= 1'b0; dst_me0 <= 1'b0; bcast <= 1'b0; mcast <= 1'b0; me <= 1'b0;
		f_waddr <= 9'd0; f_raddr <= 9'd0; f_wdata <= 32'd0;
		rdata <= 32'd0;
		btx_req <= 1'b0; btx_len <= 11'd0;
		b_p1 <= 1'b0; b_p2 <= 1'b0; b_zero1 <= 1'b0; b_zero2 <= 1'b0;
		b_lane1 <= 2'd0; b_lane2 <= 2'd0;
		rx_is_wire <= 1'b0; tx_chain_wait <= 9'd0; rx_hold_cnt <= 11'd0;
		bw <= 24'd0; brx_n <= 11'd0;
	end
	else begin
		b_p1    <= 1'b0;
		b_p2    <= b_p1;
		b_zero2 <= b_zero1;
		b_lane2 <= b_lane1;
		if (!er_unarmed) rx_hold_cnt <= 11'd0;
		else if (rx_hold_cnt != 11'd0) rx_hold_cnt <= rx_hold_cnt - 11'd1;

		if (strm_push) begin
			bw <= bw_next[31:8];
			if (!strm_pos[11]) begin
				f_we    <= 1'b1;
				f_waddr <= strm_pos[10:2];
				f_wdata <= bw_next;
				if (strm_crc) crc <= crc_next;
			end
		end
		if (strm_hdr && !strm_pos[11]) begin
			if (strm_pos == 12'd0) mcast <= strm_byte[0];
			if (strm_pos == 12'd3) begin
				dst_bc0 <= d_ff_h && d_ff_l;
				dst_me0 <= d_eq_h && d_eq_l;
			end
			if (strm_pos == 12'd5) begin
				bcast <= dst_bc0 && d_ff_h;
				me    <= dst_me0 && d_eq_h;
			end
		end

		case (est)
		E_IDLE: begin
			if (brx_start && brx_ready) begin
				brx_n      <= brx_len;
				pos        <= 12'd0;
				crc        <= 32'hFFFF_FFFF;
				dst_bc0    <= 1'b0; dst_me0 <= 1'b0;
				bcast      <= 1'b0; mcast   <= 1'b0; me <= 1'b0;
				rx_is_wire <= 1'b1;
				est        <= E_BRX;
			end
			else if (!in_reset && tx_mode[7] && !tx_status[6] && et_enable) begin
				tx_len     <= 12'd0;
				pos        <= 12'd0;
				crc        <= 32'hFFFF_FFFF;
				dst_bc0    <= 1'b0; dst_me0 <= 1'b0;
				bcast      <= 1'b0; mcast   <= 1'b0; me <= 1'b0;
				rx_is_wire <= 1'b0;
				et_req     <= et_room;
				est        <= E_TX;
			end
		end
		E_TX: begin
			if (et_ack) begin
				et_req <= 1'b0;
				tx_sh  <= et_rdata;
				tx_rem <= et_n;
				est    <= E_TX_UNPACK;
			end
			else if (et_err) begin
				et_req <= 1'b0;
				est    <= E_SEND;
			end
			else if (!et_req) begin
				et_done       <= 1'b1;
				tx_chain_wait <= 9'd511;
				est           <= et_eop ? E_SEND : E_TX_CHAIN;
			end
		end
		E_TX_UNPACK: begin
			if (!tx_len[11]) tx_len <= tx_len + 12'd1;
			tx_sh  <= {tx_sh[23:0], 8'd0};
			tx_rem <= tx_rem - 3'd1;
			if (tx_rem == 3'd1) begin
				if (et_room && et_enable) begin
					et_req <= 1'b1;
					est    <= E_TX;
				end else begin
					et_done       <= 1'b1;
					tx_chain_wait <= 9'd511;
					est           <= et_eop ? E_SEND : E_TX_CHAIN;
				end
			end
		end
		E_TX_CHAIN: begin
			if (in_reset || !tx_mode[7])
				est <= E_IDLE;
			else if (!et_done) begin
				if (et_enable) begin
					et_req <= et_room;
					est    <= E_TX;
				end else if (tx_chain_wait != 9'd0) begin
					// Allow ~18 us for the 68040 EN_TX DMA ISR to chain a 3rd+ mbuf
					// before committing a non-EOP packet (such as Turbo POST's single
					// !EN_EOP descriptor).
					tx_chain_wait <= tx_chain_wait - 9'd1;
				end else begin
					est <= E_SEND;
				end
			end
		end
		E_SEND: begin
			est <= E_IDLE;
			if (tx_len != 12'd0) begin
				if (on_wire) begin
					btx_req <= 1'b1;
					btx_len <= (tx_len < 12'd60)   ? 11'd60   :
					           (tx_len > 12'd1600) ? 11'd1600 : tx_len[10:0];
					est     <= E_BTX;
				end
				else if (!loopback)
					tx_status <= tx_status | TX_16COLLS | TX_READY;
				else if (for_me) begin
					tx_status <= tx_status | TX_NET_BUSY | TX_READY;
					pos       <= tx_len;
					fcs_cnt   <= 3'd0;
					est       <= E_PAD_FCS;
				end
				else tx_status <= tx_status | TX_READY;
			end
		end
		E_BTX: begin
			if (btx_rd) begin
				f_raddr <= btx_addr[10:2];
				b_lane1 <= btx_addr[1:0];
				b_zero1 <= ({1'b0, btx_addr} >= tx_len);
				b_p1    <= 1'b1;
			end
			if (btx_done) begin
				btx_req   <= 1'b0;
				tx_status <= tx_status | TX_READY;
				est       <= E_IDLE;
			end
		end
		E_BRX: begin
			if (brx_valid) begin
				pos <= pos + 12'd1;
				if (pos + 12'd1 == {1'b0, brx_n}) est <= E_BRXEND;
			end
		end
		E_BRXEND: begin
			if (for_me) begin
				if ((pos < 12'd60) && !rx_mode[3]) begin
					rx_status <= rx_status | RX_SHORT_PKT;
					est       <= E_IDLE;
				end
				else begin
					tx_status <= tx_status | TX_NET_BUSY;
					fcs_cnt   <= 3'd0;
					est       <= E_PAD_FCS;
				end
			end
			else est <= E_IDLE;
		end
		E_PAD_FCS: begin
			if (need_pad60) begin
				pos <= pos + 12'd1;
			end
			else if (fcs_cnt < 3'd4) begin
				crc     <= {8'hFF, crc[31:8]};
				pos     <= pos + 12'd1;
				fcs_cnt <= fcs_cnt + 3'd1;
			end
			else begin
				rx_len <= pos[11] ? 12'd2048 : pos;
				pos    <= 12'd0;
				est    <= E_RXCHK;
			end
		end
		E_RXWAIT: begin
			est <= E_RXCHK;
		end
		E_RXCHK: begin
			if (er_enable && er_room) begin
				f_raddr <= pos[10:2];
				est     <= E_RXRD;
			end
			else begin
				rx_status <= rx_status | RX_OVERFLOW;
				rx_mode   <= rx_mode & 8'h7F;
				tx_status <= tx_status & ~TX_NET_BUSY;
				est       <= E_IDLE;
			end
		end
		E_RXRD: begin
			est <= E_RXREQ;
		end
		E_RXREQ: begin
			if (!er_req && !er_ack) begin
				er_req   <= 1'b1;
				er_wdata <= fq;
				er_n     <= n_now;
			end
			if (er_ack) begin
				er_req <= 1'b0;
				pos    <= pos + {9'd0, er_n};
				if (pos + {9'd0, er_n} >= rx_len) begin
					er_eof    <= 1'b1;
					if (rx_is_wire) rx_hold_cnt <= 11'd1500;
					rx_status <= rx_status | RX_PKT_OK;
					tx_status <= (tx_status & ~TX_NET_BUSY) | (loopback ? TX_RECVD : 8'h00);
					est       <= E_IDLE;
				end
				else if (!er_room) begin
					er_full <= 1'b1;
					est     <= E_RXWAIT;
				end
				else begin
					f_raddr <= (pos[10:2] + 9'd1);
					est     <= E_RXRD;
				end
			end
			else if (er_err) begin
				er_req    <= 1'b0;
				tx_status <= tx_status & ~TX_NET_BUSY;
				est       <= E_IDLE;
			end
		end
		default: est <= E_IDLE;
		endcase

		if (stb) begin
			ack   <= 1'b1;
			rdata <= {reg_read({addr, 2'd0}), reg_read({addr, 2'd1}),
			          reg_read({addr, 2'd2}), reg_read({addr, 2'd3})};
			if (!we && addr == 2'd0 && be == 4'b0010 && tx_mode[2:1] == 2'b00)
				berr <= 1'b1;
			if (we) begin : wr
				integer l;
				reg [3:0] a;
				reg [7:0] v;
				for (l = 0; l < 4; l = l + 1) if (be[3 - l]) begin
					a = {addr, l[1:0]};
					v = wdata[31 - 8 * l -: 8];
					case (a)
					4'h0: tx_status <= tx_status & ~(v & 8'hBE);
					4'h1: tx_mask   <= v & 8'hBE;
					4'h2: rx_status <= rx_status & ~(v & 8'hDF);
					4'h3: rx_mask   <= v & 8'hDF;
					4'h4: tx_mode   <= v;
					4'h5: begin rx_mode <= v; if (guest_mac_valid) guest_mac_stb <= 1'b1; end
					4'h6: begin
						in_reset <= v[7];
						if (v[7]) begin
							tx_status   <= 8'd0;
							rx_status   <= 8'd0;
							tx_len      <= 12'd0;
							rx_len      <= 12'd0;
							pos         <= 12'd0;
							et_req      <= 1'b0;
							er_req      <= 1'b0;
							btx_req     <= 1'b0;
							b_p1        <= 1'b0;
							b_p2        <= 1'b0;
							rx_hold_cnt <= 11'd0;
							est         <= E_IDLE;
						end
					end
					4'h8: begin mac[0] <= v; if (guest_mac_valid) guest_mac_stb <= 1'b1; end
					4'h9: begin mac[1] <= v; if (guest_mac_valid) guest_mac_stb <= 1'b1; end
					4'hA: begin mac[2] <= v; if (guest_mac_valid) guest_mac_stb <= 1'b1; end
					4'hB: begin mac[3] <= v; if (guest_mac_valid) guest_mac_stb <= 1'b1; end
					4'hC: begin mac[4] <= v; if (guest_mac_valid) guest_mac_stb <= 1'b1; end
					4'hD: begin mac[5] <= v; guest_mac_valid <= 1'b1; guest_mac_stb <= 1'b1; end
					default: ;
					endcase
				end
			end
		end
	end
end

endmodule
