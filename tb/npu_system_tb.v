`timescale 1ns / 1ps

module npu_system_tb;
    reg clk = 0;
    reg rst = 1;
    always #5 clk = ~clk;

    reg [31:0] awaddr = 0;
    reg [2:0] awprot = 0;
    reg awvalid = 0;
    reg [31:0] wdata = 0;
    reg [3:0] wstrb = 0;
    reg wvalid = 0;
    reg bready = 0;
    reg [31:0] araddr = 0;
    reg [2:0] arprot = 0;
    reg arvalid = 0;
    reg rready = 0;
    wire awready;
    wire wready;
    wire [1:0] bresp;
    wire bvalid;
    wire arready;
    wire [31:0] rdata;
    wire [1:0] rresp;
    wire rvalid;

    npu_top dut(
        .clk(clk), .rst(rst),
        .awaddr(awaddr), .awprot(awprot), .awvalid(awvalid), .awready(awready),
        .wdata(wdata), .wstrb(wstrb), .wvalid(wvalid), .wready(wready),
        .bresp(bresp), .bvalid(bvalid), .bready(bready),
        .araddr(araddr), .arprot(arprot), .arvalid(arvalid), .arready(arready),
        .rdata(rdata), .rresp(rresp), .rvalid(rvalid), .rready(rready)
        );

    function [63:0] mk_m;
        input [4:0] f_op;
        input [2:0] f_mode;
        input [17:0] f_src;
        input [17:0] f_dst;
        input [12:0] f_len;
        input [6:0] f_aux;
        begin
            mk_m = {f_op, f_mode, f_src, f_dst, f_len, f_aux};
        end
    endfunction

    function [63:0] mk_i;
        input [4:0] f_op;
        input [2:0] f_mode;
        input [17:0] f_addr;
        input [31:0] f_imm;
        input [5:0] f_aux;
        begin
            mk_i = {f_op, f_mode, f_addr, f_imm, f_aux};
        end
    endfunction

    integer errors = 0;
    integer aw_hs, w_hs, timeout;
    reg [31:0] rd;
    reg [31:0] word;

    task axi_write;
        input [31:0] addr;
        input [31:0] data;
        input [3:0] strb;
        begin
            @(negedge clk);
            awaddr = addr;
            awprot = 3'd0;
            awvalid = 1'd1;
            wdata = data;
            wstrb = strb;
            wvalid = 1'd1;
            bready = 1'd0;
            aw_hs = 0;
            w_hs = 0;
            while(!(aw_hs && w_hs)) begin
                @(posedge clk);
                if(awvalid && awready) aw_hs = 1;
                if(wvalid && wready) w_hs = 1;
                @(negedge clk);
                if(aw_hs) awvalid = 1'd0;
                if(w_hs) wvalid = 1'd0;
            end
            timeout = 0;
            while(!bvalid && timeout < 200) begin
                @(negedge clk);
                timeout = timeout + 1;
            end
            if(!bvalid) begin
                $display("[%0t] ERROR: write %h BVALID timeout", $time, addr);
                errors = errors + 1;
            end
            bready = 1'd1;
            @(posedge clk);
            @(negedge clk);
            bready = 1'd0;
        end
    endtask

    task axi_read;
        input [31:0] addr;
        output [31:0] data;
        begin
            @(negedge clk);
            araddr = addr;
            arprot = 3'd0;
            arvalid = 1'd1;
            rready = 1'd0;
            aw_hs = 0;
            while(!aw_hs) begin
                @(posedge clk);
                if(arvalid && arready) aw_hs = 1;
                @(negedge clk);
                if(aw_hs) arvalid = 1'd0;
            end
            timeout = 0;
            while(!rvalid && timeout < 200) begin
                @(negedge clk);
                timeout = timeout + 1;
            end
            if(!rvalid) begin
                $display("[%0t] ERROR: read %h RVALID timeout", $time, addr);
                errors = errors + 1;
            end
            data = rdata;
            rready = 1'd1;
            @(posedge clk);
            @(negedge clk);
            rready = 1'd0;
        end
    endtask

    task sched_inst;
        input [63:0] ins;
        begin
            axi_write(32'd4096, ins[31:0], 4'b1111);
            axi_write(32'd4100, ins[63:32], 4'b1111);
        end
    endtask

    task wait_sched_done;
        output integer ok;
        integer n;
        reg [31:0] st;
        begin
            ok = 0;
            n = 0;
            while(!ok && n < 500) begin
                axi_read(32'd6148, st);
                if(st[0]) begin
                    ok = 1;
                end
                n = n + 1;
            end
            if(!ok) begin
                $display("[%0t] ERROR: sched done timeout status=%h", $time, st);
                errors = errors + 1;
            end
        end
    endtask

    reg signed [7:0] A [0:3][0:7];
    reg signed [7:0] B [0:7][0:3];
    integer i, j, k;
    integer sum;
    integer ok;
    integer exp_b;
    integer got_b;
    integer idx;

    initial begin
        for(i = 0; i < 4; i = i + 1) begin
            for(k = 0; k < 8; k = k + 1) begin
                A[i][k] = i + 1;
            end
        end
        for(k = 0; k < 8; k = k + 1) begin
            for(j = 0; j < 4; j = j + 1) begin
                B[k][j] = j - 1;
            end
        end

        repeat(3) @(posedge clk);
        @(negedge clk);
        rst = 1'd0;

        // ---------- A/B data -> mailbox 0x000 / 0x020 ----------
        for(k = 0; k < 8; k = k + 1) begin
            word = {A[3][k], A[2][k], A[1][k], A[0][k]};
            axi_write(32'd0 + k*4, word, 4'b1111);
            word = {B[k][3], B[k][2], B[k][1], B[k][0]};
            axi_write(32'd32 + k*4, word, 4'b1111);
        end

        // ---------- instruction stream ----------
        // 1) mailbox 0x000 -> UB 0x000 (2 beats)
        sched_inst(mk_m(5'd1, 3'd0, 18'd139264, 18'd0, 13'd3, 7'd0));
        // 2) UB 0x000 -> mailbox 0x080 (2 beats)
        sched_inst(mk_m(5'd1, 3'd0, 18'd0, 18'd139392, 13'd3, 7'd0));
        // 3) POST_CFG = 0 (shift=0, relu=0, act=0)
        sched_inst(mk_i(5'd3, 3'd0, 18'd131080, 32'd0, 6'd0));
        // 4) A words -> MAC A FIFO (8 words, fixed dst 0x20040)
        sched_inst(mk_m(5'd2, 3'd0, 18'd139264, 18'd131136, 13'd7, 7'd0));
        // 5) B words -> MAC B FIFO (8 words, fixed dst 0x20044)
        sched_inst(mk_m(5'd2, 3'd0, 18'd139296, 18'd131140, 13'd7, 7'd0));
        // 6) MAC CTRL: start + k_chunks=1 + last_block=1 = 35
        sched_inst(mk_i(5'd3, 3'd0, 18'd131072, 32'd35, 6'd0));
        // 7) wait mac_irq (evt[0])
        sched_inst(mk_i(5'd4, 3'd0, 18'd0, 32'd1, 6'd0));
        // 8) c_reg 0x20300 -> mailbox 0x040 (4 words)
        sched_inst(mk_m(5'd2, 3'd2, 18'd131840, 18'd139328, 13'd3, 7'd0));
        // 9) END
        sched_inst(mk_i(5'd5, 3'd0, 18'd0, 32'd0, 6'd0));

        wait_sched_done(ok);

        // ---------- check UB copy-back in mailbox 0x080..0x09F ----------
        for(i = 0; i < 8; i = i + 1) begin
            axi_read(32'd128 + i*4, rd);
            word = {A[3][i], A[2][i], A[1][i], A[0][i]};
            if(rd !== word) begin
                $display("[%0t] ERROR: UB copyback A word %0d got %h exp %h", $time, i, rd, word);
                errors = errors + 1;
            end
            axi_read(32'd160 + i*4, rd);
            word = {B[i][3], B[i][2], B[i][1], B[i][0]};
            if(rd !== word) begin
                $display("[%0t] ERROR: UB copyback B word %0d got %h exp %h", $time, i, rd, word);
                errors = errors + 1;
            end
        end

        // ---------- check GEMM result in mailbox 0x040..0x04F ----------
        for(i = 0; i < 4; i = i + 1) begin
            axi_read(32'd64 + i*4, rd);
            for(j = 0; j < 4; j = j + 1) begin
                got_b = (rd >> (j*8)) & 255;
                if(got_b >= 128) got_b = got_b - 256;
                sum = 0;
                for(k = 0; k < 8; k = k + 1) begin
                    sum = sum + A[i][k] * B[k][j];
                end
                exp_b = sum;
                if(exp_b > 127) exp_b = 127;
                if(exp_b < -128) exp_b = -128;
                if(got_b !== exp_b) begin
                    $display("[%0t] ERROR: C[%0d][%0d] got %0d exp %0d", $time, i, j, got_b, exp_b);
                    errors = errors + 1;
                end
            end
        end

        // clear done
        axi_write(32'd6144, 32'd2, 4'b1111);

        if(errors == 0) $display("=== NPU SYSTEM ALL PASS ===");
        else $display("=== NPU SYSTEM FAIL: %0d ===", errors);
        $finish;
    end

    initial begin
        #1000000;
        $display("WATCHDOG TIMEOUT");
        $finish;
    end
endmodule
