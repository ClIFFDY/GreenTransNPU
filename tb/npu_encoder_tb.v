`timescale 1ns / 1ps

// One Transformer encoder layer on the NPU:
// S=4, D=8, heads=2, head_dim=4, FFN=32
// GEMMs run on the NPU; bias/LN/softmax/GELU/residual/quant run on the host (tb).
module npu_encoder_tb;
    reg clk = 0;
    reg rst = 1;

    reg [31:0] awaddr = 32'd0;
    reg [2:0] awprot = 3'd0;
    reg awvalid = 1'd0;
    wire awready;
    reg [31:0] wdata = 32'd0;
    reg [3:0] wstrb = 4'd0;
    reg wvalid = 1'd0;
    wire wready;
    wire [1:0] bresp;
    wire bvalid;
    reg bready = 1'd0;
    reg [31:0] araddr = 32'd0;
    reg [2:0] arprot = 3'd0;
    reg arvalid = 1'd0;
    wire arready;
    wire [31:0] rdata;
    wire [1:0] rresp;
    wire rvalid;
    reg rready = 1'd0;

    npu_top dut(
        .clk(clk), .rst(rst),
        .awaddr(awaddr), .awprot(awprot), .awvalid(awvalid), .awready(awready),
        .wdata(wdata), .wstrb(wstrb), .wvalid(wvalid), .wready(wready),
        .bresp(bresp), .bvalid(bvalid), .bready(bready),
        .araddr(araddr), .arprot(arprot), .arvalid(arvalid), .arready(arready),
        .rdata(rdata), .rresp(rresp), .rvalid(rvalid), .rready(rready)
        );

    always #5 clk = ~clk;

    // ---------------- model data ----------------
    reg signed [7:0] X   [0:3][0:7];
    reg signed [7:0] Q   [0:3][0:7];
    reg signed [7:0] K   [0:3][0:7];
    reg signed [7:0] V   [0:3][0:7];
    reg signed [7:0] Pq  [0:3][0:3];
    reg signed [7:0] Ocat[0:3][0:7];
    reg signed [7:0] Res [0:3][0:7];
    reg signed [7:0] Y   [0:3][0:7];
    reg signed [7:0] H   [0:3][0:31];
    reg signed [7:0] Y2  [0:3][0:7];

    reg signed [7:0] Wq [0:7][0:7];
    reg signed [7:0] Wk [0:7][0:7];
    reg signed [7:0] Wv [0:7][0:7];
    reg signed [7:0] Wo [0:7][0:7];
    reg signed [7:0] W1 [0:7][0:31];
    reg signed [7:0] W2 [0:31][0:7];

    // GEMM feed matrices and results
    reg signed [7:0] Ag [0:3][0:63];
    reg signed [7:0] Bg [0:63][0:63];
    integer C [0:3][0:63];

    reg [511:0] c_val;
    reg [31:0] rd_val;
    reg [31:0] stat;
    integer i, j, k, n, h;
    integer errors = 0;
    integer gemm_starts = 0;
    integer aw_hs, w_hs, ar_hs, timeout;
    integer exp_sum;
    real mx, sm, mean, vr, val, xr, gr;

    function [7:0] clamp8;
        input integer v;
        begin
            if(v > 127) clamp8 = 8'd127;
            else if(v < -128) clamp8 = 8'd128;
            else clamp8 = v[7:0];
        end
    endfunction

    function integer div_round;
        input integer v;
        input integer d;
        begin
            if(v >= 0) div_round = (v + d/2) / d;
            else div_round = (v - d/2) / d;
        end
    endfunction

    function integer round_re;
        input real x;
        begin
            if(x >= 0.0) round_re = $rtoi(x + 0.5);
            else round_re = $rtoi(x - 0.5);
        end
    endfunction

    task axi_write(input [31:0] addr, input [31:0] data);
        begin
            @(negedge clk);
            awaddr = addr;
            awprot = 3'd0;
            awvalid = 1'd1;
            wdata = data;
            wstrb = 4'b1111;
            wvalid = 1'd1;
            bready = 1'd0;
            aw_hs = 0;
            w_hs = 0;
            while (!(aw_hs && w_hs)) begin
                @(posedge clk);
                if (awvalid && awready) aw_hs = 1;
                if (wvalid && wready) w_hs = 1;
                @(negedge clk);
                if (aw_hs) awvalid = 1'd0;
                if (w_hs) wvalid = 1'd0;
            end
            timeout = 0;
            while (!bvalid && timeout < 50) begin
                @(negedge clk);
                timeout = timeout + 1;
            end
            if (!bvalid) begin
                $display("[%0t] ERROR: write addr=%0d BVALID timeout", $time, addr);
                errors = errors + 1;
            end
            bready = 1'd1;
            @(posedge clk);
            @(negedge clk);
            bready = 1'd0;
        end
    endtask

    task axi_read(input [31:0] addr, output [31:0] data);
        begin
            @(negedge clk);
            araddr = addr;
            arprot = 3'd0;
            arvalid = 1'd1;
            rready = 1'd0;
            ar_hs = 0;
            while (!ar_hs) begin
                @(posedge clk);
                if (arvalid && arready) ar_hs = 1;
                @(negedge clk);
                if (ar_hs) arvalid = 1'd0;
            end
            timeout = 0;
            while (!rvalid && timeout < 50) begin
                @(negedge clk);
                timeout = timeout + 1;
            end
            if (!rvalid) begin
                $display("[%0t] ERROR: read addr=%0d RVALID timeout", $time, addr);
                errors = errors + 1;
            end
            data = rdata;
            rready = 1'd1;
            @(posedge clk);
            @(negedge clk);
            rready = 1'd0;
        end
    endtask

    // Hardware tiled GEMM: C[0:3][0:ndim-1] = Ag[0:3][0:kdim-1] * Bg[0:kdim-1][0:ndim-1]
    // Checks every output against a golden integer loop.
    task hw_gemm;
        input integer ndim;
        input integer kdim;
        integer nt, kk, ii, jj;
        begin
            for (nt = 0; nt < ndim/4; nt = nt + 1) begin
                gemm_starts = gemm_starts + 1;
                for (kk = 0; kk < kdim; kk = kk + 1)
                    axi_write(32'd256 + kk*4, {Ag[3][kk], Ag[2][kk], Ag[1][kk], Ag[0][kk]});
                for (kk = 0; kk < kdim; kk = kk + 1)
                    axi_write(32'd512 + kk*4,
                              {Bg[kk][nt*4+3], Bg[kk][nt*4+2], Bg[kk][nt*4+1], Bg[kk][nt*4+0]});
                axi_write(32'd0, ((kdim/8) << 1) | 1);
                stat = 32'd0;
                timeout = 0;
                while (!stat[0] && timeout < 300) begin
                    axi_read(32'd4, stat);
                    timeout = timeout + 1;
                end
                if (!stat[0]) begin
                    $display("[%0t] ERROR: STATUS done timeout", $time);
                    errors = errors + 1;
                end
                for (n = 0; n < 16; n = n + 1) begin
                    axi_read(32'd768 + n*4, rd_val);
                    c_val[n*32 +: 32] = rd_val;
                end
                for (ii = 0; ii < 4; ii = ii + 1)
                    for (jj = 0; jj < 4; jj = jj + 1) begin
                        exp_sum = 0;
                        for (kk = 0; kk < kdim; kk = kk + 1)
                            exp_sum = exp_sum + Ag[ii][kk] * Bg[kk][nt*4+jj];
                        if (c_val[(ii*4+jj)*32 +: 32] !== exp_sum) begin
                            $display("[%0t] ERROR: GEMM tile nt=%0d C[%0d][%0d]=%0d exp=%0d",
                                     $time, nt, ii, nt*4+jj,
                                     c_val[(ii*4+jj)*32 +: 32], exp_sum);
                            errors = errors + 1;
                        end
                        C[ii][nt*4+jj] = c_val[(ii*4+jj)*32 +: 32];
                    end
            end
        end
    endtask

    task layernorm;
        input integer dummy;
        begin
            for (i = 0; i < 4; i = i + 1) begin
                mean = 0.0;
                for (n = 0; n < 8; n = n + 1)
                    mean = mean + Res[i][n];
                mean = mean / 8.0;
                vr = 0.0;
                for (n = 0; n < 8; n = n + 1)
                    vr = vr + (Res[i][n] - mean) * (Res[i][n] - mean);
                vr = vr / 8.0;
                for (n = 0; n < 8; n = n + 1) begin
                    val = (Res[i][n] - mean) / $sqrt(vr + 0.001);
                    Y[i][n] = clamp8(round_re(val));
                end
            end
        end
    endtask

    initial begin
        repeat (3) @(posedge clk);
        @(negedge clk);
        rst = 1'd0;

        // weights
        for (k = 0; k < 8; k = k + 1)
            for (n = 0; n < 8; n = n + 1) begin
                Wq[k][n] = ((k*3 + n*5) % 3) - 1;
                Wk[k][n] = ((k*5 + n*7) % 3) - 1;
                Wv[k][n] = ((k*7 + n*3) % 3) - 1;
                Wo[k][n] = ((k*2 + n*5) % 3) - 1;
            end
        for (k = 0; k < 8; k = k + 1)
            for (n = 0; n < 32; n = n + 1)
                W1[k][n] = ((k*7 + n*11) % 3) - 1;
        for (k = 0; k < 32; k = k + 1)
            for (n = 0; n < 8; n = n + 1)
                W2[k][n] = ((k*3 + n*5) % 3) - 1;

        // input tokens X[4][8]
        for (i = 0; i < 4; i = i + 1)
            for (n = 0; n < 8; n = n + 1)
                X[i][n] = ((i*5 + n*3) % 5) - 2;
        // small non-zero pattern to avoid degenerate softmax
        X[0][0] = 8'sd3;
        X[1][3] = -8'sd2;

        // ---------- Q = X Wq ----------
        for (i = 0; i < 4; i = i + 1)
            for (k = 0; k < 8; k = k + 1)
                Ag[i][k] = X[i][k];
        for (k = 0; k < 8; k = k + 1)
            for (n = 0; n < 8; n = n + 1)
                Bg[k][n] = Wq[k][n];
        hw_gemm(8, 8);
        for (i = 0; i < 4; i = i + 1)
            for (n = 0; n < 8; n = n + 1)
                Q[i][n] = clamp8(C[i][n]);

        // ---------- K = X Wk ----------
        for (i = 0; i < 4; i = i + 1)
            for (k = 0; k < 8; k = k + 1)
                Ag[i][k] = X[i][k];
        for (k = 0; k < 8; k = k + 1)
            for (n = 0; n < 8; n = n + 1)
                Bg[k][n] = Wk[k][n];
        hw_gemm(8, 8);
        for (i = 0; i < 4; i = i + 1)
            for (n = 0; n < 8; n = n + 1)
                K[i][n] = clamp8(C[i][n]);

        // ---------- V = X Wv ----------
        for (i = 0; i < 4; i = i + 1)
            for (k = 0; k < 8; k = k + 1)
                Ag[i][k] = X[i][k];
        for (k = 0; k < 8; k = k + 1)
            for (n = 0; n < 8; n = n + 1)
                Bg[k][n] = Wv[k][n];
        hw_gemm(8, 8);
        for (i = 0; i < 4; i = i + 1)
            for (n = 0; n < 8; n = n + 1)
                V[i][n] = clamp8(C[i][n]);

        // ---------- multi-head attention (2 heads, d_k=4) ----------
        for (h = 0; h < 2; h = h + 1) begin
            // scores = Q_h * K_h^T, padded to K=8
            for (i = 0; i < 4; i = i + 1)
                for (k = 0; k < 8; k = k + 1)
                    Ag[i][k] = (k < 4) ? Q[i][h*4+k] : 8'd0;
            for (k = 0; k < 8; k = k + 1)
                for (j = 0; j < 4; j = j + 1)
                    Bg[k][j] = (k < 4) ? K[j][h*4+k] : 8'd0;
            for (k = 0; k < 8; k = k + 1)
                for (j = 4; j < 64; j = j + 1)
                    Bg[k][j] = 8'd0;
            hw_gemm(4, 8);

            // softmax rows -> Pq (scale 64)
            for (i = 0; i < 4; i = i + 1) begin
                mx = C[i][0];
                for (j = 1; j < 4; j = j + 1)
                    if (C[i][j] > mx) mx = C[i][j];
                sm = 0.0;
                for (j = 0; j < 4; j = j + 1)
                    sm = sm + $exp((C[i][j] - mx) / 16.0);
                for (j = 0; j < 4; j = j + 1)
                    Pq[i][j] = clamp8(round_re(64.0 * $exp((C[i][j] - mx) / 16.0) / sm));
            end

            // O_h = P * V_h
            for (i = 0; i < 4; i = i + 1)
                for (k = 0; k < 8; k = k + 1)
                    Ag[i][k] = (k < 4) ? Pq[i][k] : 8'd0;
            for (k = 0; k < 8; k = k + 1)
                for (j = 0; j < 4; j = j + 1)
                    Bg[k][j] = (k < 4) ? V[k][h*4+j] : 8'd0;
            for (k = 0; k < 8; k = k + 1)
                for (j = 4; j < 64; j = j + 1)
                    Bg[k][j] = 8'd0;
            hw_gemm(4, 8);
            for (i = 0; i < 4; i = i + 1)
                for (j = 0; j < 4; j = j + 1)
                    Ocat[i][h*4+j] = clamp8(div_round(C[i][j], 64));
        end

        // ---------- output projection + residual ----------
        for (i = 0; i < 4; i = i + 1)
            for (k = 0; k < 8; k = k + 1)
                Ag[i][k] = Ocat[i][k];
        for (k = 0; k < 8; k = k + 1)
            for (n = 0; n < 8; n = n + 1)
                Bg[k][n] = Wo[k][n];
        hw_gemm(8, 8);
        for (i = 0; i < 4; i = i + 1)
            for (n = 0; n < 8; n = n + 1)
                Res[i][n] = clamp8(C[i][n] + X[i][n]);

        // ---------- LayerNorm 1 ----------
        layernorm(0);

        // ---------- FFN W1: [4,8] x [8,32] ----------
        for (i = 0; i < 4; i = i + 1)
            for (k = 0; k < 8; k = k + 1)
                Ag[i][k] = Y[i][k];
        for (k = 0; k < 8; k = k + 1)
            for (n = 0; n < 32; n = n + 1)
                Bg[k][n] = W1[k][n];
        hw_gemm(32, 8);
        // GELU + quantize
        for (i = 0; i < 4; i = i + 1)
            for (n = 0; n < 32; n = n + 1) begin
                xr = C[i][n];
                gr = xr / (1.0 + $exp(-1.702 * xr));
                H[i][n] = clamp8(round_re(gr));
            end

        // ---------- FFN W2: [4,32] x [32,8] ----------
        for (i = 0; i < 4; i = i + 1)
            for (k = 0; k < 32; k = k + 1)
                Ag[i][k] = H[i][k];
        for (k = 0; k < 32; k = k + 1)
            for (n = 0; n < 8; n = n + 1)
                Bg[k][n] = W2[k][n];
        hw_gemm(8, 32);
        for (i = 0; i < 4; i = i + 1)
            for (n = 0; n < 8; n = n + 1)
                Res[i][n] = clamp8(Y[i][n] + clamp8(div_round(C[i][n], 8)));

        // ---------- LayerNorm 2 ----------
        layernorm(0);
        for (i = 0; i < 4; i = i + 1)
            for (n = 0; n < 8; n = n + 1)
                Y2[i][n] = Y[i][n];

        $display("=== encoder layer output Y2[4][8] ===");
        for (i = 0; i < 4; i = i + 1) begin
            $display("token %0d: %0d %0d %0d %0d %0d %0d %0d %0d", i,
                     Y2[i][0], Y2[i][1], Y2[i][2], Y2[i][3],
                     Y2[i][4], Y2[i][5], Y2[i][6], Y2[i][7]);
        end
        $display("GEMM tiles launched on NPU: %0d", gemm_starts);
        if (errors == 0) $display("=== ALL GEMM CHECKS PASS ===");
        else             $display("=== FAIL: %0d errors ===", errors);
        $display("end time = %0t", $time);
        $finish;
    end
endmodule
