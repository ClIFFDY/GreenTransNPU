`timescale 1ns / 1ps

module npu_top_tb;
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

    reg signed [7:0] A [0:3][0:7];
    reg signed [7:0] B [0:7][0:3];
    reg signed [7:0] A2 [0:3][0:63];
    reg signed [7:0] B2 [0:63][0:3];
    reg [31:0] cw [0:3];
    reg [31:0] rd_val;
    reg [31:0] stat;
    reg [127:0] c_val;
    integer i, j, k, n;
    integer errors = 0;
    integer sum;
    integer aw_hs, w_hs, ar_hs, timeout;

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
                $display("[%0t] ERROR: 写 addr=%0d 等 BVALID 超时", $time, addr);
                errors = errors + 1;
            end
            if (bresp !== 2'b00) begin
                $display("[%0t] ERROR: 写 addr=%0d bresp=%b", $time, addr, bresp);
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
                $display("[%0t] ERROR: 读 addr=%0d 等 RVALID 超时", $time, addr);
                errors = errors + 1;
            end
            if (rresp !== 2'b00) begin
                $display("[%0t] ERROR: 读 addr=%0d rresp=%b", $time, addr, rresp);
                errors = errors + 1;
            end
            data = rdata;
            rready = 1'd1;
            @(posedge clk);
            @(negedge clk);
            rready = 1'd0;
        end
    endtask

    task poll_done;
        begin
            stat = 32'd0;
            timeout = 0;
            while (!stat[0] && timeout < 200) begin
                axi_read(32'd4, stat);
                timeout = timeout + 1;
            end
            if (!stat[0]) begin
                $display("[%0t] ERROR: 轮询 STATUS.done 超时", $time);
                errors = errors + 1;
            end
        end
    endtask

    task read_c_and_check;
        begin
            for (n = 0; n < 4; n = n + 1) begin
                axi_read(32'd768 + n*4, rd_val);
                cw[n] = rd_val;
            end
            for (n = 0; n < 4; n = n + 1) begin
                c_val[n*32 +: 32] = cw[n];
            end
        end
    endtask

    // 8 个 k 的单 tile 测试（沿用 A/B 数组）
    task run_gemm;
        begin
            for (k = 0; k < 8; k = k + 1)
                axi_write(32'd256 + k*4, {A[3][k], A[2][k], A[1][k], A[0][k]});
            for (k = 0; k < 8; k = k + 1)
                axi_write(32'd512 + k*4, {B[k][3], B[k][2], B[k][1], B[k][0]});
            axi_write(32'd0, 32'd35);  // k_chunks=1, last_block=1, start=1
            poll_done;
            read_c_and_check;

            for (i = 0; i < 4; i = i + 1)
                for (j = 0; j < 4; j = j + 1) begin
                    sum = 0;
                    for (k = 0; k < 8; k = k + 1)
                        sum = sum + A[i][k] * B[k][j];
                    if (sum > 127) sum = 127;
                    else if (sum < -128) sum = -128;
                    if ($signed(c_val[(i*4+j)*8 +: 8]) !== sum) begin
                        $display("[%0t] ERROR: C[%0d][%0d]=%0d 期望 %0d", $time,
                                 i, j, $signed(c_val[(i*4+j)*8 +: 8]), sum);
                        errors = errors + 1;
                    end
                end
            $display("[%0t] K=8 GEMM done", $time);
        end
    endtask

    // 任意 klen (必须是 8 的倍数，<=64) 一次 start 完成
    task run_k;
        input integer klen;
        input [31:0] ctrl_val;
        begin
            for (k = 0; k < klen; k = k + 1)
                axi_write(32'd256 + k*4, {A2[3][k], A2[2][k], A2[1][k], A2[0][k]});
            for (k = 0; k < klen; k = k + 1)
                axi_write(32'd512 + k*4, {B2[k][3], B2[k][2], B2[k][1], B2[k][0]});
            axi_write(32'd0, ctrl_val);
            poll_done;
            read_c_and_check;

            for (i = 0; i < 4; i = i + 1)
                for (j = 0; j < 4; j = j + 1) begin
                    sum = 0;
                    for (k = 0; k < klen; k = k + 1)
                        sum = sum + A2[i][k] * B2[k][j];
                    if (sum > 127) sum = 127;
                    else if (sum < -128) sum = -128;
                    if ($signed(c_val[(i*4+j)*8 +: 8]) !== sum) begin
                        $display("[%0t] ERROR: K=%0d C[%0d][%0d]=%0d 期望 %0d", $time,
                                 klen, i, j, $signed(c_val[(i*4+j)*8 +: 8]), sum);
                        errors = errors + 1;
                    end
                end
            $display("[%0t] K=%0d GEMM done", $time, klen);
        end
    endtask

    initial begin
        repeat (3) @(posedge clk);
        @(negedge clk);
        rst = 1'd0;

        $display("--- test1: A[i][k]=i+1, B[k][j]=j+2 ---");
        for (i = 0; i < 4; i = i + 1)
            for (k = 0; k < 8; k = k + 1)
                A[i][k] = i + 1;
        for (k = 0; k < 8; k = k + 1)
            for (j = 0; j < 4; j = j + 1)
                B[k][j] = j + 2;
        run_gemm;

        $display("--- test2: 含负数再跑一轮 ---");
        for (i = 0; i < 4; i = i + 1)
            for (k = 0; k < 8; k = k + 1)
                A[i][k] = ((i*3 + k) % 7) - 3;
        for (k = 0; k < 8; k = k + 1)
            for (j = 0; j < 4; j = j + 1)
                A[i][k] = 0;
        for (i = 0; i < 4; i = i + 1)
            for (k = 0; k < 8; k = k + 1)
                A[i][k] = ((i*3 + k) % 7) - 3;
        for (k = 0; k < 8; k = k + 1)
            for (j = 0; j < 4; j = j + 1)
                B[k][j] = ((j*2 + k) % 5) - 2;
        run_gemm;

        $display("--- test3: K=16 (2 chunks), CTRL=5 ---");
        for (i = 0; i < 4; i = i + 1)
            for (k = 0; k < 64; k = k + 1)
                A2[i][k] = ((i*5 + k) % 9) - 4;
        for (k = 0; k < 64; k = k + 1)
            for (j = 0; j < 4; j = j + 1)
                B2[k][j] = ((j*3 + k) % 7) - 3;
        run_k(16, 32'd37);

        $display("--- test4: K=64 (8 chunks), CTRL=17 ---");
        run_k(64, 32'd49);

        if (errors == 0) $display("=== ALL PASS ===");
        else             $display("=== FAIL: %0d errors ===", errors);
        $finish;
    end
endmodule
