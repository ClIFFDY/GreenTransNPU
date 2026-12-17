`timescale 1ns / 1ps

module npu_sched_alu(
    // ==================== decoded instruction operands ====================
    input [4:0] op,
    input [31:0] rs1_val,
    input [31:0] rs2_val,
    input [31:0] imm,
    input [9:0] dec_pc,
    input [9:0] live_pc,
    input hold_pc,
    // ==================== results ====================
    output reg [31:0] result,
    output reg [9:0] next_pc,
    output reg redirect
    );

    localparam OP_NOP = 5'd0;
    localparam OP_DMA128 = 5'd1;
    localparam OP_DMA32 = 5'd2;
    localparam OP_REG_W = 5'd3;
    localparam OP_WAIT_EVT = 5'd4;
    localparam OP_END = 5'd5;
    localparam OP_PACK4 = 5'd6;
    localparam OP_ADDI = 5'd7;
    localparam OP_ADD = 5'd8;
    localparam OP_SUB = 5'd9;
    localparam OP_AND = 5'd10;
    localparam OP_OR = 5'd11;
    localparam OP_XOR = 5'd12;
    localparam OP_SLL = 5'd13;
    localparam OP_SRL = 5'd14;
    localparam OP_SRA = 5'd15;
    localparam OP_SLT = 5'd16;
    localparam OP_SLTU = 5'd17;
    localparam OP_BEQ = 5'd18;
    localparam OP_BNE = 5'd19;
    localparam OP_BLT = 5'd20;
    localparam OP_BGE = 5'd21;
    localparam OP_BLTU = 5'd22;
    localparam OP_BGEU = 5'd23;
    localparam OP_JAL = 5'd24;

    reg branch_taken;

    always @(*) begin
        result = 32'd0;
        branch_taken = 1'b0;

        case(op)
            OP_ADDI: begin
                result = rs1_val + imm;
            end
            OP_ADD: begin
                result = rs1_val + rs2_val;
            end
            OP_SUB: begin
                result = rs1_val - rs2_val;
            end
            OP_AND: begin
                result = rs1_val & rs2_val;
            end
            OP_OR: begin
                result = rs1_val | rs2_val;
            end
            OP_XOR: begin
                result = rs1_val ^ rs2_val;
            end
            OP_SLL: begin
                result = rs1_val << rs2_val[4:0];
            end
            OP_SRL: begin
                result = rs1_val >> rs2_val[4:0];
            end
            OP_SRA: begin
                result = $signed(rs1_val) >>> rs2_val[4:0];
            end
            OP_SLT: begin
                if($signed(rs1_val) < $signed(rs2_val)) begin
                    result = 32'd1;
                end
                else begin
                    result = 32'd0;
                end
            end
            OP_SLTU: begin
                if(rs1_val < rs2_val) begin
                    result = 32'd1;
                end
                else begin
                    result = 32'd0;
                end
            end
            OP_BEQ: begin
                branch_taken = (rs1_val == rs2_val);
            end
            OP_BNE: begin
                branch_taken = (rs1_val != rs2_val);
            end
            OP_BLT: begin
                branch_taken = ($signed(rs1_val) < $signed(rs2_val));
            end
            OP_BGE: begin
                branch_taken = ($signed(rs1_val) >= $signed(rs2_val));
            end
            OP_BLTU: begin
                branch_taken = (rs1_val < rs2_val);
            end
            OP_BGEU: begin
                branch_taken = (rs1_val >= rs2_val);
            end
            OP_JAL: begin
                result = {22'd0, dec_pc + 10'd1};
                branch_taken = 1'b1;
            end
            default: begin
            end
        endcase

        redirect = branch_taken;
        if(hold_pc) begin
            next_pc = live_pc;
        end
        else if(branch_taken) begin
            next_pc = dec_pc + imm[9:0];
        end
        else begin
            next_pc = live_pc + 10'd1;
        end
    end
endmodule
