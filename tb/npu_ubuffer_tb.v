`timescale 1ns / 1ps

module npu_ubuffer_tb;
    reg clk = 0;
    reg rst = 1;
    reg [18:0] ub_addr = 0;
    reg ub_we = 0;
    reg [15:0] ub_wstrb = 0;
    reg [127:0] ub_wdata = 0;
    reg ub_req_valid = 0;
    wire ub_req_ready;
    wire ub_rvalid;
    reg ub_rready = 0;
    wire [127:0] ub_rdata;

    npu_ubuffer dut(
        .clk(clk), .rst(rst),
        .ub_addr(ub_addr), .ub_we(ub_we), .ub_wstrb(ub_wstrb),
        .ub_wdata(ub_wdata), .ub_req_valid(ub_req_valid),
        .ub_req_ready(ub_req_ready), .ub_rvalid(ub_rvalid),
        .ub_rready(ub_rready), .ub_rdata(ub_rdata)
    );

    always #5 clk = ~clk;

    integer errors = 0;
    integer i;
    reg [127:0] rd;
    reg [127:0] pat;

    task wr_word;
        input [18:0] addr;
        input [127:0] data;
        input [15:0] strb;
        begin
            @(negedge clk);
            ub_addr = addr; ub_we = 1'd1; ub_wdata = data;
            ub_wstrb = strb; ub_req_valid = 1'd1;
            while(!ub_req_ready) @(negedge clk);
            @(posedge clk);
            @(negedge clk);
            ub_req_valid = 1'd0; ub_we = 1'd0; ub_wstrb = 16'd0;
        end
    endtask

    task rd_word;
        input [18:0] addr;
        output [127:0] data;
        begin
            @(negedge clk);
            ub_addr = addr; ub_we = 1'd0; ub_req_valid = 1'd1;
            ub_rready = 1'd0;
            while(!ub_req_ready) @(negedge clk);
            @(posedge clk);
            @(negedge clk);
            ub_req_valid = 1'd0;
            if(!ub_rvalid) begin
                $display("[%0t] ERROR: rvalid not asserted after read", $time);
                errors = errors + 1;
            end
            data = ub_rdata;
            ub_rready = 1'd1;
            @(posedge clk);
            @(negedge clk);
            ub_rready = 1'd0;
        end
    endtask

    initial begin
        pat = {8'd1, 8'd2, 8'd3, 8'd4, 8'd5, 8'd6, 8'd7, 8'd8,
               8'd9, 8'd10, 8'd11, 8'd12, 8'd13, 8'd14, 8'd15, 8'd16};
        repeat(2) @(posedge clk);
        @(negedge clk); rst = 1'd0;

        // 1) full word write + read
        wr_word(19'd0, pat, 16'b1111111111111111);
        rd_word(19'd0, rd);
        if(rd !== pat) begin
            $display("[%0t] ERROR: full word rd=%h exp=%h", $time, rd, pat);
            errors = errors + 1;
        end

        // 2) byte strobe partial write
        wr_word(19'd16, {16{8'b10101010}}, 16'b1111111111111111);
        wr_word(19'd16, {16{8'b01010101}}, 16'b0000000000000001);
        rd_word(19'd16, rd);
        if(rd[7:0] !== 8'b01010101 || rd[127:8] !== {15{8'b10101010}}) begin
            $display("[%0t] ERROR: byte strobe rd=%h", $time, rd);
            errors = errors + 1;
        end

        // 3) upper address word (word 32767 = addr 524272)
        pat = {8'd222, 8'd173, 8'd190, 8'd239, 8'd202, 8'd254, 8'd186, 8'd190,
               8'd1, 8'd2, 8'd3, 8'd4, 8'd5, 8'd6, 8'd7, 8'd8};
        wr_word(19'd524272, pat, 16'b1111111111111111);
        rd_word(19'd524272, rd);
        if(rd !== pat) begin
            $display("[%0t] ERROR: top addr rd=%h exp=%h", $time, rd, pat);
            errors = errors + 1;
        end

        // 4) read backpressure: rready=0 -> rvalid/data held, req_ready low
        @(negedge clk);
        ub_addr = 19'd524272; ub_we = 1'd0; ub_req_valid = 1'd1; ub_rready = 1'd0;
        @(posedge clk);
        @(negedge clk);
        ub_req_valid = 1'd0;
        if(!ub_rvalid || ub_req_ready) begin
            $display("[%0t] ERROR: rvalid/ready under backpressure", $time);
            errors = errors + 1;
        end
        for(i = 0; i < 3; i = i + 1) begin
            @(posedge clk);
            @(negedge clk);
            if(!ub_rvalid || ub_rdata !== pat) begin
                $display("[%0t] ERROR: backpressure hold violated", $time);
                errors = errors + 1;
            end
        end
        ub_rready = 1'd1;
        @(posedge clk);
        @(negedge clk);
        ub_rready = 1'd0;
        if(ub_rvalid) begin
            $display("[%0t] ERROR: rvalid should clear after rready", $time);
            errors = errors + 1;
        end

        // 5) back-to-back reads (pipelined, 1/cycle)
        @(negedge clk);
        ub_we = 1'd0; ub_rready = 1'd1;
        ub_addr = 19'd0; ub_req_valid = 1'd1;
        @(posedge clk);
        @(negedge clk);
        ub_addr = 19'd16;
        @(posedge clk);
        @(negedge clk);
        ub_req_valid = 1'd0;
        if(!ub_rvalid) begin
            $display("[%0t] ERROR: b2b read rvalid missing", $time);
            errors = errors + 1;
        end
        @(posedge clk);
        @(negedge clk);
        ub_rready = 1'd0;

        if(errors == 0) $display("=== UBUF ALL PASS ===");
        else $display("=== UBUF FAIL: %0d ===", errors);
        $finish;
    end
endmodule
