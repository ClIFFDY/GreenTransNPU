`timescale 1ns / 1ps

module npu_sched_isa_tb;

    reg clk;
    reg rst;
    reg bus_req_valid;
    reg bus_we;
    reg [11:0] bus_addr;
    reg [3:0] bus_wstrb;
    reg [31:0] bus_wdata;
    reg bus_rready;
    wire bus_req_ready;
    wire bus_rvalid;
    wire [31:0] bus_rdata;
    reg [15:0] evt;
    wire m_req_valid;
    wire m_we;
    wire [19:0] m_addr;
    wire [15:0] m_wstrb;
    wire [127:0] m_wdata;
    wire m_rready;

    reg m_req_ready;
    reg m_rvalid;
    reg [127:0] m_rdata;
    reg [127:0] mem [0:16383];
    reg [31:0] wr_count;
    reg [127:0] last_wr_data;
    integer mi;
    integer errors;
    reg [31:0] status;
    integer poll;

    npu_schedunit_top dut(
        .clk(clk),
        .rst(rst),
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

    initial begin
        clk = 1'b0;
        forever #5 clk = ~clk;
    end

    always @(*) begin
        m_req_ready = !m_rvalid;
    end

    always @(posedge clk) begin
        if(rst) begin
            m_rvalid <= 1'b0;
            m_rdata <= 128'd0;
            wr_count <= 32'd0;
            last_wr_data <= 128'd0;
        end
        else begin
            if(m_rvalid && m_rready) begin
                m_rvalid <= 1'b0;
            end
            if(m_req_valid && m_req_ready) begin
                if(m_we) begin
                    wr_count <= wr_count + 32'd1;
                    last_wr_data <= m_wdata;
                    for(mi = 0; mi < 16; mi = mi + 1) begin
                        if(m_wstrb[mi]) begin
                            mem[m_addr[17:4]][mi*8 +: 8] <= m_wdata[mi*8 +: 8];
                        end
                    end
                end
                else begin
                    m_rdata <= mem[m_addr[17:4]];
                    m_rvalid <= 1'b1;
                end
            end
        end
    end

    function [63:0] enc_alu_i;
        input [4:0] op;
        input [2:0] rd;
        input [2:0] rs1;
        input [31:0] imm;
        begin
            enc_alu_i = {op, rd, rs1, 3'd0, imm, 18'd0};
        end
    endfunction

    function [63:0] enc_alu_r;
        input [4:0] op;
        input [2:0] rd;
        input [2:0] rs1;
        input [2:0] rs2;
        begin
            enc_alu_r = {op, rd, rs1, rs2, 32'd0, 18'd0};
        end
    endfunction

    function [63:0] enc_branch;
        input [4:0] op;
        input [2:0] rs1;
        input [2:0] rs2;
        input [31:0] off;
        begin
            enc_branch = {op, 3'd0, rs1, rs2, off, 18'd0};
        end
    endfunction

    function [63:0] enc_jal;
        input [2:0] rd;
        input [31:0] off;
        begin
            enc_jal = {5'd24, rd, 3'd0, 3'd0, off, 18'd0};
        end
    endfunction

    function [63:0] enc_m;
        input [4:0] op;
        input [2:0] mode;
        input [17:0] src;
        input [17:0] dst;
        input [12:0] len;
        input [6:0] aux;
        begin
            enc_m = {op, mode, src, dst, len, aux};
        end
    endfunction

    function [63:0] enc_i;
        input [4:0] op;
        input [2:0] mode;
        input [17:0] addr;
        input [31:0] imm;
        input [5:0] aux;
        begin
            enc_i = {op, mode, addr, imm, aux};
        end
    endfunction

    function [127:0] make_row;
        input [7:0] base;
        integer k;
        begin
            for(k = 0; k < 16; k = k + 1) begin
                make_row[k*8 +: 8] = base + k[7:0];
            end
        end
    endfunction

    function [127:0] pack_word;
        input integer n;
        integer q;
        integer col;
        reg [7:0] b0;
        reg [7:0] b1;
        reg [7:0] b2;
        reg [7:0] b3;
        begin
            pack_word = 128'd0;
            for(q = 0; q < 4; q = q + 1) begin
                col = n*4 + q;
                b0 = 8'h10 + col[7:0];
                b1 = 8'h20 + col[7:0];
                b2 = 8'h30 + col[7:0];
                b3 = 8'h40 + col[7:0];
                pack_word[32*q +: 32] = {b3, b2, b1, b0};
            end
        end
    endfunction

    task check32;
        input [8*24-1:0] name;
        input [31:0] got;
        input [31:0] exp;
        begin
            if(got !== exp) begin
                $display("FAIL %0s got=%08x exp=%08x", name, got, exp);
                errors = errors + 1;
            end
        end
    endtask

    task check128;
        input [8*24-1:0] name;
        input [127:0] got;
        input [127:0] exp;
        begin
            if(got !== exp) begin
                $display("FAIL %0s got=%032x exp=%032x", name, got, exp);
                errors = errors + 1;
            end
        end
    endtask

    task bus_write;
        input [11:0] addr;
        input [31:0] data;
        begin
            @(negedge clk);
            bus_req_valid = 1'b1;
            bus_we = 1'b1;
            bus_addr = addr;
            bus_wstrb = 4'hF;
            bus_wdata = data;
            bus_rready = 1'b1;
            while(!bus_req_ready) begin
                @(negedge clk);
            end
            @(negedge clk);
            bus_req_valid = 1'b0;
            bus_we = 1'b0;
        end
    endtask

    task bus_read;
        input [11:0] addr;
        output [31:0] data;
        begin
            @(negedge clk);
            bus_req_valid = 1'b1;
            bus_we = 1'b0;
            bus_addr = addr;
            bus_wstrb = 4'd0;
            bus_rready = 1'b0;
            while(!bus_req_ready) begin
                @(negedge clk);
            end
            @(negedge clk);
            bus_req_valid = 1'b0;
            bus_rready = 1'b1;
            data = bus_rdata;
            @(negedge clk);
            bus_rready = 1'b0;
        end
    endtask

    task inst_write64;
        input [7:0] idx;
        input [63:0] instr;
        begin
            bus_write({1'b0, idx, 3'b000}, instr[31:0]);
            bus_write({1'b0, idx, 3'b100}, instr[63:32]);
        end
    endtask

    task do_reset;
        begin
            rst = 1'b1;
            bus_req_valid = 1'b0;
            bus_we = 1'b0;
            bus_addr = 12'd0;
            bus_wstrb = 4'd0;
            bus_wdata = 32'd0;
            bus_rready = 1'b0;
            evt = 16'd0;
            repeat(3) @(negedge clk);
            rst = 1'b0;
            @(negedge clk);
        end
    endtask

    task wait_done;
        begin
            status = 32'd0;
            poll = 0;
            while(((status & 32'd1) == 32'd0) && (poll < 2000)) begin
                bus_read(12'd2052, status);
                poll = poll + 1;
            end
            if((status & 32'd1) == 32'd0) begin
                $display("FAIL timeout waiting for done status=%08x", status);
                errors = errors + 1;
            end
        end
    endtask

    task start_core;
        input [31:0] stride;
        begin
            bus_write(12'd2060, 32'd0);
            bus_write(12'd2056, stride);
            bus_write(12'd2048, 32'd1);
        end
    endtask

    initial begin
        errors = 0;
        rst = 1'b1;
        bus_req_valid = 1'b0;
        bus_we = 1'b0;
        bus_addr = 12'd0;
        bus_wstrb = 4'd0;
        bus_wdata = 32'd0;
        bus_rready = 1'b0;
        evt = 16'd0;

        // ==================== Phase 1: ALU arithmetic ====================
        do_reset;
        inst_write64(8'd0, enc_alu_i(5'd7, 3'd1, 3'd0, 32'd10));
        inst_write64(8'd1, enc_alu_i(5'd7, 3'd2, 3'd0, 32'd2));
        inst_write64(8'd2, enc_alu_r(5'd8, 3'd3, 3'd1, 3'd2));
        inst_write64(8'd3, enc_alu_r(5'd9, 3'd4, 3'd3, 3'd1));
        inst_write64(8'd4, enc_alu_r(5'd10, 3'd5, 3'd1, 3'd2));
        inst_write64(8'd5, enc_alu_r(5'd11, 3'd6, 3'd1, 3'd2));
        inst_write64(8'd6, enc_alu_r(5'd12, 3'd7, 3'd1, 3'd2));
        inst_write64(8'd7, enc_alu_i(5'd7, 3'd1, 3'd0, 32'h12345678));
        inst_write64(8'd8, {5'd5, 59'd0});
        start_core(32'd0);
        wait_done;
        check32("p1.r0", dut.u_regfile.regs[0], 32'd0);
        check32("p1.r1", dut.u_regfile.regs[1], 32'h12345678);
        check32("p1.r2", dut.u_regfile.regs[2], 32'd2);
        check32("p1.r3", dut.u_regfile.regs[3], 32'd12);
        check32("p1.r4", dut.u_regfile.regs[4], 32'd2);
        check32("p1.r5", dut.u_regfile.regs[5], 32'd2);
        check32("p1.r6", dut.u_regfile.regs[6], 32'd10);
        check32("p1.r7", dut.u_regfile.regs[7], 32'd8);

        // ==================== Phase 2: shift and compare ====================
        do_reset;
        inst_write64(8'd0, enc_alu_i(5'd7, 3'd1, 3'd0, 32'd10));
        inst_write64(8'd1, enc_alu_i(5'd7, 3'd2, 3'd0, 32'd2));
        inst_write64(8'd2, enc_alu_r(5'd13, 3'd3, 3'd1, 3'd2));
        inst_write64(8'd3, enc_alu_r(5'd14, 3'd4, 3'd3, 3'd2));
        inst_write64(8'd4, enc_alu_i(5'd7, 3'd5, 3'd0, 32'hFFFFFFF8));
        inst_write64(8'd5, enc_alu_r(5'd15, 3'd6, 3'd5, 3'd2));
        inst_write64(8'd6, enc_alu_r(5'd16, 3'd7, 3'd5, 3'd0));
        inst_write64(8'd7, enc_alu_r(5'd17, 3'd1, 3'd5, 3'd0));
        inst_write64(8'd8, {5'd5, 59'd0});
        start_core(32'd0);
        wait_done;
        check32("p2.r1", dut.u_regfile.regs[1], 32'd0);
        check32("p2.r3", dut.u_regfile.regs[3], 32'd40);
        check32("p2.r4", dut.u_regfile.regs[4], 32'd10);
        check32("p2.r6", dut.u_regfile.regs[6], 32'hFFFFFFFE);
        check32("p2.r7", dut.u_regfile.regs[7], 32'd1);

        // ==================== Phase 3: loop, branch and JAL ====================
        do_reset;
        inst_write64(8'd0, enc_alu_i(5'd7, 3'd1, 3'd0, 32'd0));
        inst_write64(8'd1, enc_alu_i(5'd7, 3'd2, 3'd0, 32'd5));
        inst_write64(8'd2, enc_alu_r(5'd8, 3'd1, 3'd1, 3'd2));
        inst_write64(8'd3, enc_alu_i(5'd7, 3'd2, 3'd2, 32'hFFFFFFFF));
        inst_write64(8'd4, enc_branch(5'd19, 3'd2, 3'd0, 32'hFFFFFFFE));
        inst_write64(8'd5, enc_alu_r(5'd8, 3'd3, 3'd1, 3'd0));
        inst_write64(8'd6, enc_jal(3'd4, 32'd2));
        inst_write64(8'd7, enc_alu_i(5'd7, 3'd5, 3'd0, 32'd99));
        inst_write64(8'd8, {5'd5, 59'd0});
        start_core(32'd0);
        wait_done;
        check32("p3.r1", dut.u_regfile.regs[1], 32'd15);
        check32("p3.r3", dut.u_regfile.regs[3], 32'd15);
        check32("p3.r4", dut.u_regfile.regs[4], 32'd7);
        check32("p3.r5", dut.u_regfile.regs[5], 32'd0);

        // ==================== Phase 4: all branch conditions ====================
        do_reset;
        inst_write64(8'd0, enc_alu_i(5'd7, 3'd1, 3'd0, 32'hFFFFFFFF));
        inst_write64(8'd1, enc_alu_i(5'd7, 3'd2, 3'd0, 32'd1));
        inst_write64(8'd2, enc_branch(5'd18, 3'd1, 3'd2, 32'd2));
        inst_write64(8'd3, enc_branch(5'd20, 3'd1, 3'd2, 32'd2));
        inst_write64(8'd4, enc_alu_i(5'd7, 3'd3, 3'd0, 32'd1));
        inst_write64(8'd5, enc_branch(5'd21, 3'd2, 3'd1, 32'd2));
        inst_write64(8'd6, enc_alu_i(5'd7, 3'd3, 3'd0, 32'd2));
        inst_write64(8'd7, enc_branch(5'd22, 3'd1, 3'd2, 32'd2));
        inst_write64(8'd8, enc_alu_i(5'd7, 3'd4, 3'd0, 32'd1));
        inst_write64(8'd9, enc_branch(5'd23, 3'd1, 3'd2, 32'd2));
        inst_write64(8'd10, enc_alu_i(5'd7, 3'd3, 3'd0, 32'd3));
        inst_write64(8'd11, enc_branch(5'd19, 3'd2, 3'd1, 32'd2));
        inst_write64(8'd12, enc_alu_i(5'd7, 3'd3, 3'd0, 32'd4));
        inst_write64(8'd13, {5'd5, 59'd0});
        start_core(32'd0);
        wait_done;
        check32("p4.r3", dut.u_regfile.regs[3], 32'd0);
        check32("p4.r4", dut.u_regfile.regs[4], 32'd1);

        // ==================== Phase 5: WAIT_EVT ====================
        do_reset;
        inst_write64(8'd0, enc_alu_i(5'd7, 3'd1, 3'd0, 32'd1));
        inst_write64(8'd1, enc_i(5'd4, 3'd0, 18'd0, 32'd1, 6'd0));
        inst_write64(8'd2, enc_alu_i(5'd7, 3'd2, 3'd0, 32'd2));
        inst_write64(8'd3, {5'd5, 59'd0});
        start_core(32'd0);
        repeat(12) @(negedge clk);
        bus_read(12'd2052, status);
        check32("p5.busy", status & 32'd2, 32'd2);
        check32("p5.wait_r2", dut.u_regfile.regs[2], 32'd0);
        check32("p5.wait_pc", {28'd0, dut.u_pc.pc}, 32'd2);
        evt = 16'd1;
        wait_done;
        check32("p5.r1", dut.u_regfile.regs[1], 32'd1);
        check32("p5.r2", dut.u_regfile.regs[2], 32'd2);
        evt = 16'd0;

        // ==================== Phase 6: DMA128 immediate ====================
        do_reset;
        mem[20'h0002] = 128'h11112222333344445555666677778888;
        inst_write64(8'd0, enc_m(5'd1, 3'd0, 18'h00020, 18'h00030, 13'd0, 7'd0));
        inst_write64(8'd1, {5'd5, 59'd0});
        start_core(32'd0);
        wait_done;
        check128("p6.mem", mem[20'h0003], 128'h11112222333344445555666677778888);

        // ==================== Phase 7: DMA128 register operands ====================
        do_reset;
        mem[20'h0004] = 128'hAAAABBBBCCCCDDDDEEEEFFFF00001111;
        mem[20'h0005] = 128'h0123456789ABCDEF0011223344556677;
        inst_write64(8'd0, enc_alu_i(5'd7, 3'd1, 3'd0, 32'd64));
        inst_write64(8'd1, enc_alu_i(5'd7, 3'd2, 3'd0, 32'd128));
        inst_write64(8'd2, enc_alu_i(5'd7, 3'd3, 3'd0, 32'd1));
        inst_write64(8'd3, enc_m(5'd1, 3'd0, 18'd1, 18'd2, 13'd3, 7'd7));
        inst_write64(8'd4, {5'd5, 59'd0});
        start_core(32'd0);
        wait_done;
        check128("p7.mem0", mem[20'h0008], 128'hAAAABBBBCCCCDDDDEEEEFFFF00001111);
        check128("p7.mem1", mem[20'h0009], 128'h0123456789ABCDEF0011223344556677);

        // ==================== Phase 8: REG_W immediate and register ====================
        do_reset;
        inst_write64(8'd0, enc_alu_i(5'd7, 3'd4, 3'd0, 32'h00001234));
        inst_write64(8'd1, enc_alu_i(5'd7, 3'd5, 3'd0, 32'h00005678));
        inst_write64(8'd2, enc_alu_i(5'd7, 3'd6, 3'd0, 32'h00020008));
        inst_write64(8'd3, enc_i(5'd3, 3'd0, 18'h20008, 32'd4, 6'd1));
        inst_write64(8'd4, enc_i(5'd3, 3'd0, 18'd6, 32'd5, 6'd3));
        inst_write64(8'd5, {5'd5, 59'd0});
        start_core(32'd0);
        wait_done;
        check32("p8.regw", mem[20'h2000][31:0], 32'h00005678);
        check32("p8.wr_count", wr_count, 32'd2);

        // ==================== Phase 9: PACK4 mode 1 ====================
        do_reset;
        mem[20'h0010] = make_row(8'h10);
        mem[20'h0011] = make_row(8'h20);
        mem[20'h0012] = make_row(8'h30);
        mem[20'h0013] = make_row(8'h40);
        inst_write64(8'd0, enc_m(5'd6, 3'd1, 18'h00100, 18'h00400, 13'd15, 7'd0));
        inst_write64(8'd1, {5'd5, 59'd0});
        start_core(32'd16);
        wait_done;
        check128("p9.out0", mem[20'h0040], pack_word(0));
        check128("p9.out1", mem[20'h0041], pack_word(1));
        check128("p9.out2", mem[20'h0042], pack_word(2));
        check128("p9.out3", mem[20'h0043], pack_word(3));
        bus_read(12'd2056, status);
        check32("p9.stride", status, 32'd16);

        // ==================== Phase 10: DMA32 mode0 ====================
        do_reset;
        mem[20'h0008] = 128'hCAFEBABE123456789ABCDEF00F1E2D3C;
        inst_write64(8'd0, enc_m(5'd2, 3'd0, 18'h00080, 18'h20040, 13'd3, 7'd0));
        inst_write64(8'd1, {5'd5, 59'd0});
        start_core(32'd0);
        wait_done;
        check32("p10.wr_count", wr_count, 32'd4);
        check32("p10.last", last_wr_data[31:0], 32'hCAFEBABE);

        if(errors == 0) begin
            $display("PASS: npu_sched_isa_tb all phases");
        end
        else begin
            $display("FAIL: npu_sched_isa_tb errors=%0d", errors);
        end
        $finish;
    end
endmodule
