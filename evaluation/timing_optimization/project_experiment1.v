
`default_nettype none

module tt_um_weight_cache (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);

    // Initial architecture: 4 lines x 32 data bits.
    // Precision: 00=INT2, 01=INT4, 10=INT8.

    localparam [2:0]
        OP_NOP    = 3'b000,
        OP_CONFIG = 3'b001,
        OP_LOAD   = 3'b010,
        OP_EXEC   = 3'b011,
        OP_READ   = 3'b100,
        OP_CLEAR  = 3'b101,
        OP_DIAG   = 3'b110;

    localparam [1:0]
        S_IDLE = 2'd0,
        S_REFILL = 2'd1,
        S_TURN = 2'd2,
        S_OUTPUT = 2'd3;

    wire [2:0] opcode = ui_in[7:5];
    wire [1:0] mode = ui_in[4:3];
    wire valid_cmd = ui_in[2];
    wire last_cmd = ui_in[1];
    wire start_cmd = ui_in[0];

    reg [31:0] data_mem [0:3];
    reg [5:0] tag_mem [0:3];
    reg [1:0] fmt_mem [0:3];
    reg [3:0] valid_mem;

    reg [8:0] address_reg;
    reg [4:0] weight_index;

    reg [1:0] state;
    reg [1:0] refill_count;
    reg [31:0] refill_buffer;
    reg [8:0] refill_address;
    reg [1:0] refill_mode;

    reg [7:0] result_reg;
    reg hit_reg;
    reg miss_reg;
    reg data_valid_reg;
    reg error_reg;
    reg done_reg;

    reg [7:0] output_reg;
    reg [7:0] selected_weight;
    reg [4:0] line_bit_offset [0:3];
    reg [7:0] line_extracted [0:3];
    reg [7:0] line_weight [0:3];
    integer j;

    reg [1:0] lookup_index;
    reg [5:0] lookup_tag;
    reg [1:0] lookup_mode;

    integer i;

    wire [1:0] address_index = address_reg[1:0];
    wire [5:0] address_tag = address_reg[7:2];

    wire ready = (state == S_IDLE);
    wire busy = (state == S_REFILL || state == S_TURN);
    wire output_active = (state == S_OUTPUT);

    assign uio_out = output_reg;
    assign uio_oe = output_active ? 8'hFF : 8'h00;

    assign uo_out = {
        1'b0,
        data_valid_reg,
        miss_reg,
        hit_reg,
        error_reg,
        done_reg,
        busy,
        ready
    };

    reg [4:0] bit_offset;
    reg [7:0] extracted_bits;

    always @(*) begin
        lookup_index = address_index;
        lookup_tag = address_tag;
        lookup_mode = fmt_mem[lookup_index];

        // Extract the requested weight independently from each cache line.
        for (j = 0; j < 4; j = j + 1) begin
            case (fmt_mem[j])
                2'b00:
                    line_bit_offset[j] = {weight_index[3:0], 1'b0};
                2'b01:
                    line_bit_offset[j] = {weight_index[2:0], 2'b00};
                2'b10:
                    line_bit_offset[j] = {weight_index[1:0], 3'b000};
                default:
                    line_bit_offset[j] = 5'd0;
            endcase

            line_extracted[j] =
                data_mem[j] >> line_bit_offset[j];

            case (fmt_mem[j])
                2'b00:
                    line_weight[j] =
                        {{6{line_extracted[j][1]}},
                         line_extracted[j][1:0]};
                2'b01:
                    line_weight[j] =
                        {{4{line_extracted[j][3]}},
                         line_extracted[j][3:0]};
                2'b10:
                    line_weight[j] = line_extracted[j];
                default:
                    line_weight[j] = 8'd0;
            endcase
        end

        // Select the already-extracted weight from the requested line.
        selected_weight = line_weight[lookup_index];
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid_mem <= 4'b0;
            address_reg <= 9'd0;
            weight_index <= 5'd0;
            state <= S_IDLE;
            refill_count <= 2'd0;
            refill_buffer <= 32'd0;
            refill_address <= 9'd0;
            refill_mode <= 2'b00;
            result_reg <= 8'd0;
            output_reg <= 8'd0;
            hit_reg <= 1'b0;
            miss_reg <= 1'b0;
            data_valid_reg <= 1'b0;
            error_reg <= 1'b0;
            done_reg <= 1'b0;

            for (i = 0; i < 4; i = i + 1) begin
                data_mem[i] <= 32'd0;
                tag_mem[i] <= 6'd0;
                fmt_mem[i] <= 2'b00;
            end
        end else if (ena) begin
            done_reg <= 1'b0;

            case (state)
                S_IDLE: begin
                    if (valid_cmd) begin
                        case (opcode)
                            OP_NOP: begin
                                // No operation.
                            end

                            OP_CONFIG: begin
                                if (start_cmd && !last_cmd) begin
                                    address_reg[7:0] <= uio_in;
                                end else if (last_cmd && !start_cmd) begin
                                    if (uio_in[7:1] == 0)
                                        address_reg[8] <= uio_in[0];
                                    else
                                        error_reg <= 1'b1;
                                end else if (!start_cmd && !last_cmd) begin
                                    if (uio_in[7:5] == 0)
                                        weight_index <= uio_in[4:0];
                                    else
                                        error_reg <= 1'b1;
                                end else begin
                                    error_reg <= 1'b1;
                                end
                            end

                            OP_LOAD: begin
                                if (start_cmd && !last_cmd &&
                                    mode != 2'b11) begin
                                    refill_address <= address_reg;
                                    refill_mode <= mode;
                                    refill_buffer <= {uio_in, 24'd0};
                                    refill_count <= 2'd1;
                                    state <= S_REFILL;
                                    data_valid_reg <= 1'b0;
                                end else begin
                                    error_reg <= 1'b1;
                                end
                            end

                            OP_EXEC: begin
                                if (start_cmd || last_cmd) begin
                                    error_reg <= 1'b1;
                                end else if (valid_mem[address_index] &&
                                    tag_mem[address_index] == address_tag) begin

                                    if ((lookup_mode == 2'b00 && weight_index < 16) ||
                                        (lookup_mode == 2'b01 &&
                                         weight_index < 8) ||
                                        (lookup_mode == 2'b10 &&
                                         weight_index < 4)) begin
                                        result_reg <= selected_weight;
                                        hit_reg <= 1'b1;
                                        miss_reg <= 1'b0;
                                        data_valid_reg <= 1'b1;
                                        done_reg <= 1'b1;
                                    end else begin
                                        error_reg <= 1'b1;
                                        data_valid_reg <= 1'b0;
                                    end
                                end else begin
                                    result_reg <= 8'd0;
                                    hit_reg <= 1'b0;
                                    miss_reg <= 1'b1;
                                    data_valid_reg <= 1'b0;
                                    done_reg <= 1'b1;
                                end
                            end

                            OP_READ: begin
                                if (!start_cmd && !last_cmd) begin
                                    output_reg <= result_reg;
                                    state <= S_TURN;
                                end else begin
                                    error_reg <= 1'b1;
                                end
                            end

                            OP_CLEAR: begin
                                if (start_cmd && !last_cmd) begin
                                    valid_mem <= 4'b0;
                                    hit_reg <= 1'b0;
                                    miss_reg <= 1'b0;
                                    data_valid_reg <= 1'b0;
                                    done_reg <= 1'b1;
                                end else if (!start_cmd && !last_cmd) begin
                                    error_reg <= 1'b0;
                                    done_reg <= 1'b1;
                                end else begin
                                    error_reg <= 1'b1;
                                end
                            end

                            OP_DIAG: begin
                                if (!start_cmd && !last_cmd) begin
                                    output_reg <= {
                                        4'd0,
                                        error_reg,
                                        miss_reg,
                                        hit_reg,
                                        data_valid_reg
                                    };
                                    state <= S_TURN;
                                end else begin
                                    error_reg <= 1'b1;
                                end
                            end

                            default: error_reg <= 1'b1;
                        endcase
                    end
                end

                S_REFILL: begin
                    if (valid_cmd && opcode == OP_LOAD &&
                        mode == refill_mode) begin

                        if (refill_count == 2'd3 && last_cmd &&
                            !start_cmd) begin

                            data_mem[refill_address[1:0]] <=
                                {uio_in, refill_buffer[31:8]};
                            tag_mem[refill_address[1:0]] <=
                                refill_address[7:2];
                            fmt_mem[refill_address[1:0]] <= refill_mode;
                            valid_mem[refill_address[1:0]] <= 1'b1;

                            state <= S_IDLE;
                            done_reg <= 1'b1;
                            refill_count <= 2'd0;

                        end else if (refill_count < 2'd3 &&
                                     !start_cmd && !last_cmd) begin
                            refill_buffer <=
                                {uio_in, refill_buffer[31:8]};
                            refill_count <= refill_count + 1'b1;
                        end else begin
                            error_reg <= 1'b1;
                            state <= S_IDLE;
                        end
                    end else begin
                        error_reg <= 1'b1;
                        state <= S_IDLE;
                    end
                end

                S_TURN: begin
                    state <= S_OUTPUT;
                end

                S_OUTPUT: begin
                    state <= S_IDLE;
                end

                default: begin
                    state <= S_IDLE;
                    error_reg <= 1'b1;
                end
            endcase
        end
    end

    wire _unused = &{1'b0};

endmodule

`default_nettype wire
