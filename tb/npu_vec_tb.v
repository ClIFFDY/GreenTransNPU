`timescale 1ns / 1ps

module npu_vec_tb;
    reg clk = 0;
    reg rst = 1;
    always #5 clk = ~clk;

    reg bus_req_valid = 0;
    reg bus_rready = 0;
    reg bus_we = 0;
    reg [11:0] bus_addr = 0;
    reg [15:0] bus_wstrb = 0;
    reg [127:0] bus_wdata = 0;
    wire bus_req_ready;
    wire bus_rvalid;
    wire [127:0] bus_rdata;
    wire irq;

    npu_vec_top dut(
        .clk(clk), .rst(rst),
        .bus_req_valid(bus_req_valid),
        .bus_rready(bus_rready),
        .bus_we(bus_we),
        .bus_addr(bus_addr),
        .bus_wstrb(bus_wstrb),
        .bus_wdata(bus_wdata),
        .bus_req_ready(bus_req_ready),
        .bus_rvalid(bus_rvalid),
        .bus_rdata(bus_rdata),
        .irq(irq)
        );

    localparam A_Q_IN = 12'd0;
    localparam A_H_RES = 12'd128;
    localparam A_GAMMA = 12'd384;
    localparam A_BETA = 12'd640;
    localparam A_H_OUT = 12'd896;
    localparam A_Q_OUT = 12'd1152;
    localparam A_SHIFT_CFG = 12'd1280;
    localparam A_CTRL = 12'd1296;
    localparam A_STATUS = 12'd1312;

    task bus_write;
        input [11:0] addr;
        input [127:0] data;
        begin
            @(negedge clk);
            bus_req_valid = 1'd1;
            bus_we = 1'd1;
            bus_addr = addr;
            bus_wstrb = 16'b1111111111111111;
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
            bus_wstrb = 16'd0;
        end
    endtask

    task bus_read;
        input [11:0] addr;
        output [127:0] data;
        begin
            @(negedge clk);
            bus_req_valid = 1'd1;
            bus_we = 1'd0;
            bus_addr = addr;
            bus_wstrb = 16'd0;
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

    integer errors = 0;
    integer i;
    integer w;
    integer timeout;
    reg [127:0] rd;
    reg [127:0] qword;
    reg [127:0] gamma_word;
    reg [31:0] st;

    initial begin
        qword = 128'd0;
        qword[7:0] = 8'd16;
        qword[15:8] = 8'd240;
        gamma_word = 128'd0;
        for(i = 0; i < 8; i = i + 1) begin
            gamma_word[16*i +: 16] = 16'sd512;
        end

        repeat(3) @(posedge clk);
        @(negedge clk);
        rst = 1'd0;

        // Q_IN word 0: element0=+16, element1=-16, others zero.
        bus_write(A_Q_IN, qword);
        for(w = 1; w < 8; w = w + 1) begin
            bus_write(A_Q_IN + w*16, 128'd0);
        end
        // H_RES all zero.
        for(w = 0; w < 16; w = w + 1) begin
            bus_write(A_H_RES + w*16, 128'd0);
        end
        // GAMMA all 0.5 (Q10 = 512).
        for(w = 0; w < 16; w = w + 1) begin
            bus_write(A_GAMMA + w*16, gamma_word);
        end
        // BETA all zero.
        for(w = 0; w < 16; w = w + 1) begin
            bus_write(A_BETA + w*16, 128'd0);
        end
        // a_in = 6, b_in = 6.
        bus_write(A_SHIFT_CFG, 128'd102);
        // Start: res_en=1, a_en=1, b_en=1.
        bus_write(A_CTRL, 128'd7);

        // Poll STATUS until DONE (state=2).
        timeout = 0;
        st = 32'd0;
        while((st[1:0] != 2'd2) && (timeout < 300)) begin
            bus_read(A_STATUS, rd);
            st = rd[31:0];
            timeout = timeout + 1;
        end
        if(st[1:0] != 2'd2) begin
            $display("[%0t] ERROR: vector did not reach DONE, status=%0d", $time, st);
            errors = errors + 1;
        end
        if(irq !== 1'b1) begin
            $display("[%0t] ERROR: irq should be high in DONE", $time);
            errors = errors + 1;
        end

        // Read all 16 h_out words; check first word values.
        for(w = 0; w < 16; w = w + 1) begin
            bus_read(A_H_OUT + w*16, rd);
            if(w == 0) begin
                if(rd[15:0] !== 16'd4094) begin
                    $display("[%0t] ERROR: h_out lane0 got %h", $time, rd[15:0]);
                    errors = errors + 1;
                end
                if(rd[31:16] !== 16'hF002) begin
                    $display("[%0t] ERROR: h_out lane1 got %h", $time, rd[31:16]);
                    errors = errors + 1;
                end
            end
            else if(rd !== 128'd0) begin
                $display("[%0t] ERROR: h_out word %0d expected 0 got %h", $time, w, rd);
                errors = errors + 1;
            end
        end
        // Still DONE because q_out words not read yet.
        bus_read(A_STATUS, rd);
        if(rd[1:0] !== 2'd2) begin
            $display("[%0t] ERROR: state left DONE too early, status=%0d", $time, rd[1:0]);
            errors = errors + 1;
        end

        // Read all 8 q_out words; check first word values.
        for(w = 0; w < 8; w = w + 1) begin
            bus_read(A_Q_OUT + w*16, rd);
            if(w == 0) begin
                if(rd[15:0] !== 16'hC040) begin
                    $display("[%0t] ERROR: q_out slice0 got %h", $time, rd[15:0]);
                    errors = errors + 1;
                end
            end
            else if(rd !== 128'd0) begin
                $display("[%0t] ERROR: q_out word %0d expected 0 got %h", $time, w, rd);
                errors = errors + 1;
            end
        end

        // After all outputs read, state must be IDLE.
        bus_read(A_STATUS, rd);
        if(rd[1:0] !== 2'd0) begin
            $display("[%0t] ERROR: state not IDLE after all outputs read, status=%0d", $time, rd[1:0]);
            errors = errors + 1;
        end
        if(irq !== 1'b0) begin
            $display("[%0t] ERROR: irq should be low in IDLE", $time);
            errors = errors + 1;
        end


        // Softmax mode test: op=SOFTMAX (CTRL bit3=1), row_len=4, score_shift=7.
        qword = 128'd0;
        qword[7:0] = 8'd0;
        qword[15:8] = 8'b11111000;
        qword[23:16] = 8'b11110000;
        qword[31:24] = 8'b11111000;
        bus_write(A_Q_IN, qword);
        bus_write(A_SHIFT_CFG, 128'd1031); // a_in=7, b_in=0, row_len=4
        bus_write(A_CTRL, 128'd8);         // op=SOFTMAX
        timeout = 0;
        st = 32'd0;
        while((st[1:0] != 2'd2) && (timeout < 300)) begin
            bus_read(A_STATUS, rd);
            st = rd[31:0];
            timeout = timeout + 1;
        end
        if(st[1:0] != 2'd2) begin
            $display("[%0t] ERROR: softmax did not reach DONE, status=%0d", $time, st);
            errors = errors + 1;
        end
        bus_read(A_Q_OUT, rd);
        if(rd[7:0] !== 8'd69 || rd[15:8] !== 8'd25 ||
           rd[23:16] !== 8'd9 || rd[31:24] !== 8'd25) begin
            $display("[%0t] ERROR: softmax q_out got %h %h %h %h", $time,
                rd[7:0], rd[15:8], rd[23:16], rd[31:24]);
            errors = errors + 1;
        end
        bus_read(A_STATUS, rd);
        if(rd[1:0] !== 2'd0) begin
            $display("[%0t] ERROR: softmax state not IDLE after Q_OUT read, status=%0d", $time, rd[1:0]);
            errors = errors + 1;
        end
        if(irq !== 1'b0) begin
            $display("[%0t] ERROR: softmax irq should be low in IDLE", $time);
            errors = errors + 1;
        end

        if(errors == 0) $display("=== NPU VEC ALL PASS ===");
        else $display("=== NPU VEC FAIL: %0d ===", errors);
        $finish;
    end
endmodule
