`timescale 1ns / 1ps

module npu_sched_decoder(
    input clk, rst,
    // ==================== upstream: instruction FIFO ====================
    input [63:0] instr,
    input instr_empty,
    input flush,
    // ==================== event input ====================
    input [15:0] evt,
    // ==================== uop response from DMA ====================
    input uop_ready,
    input uop_done,
    // ==================== FIFO pop ====================
    output reg instr_pop,
    // ==================== uop request to DMA ====================
    output reg uop_valid,
    output reg [2:0] uop_op,
    output reg [2:0] uop_mode,
    output reg [17:0] uop_src,
    output reg [17:0] uop_dst,
    output reg [12:0] uop_len,
    output reg [31:0] uop_imm,
    // ==================== status to CSR ====================
    output reg done_set,
    output reg busy
    );

    localparam ST_IDLE = 2'd0;
    localparam ST_UOP_REQ = 2'd1;
    localparam ST_UOP_WAIT = 2'd2;
    localparam ST_WAIT = 2'd3;

    localparam OP_NOP = 5'd0;
    localparam OP_DMA128 = 5'd1;
    localparam OP_DMA32 = 5'd2;
    localparam OP_REG_W = 5'd3;
    localparam OP_WAIT_EVT = 5'd4;
    localparam OP_END = 5'd5;
    localparam OP_PACK4 = 5'd6;

    localparam UOP_DMA128 = 3'd1;
    localparam UOP_DMA32 = 3'd2;
    localparam UOP_REG_W = 3'd3;
    localparam UOP_PACK4 = 3'd4;

    reg [1:0] state;
    reg [15:0] wait_mask;

    always @(*) begin
        if(rst) begin
            instr_pop = 1'b0;
            busy = 1'b0;
        end
        else begin
            instr_pop = (state == ST_IDLE) && !instr_empty && !flush;
            busy = (state != ST_IDLE) || (!instr_empty && !flush);
        end
    end

    always @(posedge clk) begin
        if(rst) begin
            state <= ST_IDLE;
            uop_valid <= 1'b0;
            uop_op <= 3'd0;
            uop_mode <= 3'd0;
            uop_src <= 18'd0;
            uop_dst <= 18'd0;
            uop_len <= 13'd0;
            uop_imm <= 32'd0;
            done_set <= 1'b0;
            wait_mask <= 16'd0;
        end
        else if(flush) begin
            state <= ST_IDLE;
            uop_valid <= 1'b0;
            done_set <= 1'b0;
            wait_mask <= 16'd0;
        end
        else begin
            done_set <= 1'b0;

            case(state)
                ST_IDLE: begin
                    uop_valid <= 1'b0;
                    if(!instr_empty) begin
                        case(instr[63:59])
                            OP_DMA128: begin
                                uop_op <= UOP_DMA128;
                                uop_mode <= instr[58:56];
                                uop_src <= instr[55:38];
                                uop_dst <= instr[37:20];
                                uop_len <= instr[19:7];
                                uop_imm <= 32'd0;
                                uop_valid <= 1'b1;
                                state <= ST_UOP_REQ;
                            end
                            OP_DMA32: begin
                                uop_op <= UOP_DMA32;
                                uop_mode <= instr[58:56];
                                uop_src <= instr[55:38];
                                uop_dst <= instr[37:20];
                                uop_len <= instr[19:7];
                                uop_imm <= 32'd0;
                                uop_valid <= 1'b1;
                                state <= ST_UOP_REQ;
                            end
                            OP_PACK4: begin
                                uop_op <= UOP_PACK4;
                                uop_mode <= instr[58:56];
                                uop_src <= instr[55:38];
                                uop_dst <= instr[37:20];
                                uop_len <= instr[19:7];
                                uop_imm <= 32'd0;
                                uop_valid <= 1'b1;
                                state <= ST_UOP_REQ;
                            end
                            OP_REG_W: begin
                                uop_op <= UOP_REG_W;
                                uop_mode <= instr[58:56];
                                uop_src <= 18'd0;
                                uop_dst <= instr[55:38];
                                uop_len <= 13'd0;
                                uop_imm <= instr[37:6];
                                uop_valid <= 1'b1;
                                state <= ST_UOP_REQ;
                            end
                            OP_WAIT_EVT: begin
                                wait_mask <= instr[21:6];
                                state <= ST_WAIT;
                            end
                            OP_END: begin
                                done_set <= 1'b1;
                            end
                            default: begin
                                // NOP or reserved opcode: consume and ignore
                            end
                        endcase
                    end
                end
                ST_UOP_REQ: begin
                    if(uop_ready) begin
                        uop_valid <= 1'b0;
                        state <= ST_UOP_WAIT;
                    end
                end
                ST_UOP_WAIT: begin
                    if(uop_done) begin
                        state <= ST_IDLE;
                    end
                end
                ST_WAIT: begin
                    if((evt & wait_mask) != 16'd0) begin
                        state <= ST_IDLE;
                    end
                end
                default: begin
                    state <= ST_IDLE;
                end
            endcase
        end
    end
endmodule
