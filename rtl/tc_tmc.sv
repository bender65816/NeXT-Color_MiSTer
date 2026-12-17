module tc_tmc #(parameter CLK_HZ = 26000000)
(
	input             clk,
	input             reset,

	input             stb,
	input             we,
	input      [15:2] addr,
	input       [3:0] be,
	input      [31:0] wdata,
	output reg [31:0] rdata,
	output reg        ack,
	output reg        berr,

	input             vbl_pulse,

	output     [31:0] hreg,
	output     [31:0] vreg,
	output            video_enable,
	output            int_video,
	output            int_nmi,
	output     [31:0] control
);

localparam [31:0] SCR1_TC  = 32'hFFFF5FDF;
localparam [31:0] CTRL_RST = 32'h0D17038F;
localparam [31:0] H_RESET  = 32'h31048118;
localparam [31:0] V_RESET  = 32'h10430340;

localparam integer US_DIV = (CLK_HZ >= 1000000) ? (CLK_HZ / 1000000) : 1;
localparam integer PW     = (US_DIV > 1) ? $clog2(US_DIV) : 1;
localparam [PW-1:0] PMAX  = PW'(US_DIV - 1);

reg [PW-1:0] us_presc;
wire         us_tick = (us_presc == PMAX);

reg [31:0] ctrl;
reg        nmi;
reg  [7:0] vir;
reg [31:0] hcfg, vcfg;

reg [31:0] adb_intstatus, adb_intmask;
reg  [7:0] adb_status;
reg  [4:0] adb_busy_us;

wire        is_adb  = (addr[15:8] == 8'h80);
wire  [7:0] adb_off = {addr[7:2], 2'b00};
wire        is_adb_ram = is_adb && (adb_off == 8'h18 || adb_off == 8'h30 || adb_off == 8'h38 ||
                                    adb_off == 8'h80 || adb_off == 8'h88);
wire  [2:0] adb_idx    = (adb_off == 8'h18) ? 3'd0 :
                         (adb_off == 8'h30) ? 3'd1 :
                         (adb_off == 8'h38) ? 3'd2 :
                         (adb_off == 8'h80) ? 3'd3 : 3'd4;
wire [31:0] adb_wval   = (adb_off == 8'h38) ? {25'd0, wdata[6:0]} : wdata;
wire        adb_ram_we = !reset && stb && is_adb_ram && we && (be == 4'hF);

(* ramstyle = "M10K, no_rw_check" *) reg [31:0] adb_ram [0:7];
reg [31:0] adb_ram_q;
reg  [4:0] adb_ram_v;
reg        adb_rd_pend, adb_rd_val;
integer    ai;
initial for (ai = 0; ai < 8; ai = ai + 1) adb_ram[ai] = 32'd0;

always @(posedge clk) begin
	if (adb_ram_we) adb_ram[adb_idx] <= adb_wval;
	adb_ram_q <= adb_ram[adb_idx];
end

assign hreg         = hcfg;
assign vreg         = vcfg;
assign video_enable = vir[2];
assign int_video    = vir[0] | |(adb_intstatus & adb_intmask);
assign int_nmi      = nmi;
assign control      = ctrl;

function [31:0] merge;
	input [31:0] old, d;
	input  [3:0] b;
	begin
		merge = {b[3] ? d[31:24] : old[31:24], b[2] ? d[23:16] : old[23:16],
		         b[1] ? d[15:8]  : old[15:8],  b[0] ? d[7:0]   : old[7:0]};
	end
endfunction

always @(posedge clk) begin
	ack  <= 1'b0;
	berr <= 1'b0;
	if (reset) begin
		us_presc      <= {PW{1'b0}};
		ctrl          <= CTRL_RST;
		nmi           <= 1'b0;
		vir           <= 8'd0;
		hcfg          <= H_RESET;
		vcfg          <= V_RESET;
		adb_intstatus <= 32'd0;
		adb_intmask   <= 32'd0;
		adb_status    <= 8'd0;
		adb_busy_us   <= 5'd0;
		adb_ram_v     <= 5'd0;
		adb_rd_pend   <= 1'b0;
		adb_rd_val    <= 1'b0;
		rdata         <= 32'd0;
	end
	else begin
		us_presc <= us_tick ? {PW{1'b0}} : us_presc + 1'd1;

		if (vbl_pulse && vir[1]) vir[0] <= 1'b1;

		if (us_tick && adb_busy_us != 5'd0) begin
			adb_busy_us <= adb_busy_us - 5'd1;
			if (adb_busy_us == 5'd1) begin
				if (adb_status[4]) begin
					adb_status[4] <= 1'b0;
					adb_intstatus <= adb_intstatus | 32'h0000_0008;
				end
				else if (adb_status[5]) begin
					adb_status[5] <= 1'b0;
					adb_status[2] <= 1'b1;
					adb_intstatus <= adb_intstatus | 32'h0000_0004;
				end
			end
		end

		if (adb_rd_pend) begin
			adb_rd_pend <= 1'b0;
			ack         <= 1'b1;
			rdata       <= adb_rd_val ? adb_ram_q : 32'd0;
		end

		if (stb) begin
			ack   <= 1'b1;
			rdata <= 32'd0;
			if (!is_adb) begin
				case ({addr[15:2], 2'b00})
				16'h0000: rdata <= SCR1_TC;
				16'h0010: begin
					rdata <= ctrl;
					if (we) ctrl <= merge(ctrl, wdata, be) & ~32'h0000_0400;
				end
				16'h0020: begin
					rdata <= {31'd0, nmi};
					if (we && be[0]) nmi <= wdata[0];
				end
				16'h0080: begin
					rdata <= {vir, 24'd0};
					if (we && be[3]) begin
						vir[7:1] <= wdata[31:25];
						if (wdata[24]) vir[0] <= 1'b0;
					end
				end
				16'h0088: begin
					rdata <= hcfg;
					if (we) hcfg <= merge(hcfg, wdata, be);
				end
				16'h008C: begin
					rdata <= vcfg;
					if (we) vcfg <= merge(vcfg, wdata, be);
				end
				default: ;
				endcase
			end
			else if (we && be != 4'hF) begin
				berr <= 1'b1;
			end
			else if (is_adb_ram) begin
				if (we) begin
					adb_ram_v[adb_idx] <= 1'b1;
				end else begin
					ack         <= 1'b0;
					adb_rd_pend <= 1'b1;
					adb_rd_val  <= adb_ram_v[adb_idx];
				end
			end
			else begin
				case (adb_off)
				8'h00: begin
					rdata <= adb_intstatus;
					if (we) adb_intstatus <= adb_intstatus & ~wdata;
				end
				8'h08: begin
					rdata <= adb_intmask;
					if (we) adb_intmask <= wdata;
				end
				8'h10: begin
					if (we) adb_intstatus <= adb_intstatus | wdata;
					else    berr <= 1'b1;
				end
				8'h20: begin
					if (!we) begin
						berr <= 1'b1;
					end else begin
						if (wdata[3]) begin
							adb_status    <= (adb_status & ~(8'h40 | 8'h20)) | 8'h10;
							adb_busy_us   <= 5'd16;
						end
						if (wdata[2]) begin
							if ((adb_status & 8'h70) != 8'd0 || wdata[3]) begin
								adb_intstatus <= adb_intstatus | 32'h0000_0001;
							end else begin
								adb_status  <= (adb_status & ~8'h0E) | 8'h20;
								adb_busy_us <= 5'd16;
							end
						end
						if (wdata[1]) begin
							if (adb_status[6]) begin
								adb_status[6] <= 1'b0;
								adb_intstatus <= adb_intstatus | 32'h0000_0002;
							end
						end
						if (wdata[0]) begin
							if (((adb_status & 8'h30) != 8'd0 || wdata[3] || wdata[2]) && !adb_status[6])
								adb_intstatus <= adb_intstatus | 32'h0000_0001;
						end
					end
				end
				8'h28: rdata <= {24'd0, adb_status};
				default: berr <= 1'b1;
				endcase
			end
		end
	end
end

endmodule
