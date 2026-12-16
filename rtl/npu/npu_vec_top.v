`timescale 1ns / 1ps

module npu_vec_top(
    input clk, rst,
    // ==================== npu_ubus slave port (128b, 12-bit local window) ====================
    input bus_req_valid,
    input bus_rready,
    input bus_we,
    input [11:0] bus_addr,
    input [15:0] bus_wstrb,
    input [127:0] bus_wdata,
    output reg bus_req_ready,
    output reg bus_rvalid,
    output reg [127:0] bus_rdata,
    // ==================== done event ====================
    output reg irq
    );

    // D=128 row MMIO map (byte addresses, 16-byte aligned):
    //   0x000..0x07F : Q_IN     (8 x 128b = 128 x int8)
    //   0x080..0x17F : H_RES    (16 x 128b = 128 x Q10)
    //   0x180..0x27F : GAMMA    (16 x 128b = 128 x Q10)
    //   0x280..0x37F : BETA     (16 x 128b = 128 x Q10)
    //   0x380..0x47F : H_OUT    (16 x 128b = 128 x Q10)
    //   0x480..0x4FF : Q_OUT    (8 x 128b = 128 x int8)
    //   0x500        : SHIFT_CFG (a_in/b_in/row_len)
    //   0x510        : CTRL (write start + flags[2:0])
    //   0x520        : STATUS ([1:0]=state)
    localparam W_Q_IN      = 8'd0;
    localparam W_H_RES     = 8'd8;
    localparam W_GAMMA     = 8'd24;
    localparam W_BETA      = 8'd40;
    localparam W_H_OUT     = 8'd56;
    localparam W_Q_OUT     = 8'd72;
    localparam W_SHIFT_CFG = 8'd80;
    localparam W_CTRL      = 8'd81;
    localparam W_STATUS    = 8'd82;

    localparam ST_IDLE = 2'd0;
    localparam ST_RUN  = 2'd1;
    localparam ST_DONE = 2'd2;

    localparam OP_LN     = 2'd0;
    localparam OP_SOFTMAX = 2'd1;

    // Parameter registers (one 64-bit slice = 8 int8 per entry for Q_IN).
    reg [63:0] q_in_r [0:15];
    reg [127:0] h_res_r [0:15];
    reg [127:0] gamma_r [0:15];
    reg [127:0] beta_r [0:15];
    reg [3:0] a_in_r;
    reg [3:0] b_in_r;
    reg [4:0] row_len_r;

    // Output registers (one 64-bit slice = 8 int8 per entry for Q_OUT).
    reg [127:0] h_out_r [0:15];
    reg [63:0] q_out_r [0:15];

    // Output read tracking masks (all 16 h_out words and all 8 q_out words).
    reg [15:0] hout_rd_mask;
    reg [7:0] qout_rd_mask;

    // Connections to ctrl / layernorm / softmax.
    wire [1:0] ctrl_state;
    wire [1:0] ctrl_op;
    wire [2:0] ctrl_flags;
    wire ctrl_calc_start;
    wire ln_done;
    wire [3:0] ln_mem_slice;
    wire ln_h_out_we;
    wire [3:0] ln_h_out_idx;
    wire [127:0] ln_h_out_data;
    wire ln_q_out_we;
    wire [3:0] ln_q_out_idx;
    wire [63:0] ln_q_out_data;
    wire sf_done;
    wire [127:0] sf_row;

    // Slice data muxes for calc.
    reg [63:0] q_slice_c;
    reg [127:0] h_res_slice_c;
    reg [127:0] gamma_slice_c;
    reg [127:0] beta_slice_c;

    // Bus decode helpers.
    reg [7:0] wi;
    reg [2:0] qout_wi3;
    reg is_csr_addr;
    reg req_allowed;
    reg ctrl_we_i;
    reg rd_hout_event;
    reg rd_qout_event;
    reg [15:0] hout_rd_now;
    reg [7:0] qout_rd_now;
    reg out_read_done_i;
    reg ln_start_i;
    reg sf_start_i;
    reg calc_done_mux;
    integer ri;

    function [127:0] byte_merge;
        input [127:0] old_v;
        input [127:0] new_v;
        input [15:0] strb;
        integer b;
        begin
            byte_merge = old_v;
            for(b = 0; b < 16; b = b + 1) begin
                if(strb[b]) begin
                    byte_merge[b*8 +: 8] = new_v[b*8 +: 8];
                end
            end
        end
    endfunction

    function [63:0] byte_merge64;
        input [63:0] old_v;
        input [63:0] new_v;
        input [7:0] strb;
        integer b;
        begin
            byte_merge64 = old_v;
            for(b = 0; b < 8; b = b + 1) begin
                if(strb[b]) begin
                    byte_merge64[b*8 +: 8] = new_v[b*8 +: 8];
                end
            end
        end
    endfunction

    always @(*) begin
        wi = bus_addr[11:4];
        qout_wi3 = wi - W_Q_OUT;
        q_slice_c = q_in_r[ln_mem_slice];
        h_res_slice_c = h_res_r[ln_mem_slice];
        gamma_slice_c = gamma_r[ln_mem_slice];
        beta_slice_c = beta_r[ln_mem_slice];
        ln_start_i = ctrl_calc_start && (ctrl_op == OP_LN);
        sf_start_i = ctrl_calc_start && (ctrl_op == OP_SOFTMAX);
        if(ctrl_op == OP_SOFTMAX) begin
            calc_done_mux = sf_done;
        end
        else begin
            calc_done_mux = ln_done;
        end

        is_csr_addr = (wi == W_CTRL) || (wi == W_STATUS);
        case(ctrl_state)
            ST_IDLE: req_allowed = 1'b1;
            ST_RUN:  req_allowed = (!bus_we) && is_csr_addr;
            ST_DONE: req_allowed = !bus_we;
            default: req_allowed = 1'b0;
        endcase

        if(rst) begin
            bus_req_ready = 1'b0;
        end
        else if(req_allowed) begin
            bus_req_ready = (!bus_rvalid) || bus_rready;
        end
        else begin
            bus_req_ready = 1'b0;
        end

        ctrl_we_i = (ctrl_state == ST_IDLE) && bus_req_valid && bus_req_ready
                  && bus_we && (wi == W_CTRL);

        irq = (ctrl_state == ST_DONE);
    end

    // Output read events and completion masks.
    always @(*) begin
        rd_hout_event = (ctrl_state == ST_DONE) && bus_req_valid && bus_req_ready
                      && (!bus_we) && (wi >= W_H_OUT) && (wi < W_Q_OUT);
        rd_qout_event = (ctrl_state == ST_DONE) && bus_req_valid && bus_req_ready
                      && (!bus_we) && (wi >= W_Q_OUT) && (wi < W_SHIFT_CFG);

        hout_rd_now = 16'd0;
        if(rd_hout_event) begin
            hout_rd_now = 16'd1 << (wi - W_H_OUT);
        end
        qout_rd_now = 8'd0;
        if(rd_qout_event) begin
            qout_rd_now = 8'd1 << (wi - W_Q_OUT);
        end

        out_read_done_i = 1'b0;
        if(ctrl_state == ST_DONE) begin
            if(ctrl_op == OP_SOFTMAX) begin
                if((qout_rd_mask | qout_rd_now) & 8'b00000001) begin
                    out_read_done_i = 1'b1;
                end
            end
            else begin
                if(((hout_rd_mask | hout_rd_now) == 16'b1111111111111111) &&
                   ((qout_rd_mask | qout_rd_now) == 8'b11111111)) begin
                    out_read_done_i = 1'b1;
                end
            end
        end
    end

    always @(posedge clk) begin
        if(rst) begin
            for(ri = 0; ri < 16; ri = ri + 1) begin
                q_in_r[ri] <= 64'd0;
                h_res_r[ri] <= 128'd0;
                gamma_r[ri] <= 128'd0;
                beta_r[ri] <= 128'd0;
                h_out_r[ri] <= 128'd0;
                q_out_r[ri] <= 64'd0;
            end
            a_in_r <= 4'd0;
            b_in_r <= 4'd0;
            row_len_r <= 5'd16;
            hout_rd_mask <= 16'd0;
            qout_rd_mask <= 8'd0;
            bus_rvalid <= 1'b0;
            bus_rdata <= 128'd0;
        end
        else begin
            // Clear output read masks outside DONE.
            if(ctrl_state != ST_DONE) begin
                hout_rd_mask <= 16'd0;
                qout_rd_mask <= 8'd0;
            end
            else begin
                hout_rd_mask <= hout_rd_mask | hout_rd_now;
                qout_rd_mask <= qout_rd_mask | qout_rd_now;
            end

            // Internal calc writes to output buffers.
            if(ln_h_out_we) begin
                h_out_r[ln_h_out_idx] <= ln_h_out_data;
            end
            if(ln_q_out_we) begin
                q_out_r[ln_q_out_idx] <= ln_q_out_data;
            end
            if(sf_done) begin
                q_out_r[0] <= sf_row[63:0];
                q_out_r[1] <= sf_row[127:64];
            end

            // Read response path.
            if(bus_rvalid && bus_rready) begin
                bus_rvalid <= 1'b0;
            end
            if(bus_req_valid && bus_req_ready && !bus_we) begin
                if(wi < W_H_RES) begin
                    bus_rdata <= {q_in_r[{wi[2:0], 1'b1}], q_in_r[{wi[2:0], 1'b0}]};
                end
                else if(wi < W_GAMMA) begin
                    bus_rdata <= h_res_r[wi - W_H_RES];
                end
                else if(wi < W_BETA) begin
                    bus_rdata <= gamma_r[wi - W_GAMMA];
                end
                else if(wi < W_H_OUT) begin
                    bus_rdata <= beta_r[wi - W_BETA];
                end
                else if(wi < W_Q_OUT) begin
                    bus_rdata <= h_out_r[wi - W_H_OUT];
                end
                else if(wi < W_SHIFT_CFG) begin
                    bus_rdata <= {q_out_r[{qout_wi3, 1'b1}], q_out_r[{qout_wi3, 1'b0}]};
                end
                else if(wi == W_SHIFT_CFG) begin
                    bus_rdata <= {115'd0, row_len_r, b_in_r, a_in_r};
                end
                else if(wi == W_STATUS) begin
                    bus_rdata <= {126'd0, ctrl_state};
                end
                else begin
                    bus_rdata <= 128'd0;
                end
                bus_rvalid <= 1'b1;
            end

            // Register write path (accepted in IDLE only).
            if(bus_req_valid && bus_req_ready && bus_we) begin
                if(wi < W_H_RES) begin
                    q_in_r[{wi[2:0], 1'b0}] <= byte_merge64(q_in_r[{wi[2:0], 1'b0}], bus_wdata[63:0], bus_wstrb[7:0]);
                    q_in_r[{wi[2:0], 1'b1}] <= byte_merge64(q_in_r[{wi[2:0], 1'b1}], bus_wdata[127:64], bus_wstrb[15:8]);
                end
                else if(wi < W_GAMMA) begin
                    h_res_r[wi - W_H_RES] <= byte_merge(h_res_r[wi - W_H_RES], bus_wdata, bus_wstrb);
                end
                else if(wi < W_BETA) begin
                    gamma_r[wi - W_GAMMA] <= byte_merge(gamma_r[wi - W_GAMMA], bus_wdata, bus_wstrb);
                end
                else if(wi < W_H_OUT) begin
                    beta_r[wi - W_BETA] <= byte_merge(beta_r[wi - W_BETA], bus_wdata, bus_wstrb);
                end
                else if(wi == W_SHIFT_CFG) begin
                    if(bus_wstrb[0]) begin
                        a_in_r <= bus_wdata[3:0];
                        b_in_r <= bus_wdata[7:4];
                    end
                    if(bus_wstrb[1]) begin
                        row_len_r <= bus_wdata[12:8];
                    end
                end
            end
        end
    end

    npu_vec_ctrl u_ctrl(
        .clk(clk),
        .rst(rst),
        .ctrl_we(ctrl_we_i),
        .ctrl_wdata(bus_wdata),
        .calc_done(calc_done_mux),
        .out_read_done(out_read_done_i),
        .state(ctrl_state),
        .op(ctrl_op),
        .flags(ctrl_flags),
        .calc_start(ctrl_calc_start)
        );

    npu_vec_layernorm u_ln(
        .clk(clk),
        .rst(rst),
        .mem_slice(ln_mem_slice),
        .q_slice(q_slice_c),
        .h_res_slice(h_res_slice_c),
        .gamma_slice(gamma_slice_c),
        .beta_slice(beta_slice_c),
        .a_in(a_in_r),
        .b_in(b_in_r),
        .calc_start(ln_start_i),
        .res_en(ctrl_flags[0]),
        .a_en(ctrl_flags[1]),
        .b_en(ctrl_flags[2]),
        .h_out_we(ln_h_out_we),
        .h_out_idx(ln_h_out_idx),
        .h_out_data(ln_h_out_data),
        .q_out_we(ln_q_out_we),
        .q_out_idx(ln_q_out_idx),
        .q_out_data(ln_q_out_data),
        .calc_done(ln_done)
        );

    npu_vec_softmax u_softmax(
        .clk(clk),
        .rst(rst),
        .calc_start(sf_start_i),
        .score_in({q_in_r[1], q_in_r[0]}),
        .row_len(row_len_r),
        .score_shift(a_in_r),
        .out_row(sf_row),
        .calc_done(sf_done)
        );
endmodule
