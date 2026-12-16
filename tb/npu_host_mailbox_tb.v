`timescale 1ns / 1ps

module npu_host_mailbox_tb;
    reg clk = 0;
    reg rst = 1;
    always #5 clk = ~clk;

    reg host_req_valid = 0;
    reg host_we = 0;
    reg [11:0] host_addr = 0;
    reg [3:0] host_wstrb = 0;
    reg [31:0] host_wdata = 0;
    reg host_rready = 0;
    wire host_req_ready;
    wire host_rvalid;
    wire [31:0] host_rdata;

    reg mailbox_req_valid = 0;
    reg mailbox_we = 0;
    reg [11:0] mailbox_addr = 0;
    reg [15:0] mailbox_wstrb = 0;
    reg [127:0] mailbox_wdata = 0;
    reg mailbox_rready = 0;
    wire mailbox_req_ready;
    wire mailbox_rvalid;
    wire [127:0] mailbox_rdata;

    npu_host_mailbox dut(
        .clk(clk), .rst(rst),
        .host_req_valid(host_req_valid),
        .host_we(host_we),
        .host_addr(host_addr),
        .host_wstrb(host_wstrb),
        .host_wdata(host_wdata),
        .host_rready(host_rready),
        .host_req_ready(host_req_ready),
        .host_rvalid(host_rvalid),
        .host_rdata(host_rdata),
        .mailbox_req_valid(mailbox_req_valid),
        .mailbox_we(mailbox_we),
        .mailbox_addr(mailbox_addr),
        .mailbox_wstrb(mailbox_wstrb),
        .mailbox_wdata(mailbox_wdata),
        .mailbox_rready(mailbox_rready),
        .mailbox_req_ready(mailbox_req_ready),
        .mailbox_rvalid(mailbox_rvalid),
        .mailbox_rdata(mailbox_rdata)
    );

    integer errors = 0;
    reg [31:0] hrd;
    reg [127:0] mrd;

    task host_write;
        input [11:0] addr;
        input [31:0] data;
        input [3:0] strb;
        begin
            @(negedge clk);
            host_addr = addr;
            host_we = 1'd1;
            host_wdata = data;
            host_wstrb = strb;
            host_req_valid = 1'd1;
            host_rready = 1'd0;
            #1;
            while(!host_req_ready) begin
                @(posedge clk);
                @(negedge clk);
                #1;
            end
            @(posedge clk);
            @(negedge clk);
            host_req_valid = 1'd0;
            host_we = 1'd0;
            host_wstrb = 4'd0;
        end
    endtask

    task host_read;
        input [11:0] addr;
        output [31:0] data;
        begin
            @(negedge clk);
            host_addr = addr;
            host_we = 1'd0;
            host_req_valid = 1'd1;
            host_rready = 1'd0;
            #1;
            while(!host_req_ready) begin
                @(posedge clk);
                @(negedge clk);
                #1;
            end
            @(posedge clk);
            @(negedge clk);
            host_req_valid = 1'd0;
            while(!host_rvalid) @(negedge clk);
            data = host_rdata;
            host_rready = 1'd1;
            @(posedge clk);
            @(negedge clk);
            host_rready = 1'd0;
        end
    endtask

    task mb_write;
        input [11:0] addr;
        input [127:0] data;
        input [15:0] strb;
        begin
            @(negedge clk);
            mailbox_addr = addr;
            mailbox_we = 1'd1;
            mailbox_wdata = data;
            mailbox_wstrb = strb;
            mailbox_req_valid = 1'd1;
            mailbox_rready = 1'd0;
            #1;
            while(!mailbox_req_ready) begin
                @(posedge clk);
                @(negedge clk);
                #1;
            end
            @(posedge clk);
            @(negedge clk);
            mailbox_req_valid = 1'd0;
            mailbox_we = 1'd0;
            mailbox_wstrb = 16'd0;
        end
    endtask

    task mb_read;
        input [11:0] addr;
        output [127:0] data;
        begin
            @(negedge clk);
            mailbox_addr = addr;
            mailbox_we = 1'd0;
            mailbox_req_valid = 1'd1;
            mailbox_rready = 1'd0;
            #1;
            while(!mailbox_req_ready) begin
                @(posedge clk);
                @(negedge clk);
                #1;
            end
            @(posedge clk);
            @(negedge clk);
            mailbox_req_valid = 1'd0;
            while(!mailbox_rvalid) @(negedge clk);
            data = mailbox_rdata;
            mailbox_rready = 1'd1;
            @(posedge clk);
            @(negedge clk);
            mailbox_rready = 1'd0;
        end
    endtask

    initial begin
        repeat(2) @(posedge clk);
        @(negedge clk);
        rst = 1'd0;

        // host writes 4 lanes of word 0, mailbox reads whole 128-bit word
        host_write(12'd0, 32'd1, 4'b1111);
        host_write(12'd4, 32'd2, 4'b1111);
        host_write(12'd8, 32'd3, 4'b1111);
        host_write(12'd12, 32'd4, 4'b1111);
        mb_read(12'd0, mrd);
        if(mrd !== {32'd4, 32'd3, 32'd2, 32'd1}) begin
            $display("[%0t] ERROR: host->mb word mismatch %h", $time, mrd);
            errors = errors + 1;
        end

        // host byte strobe partial write: only byte 1 of lane 0 -> 0x0000AA00
        host_write(12'd0, 32'h0000AA00, 4'b0010);
        host_read(12'd0, hrd);
        if(hrd !== 32'h0000AA01) begin
            $display("[%0t] ERROR: byte strobe got %h", $time, hrd);
            errors = errors + 1;
        end

        // mailbox writes word 1, host reads its lanes
        mb_write(12'd16, {32'd44, 32'd33, 32'd22, 32'd11}, 16'b1111111111111111);
        host_read(12'd16, hrd);
        if(hrd !== 32'd11) begin
            $display("[%0t] ERROR: mb->host lane0 got %h", $time, hrd);
            errors = errors + 1;
        end
        host_read(12'd28, hrd);
        if(hrd !== 32'd44) begin
            $display("[%0t] ERROR: mb->host lane3 got %h", $time, hrd);
            errors = errors + 1;
        end

        // high address word 255 (0xFF0) check
        mb_write(12'd4080, {4{32'd55}}, 16'b1111111111111111);
        host_read(12'd4080, hrd);
        if(hrd !== 32'd55) begin
            $display("[%0t] ERROR: high addr got %h", $time, hrd);
            errors = errors + 1;
        end

        if(errors == 0) $display("=== HOST MAILBOX ALL PASS ===");
        else $display("=== HOST MAILBOX FAIL: %0d ===", errors);
        $finish;
    end
endmodule
