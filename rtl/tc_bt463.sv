module tc_bt463
(
	input             clk,
	input             reset,
	input             vbl_pulse,

	input             stb,
	input             we,
	input       [3:0] be,
	input      [31:0] wdata,
	output reg [31:0] rdata,
	output reg        ack,

	output reg  [2:0] pal_we,
	output reg  [9:0] pal_n,
	output reg  [7:0] pal_d,
	output reg        wtt_we,
	output reg  [3:0] wtt_n,
	output reg [23:0] wtt_d,
	output     [20:0] bt_cfg
);

reg [11:0] addr;
reg  [1:0] idx;
reg [15:0] wtt_tmp;
reg [15:0] wtt_rd_hi;

reg        init_run;
reg  [3:0] init_k;

reg        busy;
reg        pend_we;
reg  [3:0] pend_be;
reg [31:0] pend_wdata;
reg [31:0] pend_rdata;
reg        ram_wait;

reg  [1:0] cr0_mux;
reg  [1:0] cr0_blk;
reg  [6:0] cr1;
reg  [3:0] rm0_hi, rm1_hi, rm2_hi;
reg  [3:0] bm0_hi, bm1_hi, bm2_hi;
reg  [6:0] blink_cnt;
reg        blink_phase;

wire [3:0] eff_r = rm0_hi & (blink_phase ? 4'hF : ~bm0_hi);
wire [3:0] eff_g = rm1_hi & (blink_phase ? 4'hF : ~bm1_hi);
wire [3:0] eff_b = rm2_hi & (blink_phase ? 4'hF : ~bm2_hi);
assign bt_cfg = {cr0_mux, cr1, eff_b, eff_g, eff_r};

wire [6:0] blink_on  = (cr0_blk == 2'd3) ? 7'd64 : (cr0_blk == 2'd2) ? 7'd32 : 7'd16;
wire [6:0] blink_off = (cr0_blk == 2'd0) ? 7'd48 : blink_on;
wire [6:0] blink_dur = blink_phase ? blink_on : blink_off;

wire [3:0]  act_be    = busy ? pend_be    : (stb ? be : 4'd0);
wire        act_we    = busy ? pend_we    : we;
wire [31:0] act_wdata = busy ? pend_wdata : wdata;
wire [1:0]  lane      = act_be[3] ? 2'd0 : act_be[2] ? 2'd1 : act_be[1] ? 2'd2 : 2'd3;
wire [3:0]  lane_mask = 4'b1000 >> lane;
wire [3:0]  rem_be    = act_be & ~lane_mask;
wire [7:0]  wb        = (lane == 2'd0) ? act_wdata[31:24] :
                        (lane == 2'd1) ? act_wdata[23:16] :
                        (lane == 2'd2) ? act_wdata[15:8]  : act_wdata[7:0];

wire        need_ram  = !act_we && lane[1];
wire        has_req   = busy || (stb && act_be != 4'd0);
wire        step_en   = has_req && !init_run && !(need_ram && ram_wait);

wire        pal_valid = (addr < 12'h210);

(* ramstyle = "M10K, no_rw_check" *) reg  [7:0] pmem [0:2047];
(* ramstyle = "M10K, no_rw_check" *) reg  [7:0] cmem [0:63];
(* ramstyle = "M10K, no_rw_check" *) reg [23:0] wmem [0:15];
reg  [7:0] pq;
reg  [7:0] cq;
reg [23:0] wq;

integer i;
initial begin
	for (i = 0; i < 2048; i = i + 1) pmem[i] = 8'd0;
	for (i = 0; i < 64;   i = i + 1) cmem[i] = 8'd0;
	for (i = 0; i < 16;   i = i + 1) begin
		pmem[(i * 16) * 3 + 0] = {i[3:0], i[3:0]};
		pmem[(i * 16) * 3 + 1] = {i[3:0], i[3:0]};
		pmem[(i * 16) * 3 + 2] = {i[3:0], i[3:0]};
		wmem[i]                = 24'h000100;
	end
end

wire [10:0] p_addr = {addr[9:0], 1'b0} + {1'b0, addr[9:0]} + {9'd0, idx};
wire        reg_3b = (addr[3:1] == 3'b111);
wire  [5:0] reg_ix = ({1'b0, addr[3:0], 1'b0} + {2'b00, addr[3:0]}) +
                     (reg_3b ? {4'd0, idx} : 6'd0);
wire  [5:0] ccr_ix = 6'd48 + ({3'd0, addr[1:0], 1'b0} + {4'd0, addr[1:0]}) + {4'd0, idx};
wire  [5:0] c_addr = (addr[11:8] == 4'h1) ? ccr_ix : reg_ix;

wire w_ccr = step_en && act_we && lane == 2'd2 && addr[11:8] == 4'h1 && addr[7:2] == 6'd0 &&
             idx != 2'd3;
wire w_reg = step_en && act_we && lane == 2'd2 && addr[11:8] == 4'h2 && addr[7:4] == 4'h0 &&
             addr[3:0] != 4'h0 && (!reg_3b || idx != 2'd3);
wire w_pal = step_en && act_we && lane == 2'd3 && pal_valid && idx != 2'd3;
wire w_wtt = step_en && act_we && lane == 2'd2 && addr[11:8] == 4'h3 && addr[7:4] == 4'h0 &&
             idx == 2'd2;

always @(posedge clk) begin
	if (w_pal)          pmem[p_addr]    <= wb;
	if (w_reg || w_ccr) cmem[c_addr]    <= wb;
	if (w_wtt)          wmem[addr[3:0]] <= {wb, wtt_tmp};
	pq <= pmem[p_addr];
	cq <= cmem[c_addr];
	wq <= wmem[addr[3:0]];
end

always @(posedge clk) begin : host_seq
	reg  [7:0] rb;
	reg [31:0] rmerge;
	ack    <= 1'b0;
	pal_we <= 3'd0;
	wtt_we <= 1'b0;
	if (reset) begin
		addr        <= 12'd0;
		idx         <= 2'd0;
		wtt_tmp     <= 16'd0;
		wtt_rd_hi   <= 16'd0;
		rdata       <= 32'd0;
		pal_n       <= 10'd0;
		pal_d       <= 8'd0;
		wtt_n       <= 4'd0;
		wtt_d       <= 24'd0;
		init_run    <= 1'b1;
		init_k      <= 4'd0;
		busy        <= 1'b0;
		pend_we     <= 1'b0;
		pend_be     <= 4'd0;
		pend_wdata  <= 32'd0;
		pend_rdata  <= 32'd0;
		ram_wait    <= 1'b0;
		cr0_mux     <= 2'b01;
		cr0_blk     <= 2'b00;
		cr1         <= 7'd0;
		rm0_hi      <= 4'hF;
		rm1_hi      <= 4'hF;
		rm2_hi      <= 4'hF;
		bm0_hi      <= 4'h0;
		bm1_hi      <= 4'h0;
		bm2_hi      <= 4'h0;
		blink_cnt   <= 7'd0;
		blink_phase <= 1'b1;
	end
	else begin
		if (vbl_pulse) begin
			if (blink_cnt + 7'd1 >= blink_dur) begin
				blink_cnt   <= 7'd0;
				blink_phase <= ~blink_phase;
			end else begin
				blink_cnt <= blink_cnt + 7'd1;
			end
		end

		if (init_run) begin
			pal_we <= 3'b111;
			pal_n  <= {2'b00, init_k, 4'b0000};
			pal_d  <= {init_k, init_k};
			wtt_we <= 1'b1;
			wtt_n  <= init_k;
			wtt_d  <= 24'h000100;
			if (init_k == 4'hF) init_run <= 1'b0;
			init_k <= init_k + 4'd1;
		end

		if (stb && !busy && act_be == 4'd0) begin
			ack   <= 1'b1;
			rdata <= 32'd0;
		end
		else if (stb && !busy && !step_en) begin
			busy       <= 1'b1;
			pend_we    <= we;
			pend_be    <= be;
			pend_wdata <= wdata;
			pend_rdata <= 32'd0;
			ram_wait   <= 1'b0;
		end
		else if (step_en) begin
			rb       = 8'd0;
			ram_wait <= 1'b1;
			case (lane)
			2'd0: begin
				rb = addr[7:0];
				if (act_we) addr[7:0] <= wb;
				idx <= 2'd0;
			end
			2'd1: begin
				rb = {4'd0, addr[11:8]};
				if (act_we) addr[11:8] <= wb[3:0];
				idx <= 2'd0;
			end
			2'd2: begin
				case (addr[11:8])
				4'h1: begin
					if (addr[7:2] == 6'd0) begin
						rb = cq;
						if (w_ccr) begin
							pal_we <= 3'b001 << idx;
							pal_n  <= 10'h210 | {8'd0, addr[1:0]};
							pal_d  <= wb;
						end
						if (idx == 2'd2) begin idx <= 2'd0; addr <= (addr + 12'd1) & 12'hFFF; end
						else idx <= idx + 2'd1;
					end
				end
				4'h2: begin
					if (addr[7:0] < 8'h10) begin
						if (addr[3:0] == 4'h0) rb = 8'h2A;
						else rb = cq;
						if (w_reg) begin
							case (addr[3:0])
							4'h1: begin
								cr0_mux     <= wb[7:6];
								cr0_blk     <= wb[3:2];
								blink_cnt   <= 7'd0;
								blink_phase <= 1'b1;
							end
							4'h2: cr1    <= wb[6:0];
							4'h5: rm0_hi <= wb[7:4];
							4'h6: rm1_hi <= wb[7:4];
							4'h7: rm2_hi <= wb[7:4];
							4'h9: bm0_hi <= wb[7:4];
							4'hA: bm1_hi <= wb[7:4];
							4'hB: bm2_hi <= wb[7:4];
							default: ;
							endcase
						end
						if (reg_3b) begin
							if (idx == 2'd2) begin idx <= 2'd0; addr <= (addr + 12'd1) & 12'hFFF; end
							else idx <= idx + 2'd1;
						end else begin
							idx  <= 2'd0;
							addr <= (addr + 12'd1) & 12'hFFF;
						end
					end
					else if (addr[7:0] == 8'h20) begin
						rb = 8'h0A;
						if (!act_we) begin
							idx  <= 2'd0;
							addr <= (addr + 12'd1) & 12'hFFF;
						end
					end
				end
				4'h3: begin
					if (addr[7:0] < 8'h10) begin
						case (idx)
						2'd0: begin
							rb = wq[7:0];
							if (!act_we) wtt_rd_hi <= wq[23:8];
							if (act_we)  wtt_tmp   <= {wq[15:8], wb};
						end
						2'd1: begin
							rb = wtt_rd_hi[7:0];
							if (act_we) wtt_tmp[15:8] <= wb;
						end
						default: begin
							rb = wtt_rd_hi[15:8];
							if (w_wtt) begin
								wtt_we <= 1'b1;
								wtt_n  <= addr[3:0];
								wtt_d  <= {wb, wtt_tmp};
							end
						end
						endcase
						if (idx == 2'd2) begin idx <= 2'd0; addr <= (addr + 12'd1) & 12'hFFF; end
						else idx <= idx + 2'd1;
					end
				end
				default: ;
				endcase
			end
			default: begin
				if (pal_valid) rb = pq;
				if (w_pal) begin
					pal_we <= 3'b001 << idx;
					pal_n  <= addr[9:0];
					pal_d  <= wb;
				end
				if (idx == 2'd2) begin idx <= 2'd0; addr <= (addr + 12'd1) & 12'hFFF; end
				else idx <= idx + 2'd1;
			end
			endcase

			rmerge = busy ? pend_rdata : 32'd0;
			case (lane)
			2'd0: rmerge[31:24] = rb;
			2'd1: rmerge[23:16] = rb;
			2'd2: rmerge[15:8]  = rb;
			2'd3: rmerge[7:0]   = rb;
			endcase

			if (!busy && rem_be == 4'd0) begin
				rdata <= {rb, rb, rb, rb};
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
			end
		end
		else begin
			ram_wait <= 1'b0;
		end
	end
end

endmodule
