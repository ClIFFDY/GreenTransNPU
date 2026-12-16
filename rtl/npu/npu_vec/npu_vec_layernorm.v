`timescale 1ns / 1ps

module npu_vec_layernorm(
    input clk, rst,
    // ==================== slice read ports from top ====================
    output reg [3:0] mem_slice,
    input [63:0] q_slice,
    input [127:0] h_res_slice,
    input [127:0] gamma_slice,
    input [127:0] beta_slice,
    input [3:0] a_in,
    input [3:0] b_in,
    // ==================== control inputs from ctrl ====================
    input calc_start,
    input res_en,
    input a_en,
    input b_en,
    // ==================== output write ports to top ====================
    output reg h_out_we,
    output reg [3:0] h_out_idx,
    output reg [127:0] h_out_data,
    output reg q_out_we,
    output reg [3:0] q_out_idx,
    output reg [63:0] q_out_data,
    // ==================== status ====================
    output reg calc_done
    );

    // Row length D = 128 = 16 slices x 8 lanes.
    // Values are signed 16-bit Q10; a_in = 10 + e_in, b_in = 10 + e_out.
    localparam PH_IDLE  = 3'd0;
    localparam PH_PREP  = 3'd1;
    localparam PH_VAR   = 3'd2;
    localparam PH_RSQRT = 3'd3;
    localparam PH_NORM  = 3'd4;

    localparam signed [39:0] EPS_Q20 = 40'sd16;

    reg [2:0] phase;
    reg [4:0] cnt;

    // Internal x buffer, element-indexed: index = slice*8 + lane.
    reg signed [15:0] x_buf [0:127];

    // Row-level scalar results.
    reg signed [23:0] sum_x;
    reg signed [15:0] mean_q10;
    reg signed [39:0] sum_sq;
    reg signed [39:0] q_var;
    reg signed [15:0] q_inv;

    // PREP pipeline registers.
    reg signed [7:0]  p0_q [0:7];
    reg signed [15:0] p0_h [0:7];
    reg [3:0] p0_idx;
    reg p0_valid;
    reg signed [15:0] p1_x [0:7];
    reg p1_valid;

    // VAR pipeline registers.
    reg signed [35:0] v1_sq [0:7];
    reg v1_valid;

    // RSQRT sequencer registers.
    reg [3:0] rs_step;
    reg [16:0] rs_nq;
    reg [4:0] rs_qshift;
    reg [15:0] rs_r;
    reg [15:0] rs_r2;
    reg [15:0] rs_term;

    // NORM pipeline registers.
    reg signed [15:0] n0_x [0:7];
    reg signed [15:0] n0_g [0:7];
    reg signed [15:0] n0_b [0:7];
    reg [3:0] n0_idx;
    reg n0_valid;
    reg signed [31:0] n1_z [0:7];
    reg signed [15:0] n1_g [0:7];
    reg signed [15:0] n1_b [0:7];
    reg [3:0] n1_idx;
    reg n1_valid;
    reg norm_last_q;

    // Arithmetic temporaries.
    reg signed [16:0] q_scaled_t;
    reg signed [16:0] x_t;
    reg signed [15:0] x_lane_t [0:7];
    reg signed [19:0] sum_slice_t;
    reg signed [39:0] sum_sq_slice_t;
    reg signed [17:0] d_t;
    reg signed [47:0] mul_t;
    reg signed [31:0] z_t;
    reg signed [31:0] y_t;
    reg signed [31:0] qr_t;
    reg signed [15:0] x_cur;
    reg signed [15:0] h_lane_t [0:7];
    reg signed [7:0] q_lane_t [0:7];
    reg [5:0] tmp_msb;
    reg [5:0] tmp_e2;
    reg [4:0] tmp_q;
    reg [16:0] tmp_nq;
    reg [39:0] tmp_prod;
    reg [39:0] inv_wide_t;
    integer l;
    integer k;

    always @(*) begin
        mem_slice = cnt[3:0];
    end

    // LUT for initial 1/sqrt(n), n in [1,4), Q14 r in [0.5,1].
    function [15:0] rsqrt_lut_init;
        input [4:0] idx;
        begin
            case(idx)
                5'd8: rsqrt_lut_init = 16'd15895;
                5'd9: rsqrt_lut_init = 16'd15035;
                5'd10: rsqrt_lut_init = 16'd14301;
                5'd11: rsqrt_lut_init = 16'd13665;
                5'd12: rsqrt_lut_init = 16'd13107;
                5'd13: rsqrt_lut_init = 16'd12612;
                5'd14: rsqrt_lut_init = 16'd12170;
                5'd15: rsqrt_lut_init = 16'd11771;
                5'd16: rsqrt_lut_init = 16'd11408;
                5'd17: rsqrt_lut_init = 16'd11078;
                5'd18: rsqrt_lut_init = 16'd10774;
                5'd19: rsqrt_lut_init = 16'd10494;
                5'd20: rsqrt_lut_init = 16'd10235;
                5'd21: rsqrt_lut_init = 16'd9994;
                5'd22: rsqrt_lut_init = 16'd9770;
                5'd23: rsqrt_lut_init = 16'd9559;
                5'd24: rsqrt_lut_init = 16'd9362;
                5'd25: rsqrt_lut_init = 16'd9177;
                5'd26: rsqrt_lut_init = 16'd9002;
                5'd27: rsqrt_lut_init = 16'd8837;
                5'd28: rsqrt_lut_init = 16'd8680;
                5'd29: rsqrt_lut_init = 16'd8532;
                5'd30: rsqrt_lut_init = 16'd8391;
                5'd31: rsqrt_lut_init = 16'd8257;
                default: rsqrt_lut_init = 16'd15895;
            endcase
        end
    endfunction

    always @(posedge clk) begin
        if(rst) begin
            phase <= PH_IDLE;
            cnt <= 5'd0;
            sum_x <= 24'sd0;
            mean_q10 <= 16'sd0;
            sum_sq <= 40'sd0;
            q_var <= 40'sd0;
            q_inv <= 16'sd0;
            p0_idx <= 4'd0;
            p0_valid <= 1'b0;
            p1_valid <= 1'b0;
            v1_valid <= 1'b0;
            rs_step <= 4'd0;
            rs_nq <= 17'd0;
            rs_qshift <= 5'd0;
            rs_r <= 16'd0;
            rs_r2 <= 16'd0;
            rs_term <= 16'd0;
            n0_idx <= 4'd0;
            n0_valid <= 1'b0;
            n1_idx <= 4'd0;
            n1_valid <= 1'b0;
            norm_last_q <= 1'b0;
            h_out_we <= 1'b0;
            h_out_idx <= 4'd0;
            h_out_data <= 128'd0;
            q_out_we <= 1'b0;
            q_out_idx <= 4'd0;
            q_out_data <= 64'd0;
            calc_done <= 1'b0;
        end
        else begin
            // Pulse defaults.
            h_out_we <= 1'b0;
            q_out_we <= 1'b0;
            calc_done <= 1'b0;

            case(phase)
                PH_IDLE: begin
                    p0_valid <= 1'b0;
                    p1_valid <= 1'b0;
                    v1_valid <= 1'b0;
                    n0_valid <= 1'b0;
                    n1_valid <= 1'b0;
                    norm_last_q <= 1'b0;
                    if(calc_start) begin
                        phase <= PH_PREP;
                        cnt <= 5'd0;
                        sum_x <= 24'sd0;
                        sum_sq <= 40'sd0;
                        mean_q10 <= 16'sd0;
                        q_var <= 40'sd0;
                        q_inv <= 16'sd0;
                        p0_valid <= 1'b0;
                        p1_valid <= 1'b0;
                    end
                end

                PH_PREP: begin
                    // Stage 0: capture one input slice from top.
                    if(cnt < 5'd16) begin
                        for(l = 0; l < 8; l = l + 1) begin
                            p0_q[l] <= q_slice[8*l +: 8];
                            p0_h[l] <= h_res_slice[16*l +: 16];
                        end
                        p0_idx <= cnt[3:0];
                        p0_valid <= 1'b1;
                        cnt <= cnt + 5'd1;
                    end
                    else begin
                        p0_valid <= 1'b0;
                    end

                    // Stage 1: dequant + optional residual -> x_buf.
                    if(p0_valid) begin
                        for(l = 0; l < 8; l = l + 1) begin
                            q_scaled_t = $signed({{9{p0_q[l][7]}}, p0_q[l]});
                            if(a_en) begin
                                q_scaled_t = q_scaled_t <<< a_in;
                            end
                            if(res_en) begin
                                x_t = q_scaled_t + $signed({{1{p0_h[l][15]}}, p0_h[l]});
                            end
                            else begin
                                x_t = q_scaled_t;
                            end
                            if(x_t > 17'sd32767) begin
                                x_lane_t[l] = 16'sd32767;
                            end
                            else if(x_t < -17'sd32768) begin
                                x_lane_t[l] = 16'sd32767 - 16'sd65535;
                            end
                            else begin
                                x_lane_t[l] = x_t[15:0];
                            end
                            x_buf[8*p0_idx + l] <= x_lane_t[l];
                            p1_x[l] <= x_lane_t[l];
                        end
                        p1_valid <= 1'b1;
                    end
                    else begin
                        p1_valid <= 1'b0;
                    end

                    // Stage 2: accumulate slice sum into row sum_x.
                    if(p1_valid) begin
                        sum_slice_t = 20'sd0;
                        for(l = 0; l < 8; l = l + 1) begin
                            sum_slice_t = sum_slice_t + $signed({{4{p1_x[l][15]}}, p1_x[l]});
                        end
                        sum_x <= sum_x + sum_slice_t;
                    end

                    // Drain complete -> mean.
                    if((cnt == 5'd16) && (!p0_valid) && (!p1_valid)) begin
                        mean_q10 <= (sum_x + 24'sd64) >>> 7;
                        phase <= PH_VAR;
                        cnt <= 5'd0;
                        sum_sq <= 40'sd0;
                        v1_valid <= 1'b0;
                    end
                end

                PH_VAR: begin
                    // Stage 1: read x_buf slice, compute (x-mean)^2 per lane.
                    if(cnt < 5'd16) begin
                        for(l = 0; l < 8; l = l + 1) begin
                            x_cur = x_buf[8*cnt[3:0] + l];
                            d_t = $signed({{2{x_cur[15]}}, x_cur})
                                - $signed({{2{mean_q10[15]}}, mean_q10});
                            mul_t = $signed({{30{d_t[17]}}, d_t}) * $signed({{30{d_t[17]}}, d_t});
                            v1_sq[l] <= mul_t[35:0];
                        end
                        v1_valid <= 1'b1;
                        cnt <= cnt + 5'd1;
                    end
                    else begin
                        v1_valid <= 1'b0;
                    end

                    // Stage 2: accumulate sum of squares.
                    if(v1_valid) begin
                        sum_sq_slice_t = 40'sd0;
                        for(l = 0; l < 8; l = l + 1) begin
                            sum_sq_slice_t = sum_sq_slice_t + $signed({{4{v1_sq[l][35]}}, v1_sq[l]});
                        end
                        sum_sq <= sum_sq + sum_sq_slice_t;
                    end

                    // Drain complete -> variance.
                    if((cnt == 5'd16) && (!v1_valid)) begin
                        q_var <= ((sum_sq + 40'sd64) >>> 7) + EPS_Q20;
                        phase <= PH_RSQRT;
                        rs_step <= 4'd0;
                    end
                end

                PH_RSQRT: begin
                    // Multi-cycle scalar 1/sqrt(var), one multiply per step.
                    case(rs_step)
                        4'd0: begin
                            tmp_msb = 6'd0;
                            for(k = 0; k < 40; k = k + 1) begin
                                if(q_var[k]) begin
                                    tmp_msb = k;
                                end
                            end
                            tmp_q = tmp_msb[5:1];
                            tmp_e2 = {tmp_q, 1'b0};
                            if(tmp_e2 >= 6'd14) begin
                                tmp_nq = q_var >> (tmp_e2 - 6'd14);
                            end
                            else begin
                                tmp_nq = q_var << (6'd14 - tmp_e2);
                            end
                            rs_nq <= tmp_nq;
                            rs_qshift <= tmp_q;
                            rs_step <= 4'd1;
                        end
                        4'd1: begin
                            rs_r <= rsqrt_lut_init(rs_nq[15:11]);
                            rs_step <= 4'd2;
                        end
                        4'd2, 4'd5: begin
                            tmp_prod = {24'd0, rs_r} * {24'd0, rs_r};
                            rs_r2 <= tmp_prod[29:14];
                            rs_step <= rs_step + 4'd1;
                        end
                        4'd3, 4'd6: begin
                            tmp_prod = {23'd0, rs_nq} * {24'd0, rs_r2};
                            rs_term <= 16'd49152 - tmp_prod[29:14];
                            rs_step <= rs_step + 4'd1;
                        end
                        4'd4, 4'd7: begin
                            tmp_prod = {24'd0, rs_r} * {24'd0, rs_term};
                            rs_r <= tmp_prod[30:15];
                            rs_step <= rs_step + 4'd1;
                        end
                        default: begin
                            if(rs_qshift < 5'd6) begin
                                inv_wide_t = {24'd0, rs_r} << (5'd6 - rs_qshift);
                            end
                            else if(rs_qshift == 5'd6) begin
                                inv_wide_t = {24'd0, rs_r};
                            end
                            else begin
                                inv_wide_t = ({24'd0, rs_r} + (40'd1 << (rs_qshift - 5'd7))) >> (rs_qshift - 5'd6);
                            end
                            if(inv_wide_t > 40'd32767) begin
                                q_inv <= 16'sd32767;
                            end
                            else begin
                                q_inv <= inv_wide_t[15:0];
                            end
                            phase <= PH_NORM;
                            cnt <= 5'd0;
                            n0_valid <= 1'b0;
                            n1_valid <= 1'b0;
                            norm_last_q <= 1'b0;
                            rs_step <= 4'd0;
                        end
                    endcase
                end

                PH_NORM: begin
                    // Stage 0: read x/gamma/beta slices into lane arrays.
                    if(cnt < 5'd16) begin
                        for(l = 0; l < 8; l = l + 1) begin
                            n0_x[l] <= x_buf[8*cnt[3:0] + l];
                            n0_g[l] <= gamma_slice[16*l +: 16];
                            n0_b[l] <= beta_slice[16*l +: 16];
                        end
                        n0_idx <= cnt[3:0];
                        n0_valid <= 1'b1;
                        cnt <= cnt + 5'd1;
                    end
                    else begin
                        n0_valid <= 1'b0;
                    end

                    // Stage 1: d and z = d * inv >>> 10.
                    if(n0_valid) begin
                        for(l = 0; l < 8; l = l + 1) begin
                            d_t = $signed({{2{n0_x[l][15]}}, n0_x[l]})
                                - $signed({{2{mean_q10[15]}}, mean_q10});
                            mul_t = $signed({{30{d_t[17]}}, d_t}) * $signed({{32{q_inv[15]}}, q_inv});
                            z_t = (mul_t[47:0] + 48'sd512) >>> 10;
                            n1_z[l] <= z_t;
                            n1_g[l] <= n0_g[l];
                            n1_b[l] <= n0_b[l];
                        end
                        n1_idx <= n0_idx;
                        n1_valid <= 1'b1;
                    end
                    else begin
                        n1_valid <= 1'b0;
                    end

                    // Stage 2: y = z*gamma >>> 10 + beta, h_out/q_out pulses.
                    if(n1_valid) begin
                        for(l = 0; l < 8; l = l + 1) begin
                            z_t = n1_z[l];
                            mul_t = $signed({{16{z_t[31]}}, z_t})
                                  * $signed({{32{n1_g[l][15]}}, n1_g[l]});
                            y_t = ((mul_t[47:0] + 48'sd512) >>> 10)
                                + $signed({{32{n1_b[l][15]}}, n1_b[l]});

                            if(y_t > 32'sd32767) begin
                                h_lane_t[l] = 16'sd32767;
                            end
                            else if(y_t < -32'sd32768) begin
                                h_lane_t[l] = 16'sd32767 - 16'sd65535;
                            end
                            else begin
                                h_lane_t[l] = y_t[15:0];
                            end

                            if(b_en && (b_in != 4'd0)) begin
                                qr_t = (y_t + (32'sd1 << (b_in - 4'd1))) >>> b_in;
                            end
                            else begin
                                qr_t = y_t;
                            end
                            if(qr_t > 32'sd127) begin
                                q_lane_t[l] = 8'sd127;
                            end
                            else if(qr_t < -32'sd127) begin
                                q_lane_t[l] = -8'sd127;
                            end
                            else begin
                                q_lane_t[l] = qr_t[7:0];
                            end
                        end
                        h_out_we <= 1'b1;
                        h_out_idx <= n1_idx;
                        h_out_data <= {h_lane_t[7], h_lane_t[6], h_lane_t[5], h_lane_t[4],
                                       h_lane_t[3], h_lane_t[2], h_lane_t[1], h_lane_t[0]};
                        q_out_we <= 1'b1;
                        q_out_idx <= n1_idx;
                        q_out_data <= {q_lane_t[7], q_lane_t[6], q_lane_t[5], q_lane_t[4],
                                       q_lane_t[3], q_lane_t[2], q_lane_t[1], q_lane_t[0]};
                        if(n1_idx == 4'd15) begin
                            norm_last_q <= 1'b1;
                        end
                    end

                    // Last slice has been sampled by top; report done.
                    if(norm_last_q) begin
                        calc_done <= 1'b1;
                        phase <= PH_IDLE;
                        norm_last_q <= 1'b0;
                    end
                end

                default: begin
                    phase <= PH_IDLE;
                end
            endcase
        end
    end
endmodule
