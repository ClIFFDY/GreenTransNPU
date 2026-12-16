`timescale 1ns / 1ps

module npu_schedunit_tb;
    reg clk = 0;
    reg rst = 1;
    always #5 clk = ~clk;

    reg bus_req_valid = 0;
    reg bus_we = 0;
    reg [11:0] bus_addr = 0;
    reg [3:0] bus_wstrb = 0;
    reg [31:0] bus_wdata = 0;
    reg bus_rready = 0;
    wire bus_req_ready;
    wire bus_rvalid;
    wire [31:0] bus_rdata;

    reg [15:0] evt = 0;

    wire m_req_valid;
    wire m_we;
    wire [17:0] m_addr;
    wire [15:0] m_wstrb;
    wire [127:0] m_wdata;
    wire m_rready;
    reg m_req_ready = 0;
    reg m_rvalid = 0;
    reg [127:0] m_rdata = 0;

    npu_schedunit_top dut(
        .clk(clk), .rst(rst),
        .bus_req_valid(bus_req_valid),
        .bus_we(bus_we),
        .bus_addr(bus_addr),
        .bus_wstrb(bus_wstrb),
        .bus_wdata(bus_wdata),
        .bus_rready(bus_rready),
        .bus_req_ready(bus_req_ready),
        .bus_rvalid(bus_rvalid),
        .bus_rdata(bus_rdata),
        .evt(evt),
        .m_req_ready(m_req_ready),
        .m_rvalid(m_rvalid),
        .m_rdata(m_rdata),
        .m_req_valid(m_req_valid),
        .m_we(m_we),
        .m_addr(m_addr),
        .m_wstrb(m_wstrb),
        .m_wdata(m_wdata),
        .m_rready(m_rready)
        );

    // ==================== simple TB slave: 1KB memory + 1KB device regs ====================
    reg [127:0] mem [0:63];
    reg [31:0] dev_regs [0:255];
    reg [17:0] read_addr;
    reg read_pend;
    integer dev_write_count;
    integer b;

    always @(*) begin
        m_req_ready = (!rst) && (!m_rvalid) && (!read_pend);
    end

    always @(posedge clk) begin
        if(rst) begin
            read_addr <= 18'd0;
            read_pend <= 1'b0;
            m_rvalid <= 1'b0;
            m_rdata <= 128'd0;
        end
        else begin
            if(m_rvalid && m_rready) begin
                m_rvalid <= 1'b0;
            end
            if(read_pend) begin
                if(read_addr[17:10] == 8'd0) begin
                    m_rdata <= mem[read_addr[9:4]];
                end
                else begin
                    m_rdata <= {96'd0, dev_regs[read_addr[9:2]]};
                end
                m_rvalid <= 1'b1;
                read_pend <= 1'b0;
            end
            if(m_req_valid && m_req_ready) begin
                if(m_we) begin
                    if(m_addr[17:10] == 8'd0) begin
                        for(b = 0; b < 16; b = b + 1) begin
                            if(m_wstrb[b]) begin
                                mem[m_addr[9:4]][b*8 +: 8] <= m_wdata[b*8 +: 8];
                            end
                        end
                    end
                    else begin
                        dev_regs[m_addr[9:2]] <= m_wdata[31:0];
                        dev_write_count <= dev_write_count + 1;
                    end
                end
                else begin
                    read_addr <= m_addr;
                    read_pend <= 1'b1;
                end
            end
        end
    end

    // ==================== helpers ====================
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
    integer timeout;
    integer cnt_base;
    reg [31:0] stat;
    reg [31:0] rd;
    reg [127:0] orig0;
    reg [127:0] orig1;

    task bus_write;
        input [11:0] addr;
        input [31:0] data;
        input [3:0] strb;
        begin
            @(negedge clk);
            bus_req_valid = 1'd1;
            bus_we = 1'd1;
            bus_addr = addr;
            bus_wstrb = strb;
            bus_wdata = data;
            bus_rready = 1'd0;
            #1;
            while(!bus_req_ready) begin
                @(posedge clk);
                @(negedge clk);
                #1;
            end
            @(posedge clk);
            @(negedge clk);
            bus_req_valid = 1'd0;
            bus_we = 1'd0;
            bus_wstrb = 4'd0;
        end
    endtask

    task bus_read;
        input [11:0] addr;
        output [31:0] data;
        begin
            @(negedge clk);
            bus_req_valid = 1'd1;
            bus_we = 1'd0;
            bus_addr = addr;
            bus_wstrb = 4'd0;
            bus_rready = 1'd0;
            #1;
            while(!bus_req_ready) begin
                @(posedge clk);
                @(negedge clk);
                #1;
            end
            @(posedge clk);
            @(negedge clk);
            bus_req_valid = 1'd0;
            while(!bus_rvalid) @(negedge clk);
            data = bus_rdata;
            bus_rready = 1'd1;
            @(posedge clk);
            @(negedge clk);
            bus_rready = 1'd0;
        end
    endtask

    task inst_write;
        input [63:0] ins;
        begin
            bus_write(12'd0, ins[31:0], 4'b1111);
            bus_write(12'd4, ins[63:32], 4'b1111);
        end
    endtask

    task csr_write;
        input [7:0] addr;
        input [31:0] data;
        begin
            bus_write(12'd2048 + {4'd0, addr}, data, 4'b1111);
        end
    endtask

    task csr_read;
        input [7:0] addr;
        output [31:0] data;
        begin
            bus_read(12'd2048 + {4'd0, addr}, data);
        end
    endtask

    task wait_done;
        output integer ok;
        integer n;
        reg [31:0] st;
        begin
            ok = 0;
            n = 0;
            while(!ok && n < 200) begin
                csr_read(8'd4, st);
                if(st[0]) begin
                    ok = 1;
                end
                n = n + 1;
            end
            if(!ok) begin
                $display("[%0t] ERROR: wait_done timeout, status=%h", $time, st);
                errors = errors + 1;
            end
        end
    endtask

    integer ok;
    integer i;

    initial begin
        for(i = 0; i < 64; i = i + 1) mem[i] = 128'd0;
        for(i = 0; i < 256; i = i + 1) dev_regs[i] = 32'd0;
        dev_write_count = 0;

        repeat(3) @(posedge clk);
        @(negedge clk);
        rst = 1'd0;

        // initial status: empty=1, others=0 -> 8
        csr_read(8'd4, stat);
        if(stat !== 32'd8) begin
            $display("[%0t] ERROR: initial status %h", $time, stat);
            errors = errors + 1;
        end

        // 1) DMA128: src 0x000 -> dst 0x040, 2 beats
        orig0 = {32'd111, 32'd222, 32'd333, 32'd444};
        orig1 = {32'd555, 32'd666, 32'd777, 32'd888};
        mem[0] = orig0;
        mem[1] = orig1;
        inst_write(mk_m(5'd1, 3'd0, 18'd0, 18'd64, 13'd1, 7'd0));
        inst_write(mk_i(5'd5, 3'd0, 18'd0, 32'd0, 6'd0));
        wait_done(ok);
        if(mem[4] !== orig0) begin
            $display("[%0t] ERROR: DMA128 beat0 got %h exp %h", $time, mem[4], orig0);
            errors = errors + 1;
        end
        if(mem[5] !== orig1) begin
            $display("[%0t] ERROR: DMA128 beat1 got %h exp %h", $time, mem[5], orig1);
            errors = errors + 1;
        end
        csr_write(8'd0, 32'd2); // clear done

        // 2) REG_W to device 0x400 (index 0)
        inst_write(mk_i(5'd3, 3'd0, 18'd1024, 32'd3735928559, 6'd0));
        inst_write(mk_i(5'd5, 3'd0, 18'd0, 32'd0, 6'd0));
        wait_done(ok);
        if(dev_regs[0] !== 32'd3735928559) begin
            $display("[%0t] ERROR: REG_W got %h", $time, dev_regs[0]);
            errors = errors + 1;
        end
        csr_write(8'd0, 32'd2);

        // 3) DMA32 mode1: memory 0x080 -> device 0x410, dst addr +4, 4 words
        mem[8] = {32'd40, 32'd30, 32'd20, 32'd10};
        cnt_base = dev_write_count;
        inst_write(mk_m(5'd2, 3'd1, 18'd128, 18'd1040, 13'd3, 7'd0));
        inst_write(mk_i(5'd5, 3'd0, 18'd0, 32'd0, 6'd0));
        wait_done(ok);
        if(dev_write_count !== cnt_base + 4) begin
            $display("[%0t] ERROR: DMA32 inc write count %0d", $time, dev_write_count - cnt_base);
            errors = errors + 1;
        end
        if(dev_regs[4] !== 32'd10 || dev_regs[5] !== 32'd20 ||
           dev_regs[6] !== 32'd30 || dev_regs[7] !== 32'd40) begin
            $display("[%0t] ERROR: DMA32 inc regs %h %h %h %h", $time,
                dev_regs[4], dev_regs[5], dev_regs[6], dev_regs[7]);
            errors = errors + 1;
        end
        csr_write(8'd0, 32'd2);

        // 4) DMA32 mode0: fixed dst 0x420 (FIFO push), 4 words
        mem[9] = {32'd80, 32'd70, 32'd60, 32'd50};
        cnt_base = dev_write_count;
        inst_write(mk_m(5'd2, 3'd0, 18'd144, 18'd1056, 13'd3, 7'd0));
        inst_write(mk_i(5'd5, 3'd0, 18'd0, 32'd0, 6'd0));
        wait_done(ok);
        if(dev_write_count !== cnt_base + 4) begin
            $display("[%0t] ERROR: DMA32 fixed write count %0d", $time, dev_write_count - cnt_base);
            errors = errors + 1;
        end
        if(dev_regs[8] !== 32'd80) begin
            $display("[%0t] ERROR: DMA32 fixed last %h", $time, dev_regs[8]);
            errors = errors + 1;
        end
        csr_write(8'd0, 32'd2);

        // 5) DMA32 mode2: device 0x428 -> memory 0x0A0, 4 words
        dev_regs[10] = 32'd101;
        dev_regs[11] = 32'd202;
        dev_regs[12] = 32'd303;
        dev_regs[13] = 32'd404;
        mem[10] = 128'd0;
        inst_write(mk_m(5'd2, 3'd2, 18'd1064, 18'd160, 13'd3, 7'd0));
        inst_write(mk_i(5'd5, 3'd0, 18'd0, 32'd0, 6'd0));
        wait_done(ok);
        if(mem[10] !== {32'd404, 32'd303, 32'd202, 32'd101}) begin
            $display("[%0t] ERROR: DMA32 dev->mem got %h", $time, mem[10]);
            errors = errors + 1;
        end
        csr_write(8'd0, 32'd2);

        // 6) WAIT_EVT: mask bit0, stall until evt[0]
        evt = 16'd0;
        inst_write(mk_i(5'd4, 3'd0, 18'd0, 32'd1, 6'd0));
        inst_write(mk_i(5'd5, 3'd0, 18'd0, 32'd0, 6'd0));
        repeat(10) @(posedge clk);
        csr_read(8'd4, stat);
        if(stat[1] !== 1'b1 || stat[0] !== 1'b0) begin
            $display("[%0t] ERROR: WAIT_EVT not stalled, status=%h", $time, stat);
            errors = errors + 1;
        end
        @(negedge clk);
        evt = 16'd1;
        wait_done(ok);
        @(negedge clk);
        evt = 16'd0;
        csr_write(8'd0, 32'd2);

        if(errors == 0) $display("=== SCHEDUNIT ALL PASS ===");
        else $display("=== SCHEDUNIT FAIL: %0d ===", errors);
        $finish;
    end

    initial begin
        #2000000;
        $display("WATCHDOG TIMEOUT");
        $finish;
    end
endmodule
