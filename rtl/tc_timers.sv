module tc_timers #(parameter CLK_HZ = 33000000)
(
	input             clk,
	input             reset,

	input             stb,
	input             we,
	input             sel_hc,
	input             a2,
	input       [3:2] be,
	input      [31:16] wdata,
	output reg [31:0] rdata,
	output reg        ack,

	output reg        int_timer
);

localparam US_DIV = CLK_HZ / 1000000;

localparam integer PW = (US_DIV > 1) ? $clog2(US_DIV) : 1;
localparam [PW-1:0] PMAX = PW'(US_DIV - 1);
reg [PW-1:0] presc;
wire us_tick = (presc == PMAX);

reg [19:0] evc, evc_latch;

reg  [7:0] hc0, hc1, csr, rem_lo;
reg [15:0] period, rem;

always @(posedge clk) begin
	ack <= 1'b0;
	if (reset) begin
		presc     <= {PW{1'b0}};
		evc       <= 20'd0;
		evc_latch <= 20'd0;
		hc0       <= 8'd0;
		hc1       <= 8'd0;
		csr       <= 8'd0;
		period    <= 16'd0;
		rem       <= 16'hFFFF;
		rem_lo    <= 8'hFF;
		int_timer <= 1'b0;
		rdata     <= 32'd0;
	end
	else begin
		presc <= us_tick ? {PW{1'b0}} : presc + 1'd1;
		if (us_tick) evc <= evc + 20'd1;

		if (us_tick && csr[7] && rem != 16'd0) begin
			if (rem == 16'd1) begin
				rem       <= period;
				int_timer <= 1'b1;
			end
			else rem <= rem - 16'd1;
		end

		if (stb) begin
			ack <= 1'b1;
			if (!sel_hc) begin
				if (we) begin
					if (be[3]) evc <= 20'd0;
				end
				else if (be[3]) begin
					evc_latch <= evc;
					rdata     <= {12'd0, evc};
				end
				else rdata <= {12'd0, evc_latch};
			end
			else if (!a2) begin
				rdata <= {rem[15:8], be[3] ? rem[7:0] : rem_lo, 16'd0};
				if (!we && be[3] && !be[2]) rem_lo <= rem[7:0];
				if (we) begin
					if (be[3]) hc0 <= wdata[31:24];
					if (be[2]) hc1 <= wdata[23:16];
				end
			end
			else begin
				rdata <= {csr, 24'd0};
				if (be[3]) begin
					int_timer <= 1'b0;
					if (we) begin
						csr <= wdata[31:24] & 8'hBF;
						if (wdata[30]) begin
							period <= {hc0, hc1};
							rem    <= {hc0, hc1};
						end
					end
				end
			end
		end
	end
end

endmodule
