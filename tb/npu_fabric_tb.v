`timescale 1ns / 1ps

module npu_fabric_tb;
    reg clk = 0;
    reg rst = 1;
    always #5 clk = ~clk;

    reg m_req_valid = 0, m_we = 0, m_rready = 0;
    reg [19:0] m_addr = 0; reg [15:0] m_wstrb = 0; reg [127:0] m_wdata = 0;
    wire m_req_ready, m_rvalid; wire [127:0] m_rdata;

    wire ub_req_valid, ub_we, ub_rready, ub_req_ready, ub_rvalid;
    wire [18:0] ub_addr; wire [15:0] ub_wstrb; wire [127:0] ub_wdata, ub_rdata;
    wire mac_req_valid, mac_we, mac_rready, mac_req_ready, mac_rvalid;
    wire [11:0] mac_addr; wire [15:0] mac_wstrb; wire [127:0] mac_wdata, mac_rdata;
    wire vec_req_valid, vec_we, vec_rready, vec_req_ready, vec_rvalid;
    wire [11:0] vec_addr; wire [15:0] vec_wstrb; wire [127:0] vec_wdata, vec_rdata;
    wire mailbox_req_valid, mailbox_we, mailbox_rready, mailbox_req_ready, mailbox_rvalid;
    wire [11:0] mailbox_addr; wire [15:0] mailbox_wstrb; wire [127:0] mailbox_wdata, mailbox_rdata;

    npu_fabric u_fab(
        .clk(clk), .rst(rst),
        .m_req_valid(m_req_valid), .m_req_ready(m_req_ready), .m_we(m_we),
        .m_addr(m_addr), .m_wstrb(m_wstrb), .m_wdata(m_wdata),
        .m_rvalid(m_rvalid), .m_rready(m_rready), .m_rdata(m_rdata),
        .ub_req_valid(ub_req_valid), .ub_req_ready(ub_req_ready), .ub_we(ub_we),
        .ub_addr(ub_addr), .ub_wstrb(ub_wstrb), .ub_wdata(ub_wdata),
        .ub_rvalid(ub_rvalid), .ub_rready(ub_rready), .ub_rdata(ub_rdata),
        .mac_req_valid(mac_req_valid), .mac_req_ready(mac_req_ready), .mac_we(mac_we),
        .mac_addr(mac_addr), .mac_wstrb(mac_wstrb), .mac_wdata(mac_wdata),
        .mac_rvalid(mac_rvalid), .mac_rready(mac_rready), .mac_rdata(mac_rdata),
        .vec_req_valid(vec_req_valid), .vec_req_ready(vec_req_ready), .vec_we(vec_we),
        .vec_addr(vec_addr), .vec_wstrb(vec_wstrb), .vec_wdata(vec_wdata),
        .vec_rvalid(vec_rvalid), .vec_rready(vec_rready), .vec_rdata(vec_rdata),
        .mailbox_req_valid(mailbox_req_valid), .mailbox_req_ready(mailbox_req_ready), .mailbox_we(mailbox_we),
        .mailbox_addr(mailbox_addr), .mailbox_wstrb(mailbox_wstrb), .mailbox_wdata(mailbox_wdata),
        .mailbox_rvalid(mailbox_rvalid), .mailbox_rready(mailbox_rready), .mailbox_rdata(mailbox_rdata)
    );

    // four UB instances used as simple slave memory models
    npu_ubuffer u_ub(.clk(clk), .rst(rst), .ub_addr(ub_addr), .ub_we(ub_we),
        .ub_wstrb(ub_wstrb), .ub_wdata(ub_wdata), .ub_req_valid(ub_req_valid),
        .ub_req_ready(ub_req_ready), .ub_rvalid(ub_rvalid), .ub_rready(ub_rready), .ub_rdata(ub_rdata));
    npu_ubuffer u_mac(.clk(clk), .rst(rst), .ub_addr({7'd0, mac_addr}), .ub_we(mac_we),
        .ub_wstrb(mac_wstrb), .ub_wdata(mac_wdata), .ub_req_valid(mac_req_valid),
        .ub_req_ready(mac_req_ready), .ub_rvalid(mac_rvalid), .ub_rready(mac_rready), .ub_rdata(mac_rdata));
    npu_ubuffer u_vec(.clk(clk), .rst(rst), .ub_addr({7'd0, vec_addr}), .ub_we(vec_we),
        .ub_wstrb(vec_wstrb), .ub_wdata(vec_wdata), .ub_req_valid(vec_req_valid),
        .ub_req_ready(vec_req_ready), .ub_rvalid(vec_rvalid), .ub_rready(vec_rready), .ub_rdata(vec_rdata));
    npu_ubuffer u_host(.clk(clk), .rst(rst), .ub_addr({7'd0, mailbox_addr}), .ub_we(mailbox_we),
        .ub_wstrb(mailbox_wstrb), .ub_wdata(mailbox_wdata), .ub_req_valid(mailbox_req_valid),
        .ub_req_ready(mailbox_req_ready), .ub_rvalid(mailbox_rvalid), .ub_rready(mailbox_rready), .ub_rdata(mailbox_rdata));

    integer errors = 0;
    reg [127:0] rd;
    reg [127:0] p0, p1, p2, p3;

    task m_write;
        input [19:0] addr;
        input [127:0] data;
        begin
            @(negedge clk);
            m_addr = addr; m_we = 1'd1; m_wstrb = 16'b1111111111111111; m_wdata = data;
            m_req_valid = 1'd1; m_rready = 1'd0;
            #1;
            if(!m_req_ready) begin $display("[%0t] ERROR: m_req_ready low on write addr=%0d sel=%0d selv=%b ubrdy=%b ubreqv=%b", $time, addr, u_fab.sel, u_fab.sel_valid, ub_req_ready, ub_req_valid); errors=errors+1; end
            @(posedge clk);
            @(negedge clk);
            m_req_valid = 1'd0; m_we = 1'd0; m_wstrb = 16'd0;
        end
    endtask

    task m_read;
        input [19:0] addr;
        output [127:0] data;
        begin
            @(negedge clk);
            m_addr = addr; m_we = 1'd0; m_req_valid = 1'd1; m_rready = 1'd0;
            #1;
            if(!m_req_ready) begin $display("[%0t] ERROR: m_req_ready low on read addr=%0d", $time, addr); errors=errors+1; end
            @(posedge clk);
            @(negedge clk);
            m_req_valid = 1'd0;
            if(!m_rvalid) begin $display("[%0t] ERROR: m_rvalid missing addr=%0d", $time, addr); errors=errors+1; end
            data = m_rdata;
            m_rready = 1'd1;
            @(posedge clk);
            @(negedge clk);
            m_rready = 1'd0;
        end
    endtask

    initial begin
        p0 = {16{8'd10}};
        p1 = {16{8'd20}};
        p2 = {16{8'd30}};
        p3 = {16{8'd40}};
        repeat(2) @(posedge clk);
        @(negedge clk); rst = 1'd0;

        // UB window 0x00000..0x1FFFF
        m_write(20'd0, p0);
        m_read(20'd0, rd);
        if(rd !== p0) begin $display("[%0t] ERROR: UB rd mismatch", $time); errors=errors+1; end
        // MAC window 0x20000.. -> local 0x010
        m_write(20'd131072 + 20'd16, p1);
        m_read(20'd131072 + 20'd16, rd);
        if(rd !== p1) begin $display("[%0t] ERROR: MAC rd mismatch %h", $time, rd); errors=errors+1; end
        // VEC window 0x21000.. -> local 0x020
        m_write(20'd135168 + 20'd32, p2);
        m_read(20'd135168 + 20'd32, rd);
        if(rd !== p2) begin $display("[%0t] ERROR: VEC rd mismatch %h", $time, rd); errors=errors+1; end
        // HOST window 0x22000.. -> local 0x030
        m_write(20'd139264 + 20'd48, p3);
        m_read(20'd139264 + 20'd48, rd);
        if(rd !== p3) begin $display("[%0t] ERROR: HOST rd mismatch %h", $time, rd); errors=errors+1; end

        // High UB window 0x40000..0x9FFFF maps to UB offset 0x20000..0x7FFFF
        m_write(20'd262144, p1);
        m_read(20'd262144, rd);
        if(rd !== p1) begin $display("[%0t] ERROR: UB high base mismatch %h", $time, rd); errors=errors+1; end
        m_write(20'd655344, p2);   // 0x9FFF0 -> offset 0x7FFF0
        m_read(20'd655344, rd);
        if(rd !== p2) begin $display("[%0t] ERROR: UB high top mismatch %h", $time, rd); errors=errors+1; end

        // backpressure at master: m_rready=0 holds rvalid/rdata and blocks new request
        @(negedge clk);
        m_addr = 20'd0; m_we = 1'd0; m_req_valid = 1'd1; m_rready = 1'd0; #1;
        @(posedge clk); @(negedge clk); m_req_valid = 1'd0;
        if(!m_rvalid || m_rdata !== p0) begin $display("[%0t] ERROR: bp rvalid/rdata", $time); errors=errors+1; end
        // try second request while response unread: should be blocked
        @(negedge clk);
        m_addr = 20'd0; m_req_valid = 1'd1; #1;
        if(m_req_ready) begin $display("[%0t] ERROR: req not blocked under unread response", $time); errors=errors+1; end
        m_req_valid = 1'd0;
        @(posedge clk); @(negedge clk);
        if(!m_rvalid || m_rdata !== p0) begin $display("[%0t] ERROR: bp hold violated", $time); errors=errors+1; end
        m_rready = 1'd1; @(posedge clk); @(negedge clk); m_rready = 1'd0;

        if(errors == 0) $display("=== FABRIC1 ALL PASS ===");
        else $display("=== FABRIC1 FAIL: %0d ===", errors);
        $finish;
    end
endmodule
