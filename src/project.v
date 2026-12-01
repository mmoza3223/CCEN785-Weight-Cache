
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
    reg [3:0] line_select;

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
    reg [31:0] shifted_line;

    reg [1:0] lookup_index;
    reg [5:0] lookup_tag;
    reg [1:0] lookup_mode;

    integer i;

    wire [1:0] address_index = address_reg[1:0];
    wire [5:0] address_tag = address_reg[7:2];

    wire [31:0] selected_line =
        ({32{line_select[0]}} & data_mem[0]) |
        ({32{line_select[1]}} & data_mem[1]) |
        ({32{line_select[2]}} & data_mem[2]) |
        ({32{line_select[3]}} & data_mem[3]);

    wire [5:0] selected_tag =
        ({6{line_select[0]}} & tag_mem[0]) |
        ({6{line_select[1]}} & tag_mem[1]) |
        ({6{line_select[2]}} & tag_mem[2]) |
        ({6{line_select[3]}} & tag_mem[3]);

    wire [1:0] selected_format =
        ({2{line_select[0]}} & fmt_mem[0]) |
        ({2{line_select[1]}} & fmt_mem[1]) |
        ({2{line_select[2]}} & fmt_mem[2]) |
        ({2{line_select[3]}} & fmt_mem[3]);

    wire selected_valid = |(valid_mem & line_select);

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
        lookup_mode = selected_format;

        case (lookup_mode)
            2'b00: bit_offset = {weight_index[3:0], 1'b0};
            2'b01: bit_offset = {weight_index[2:0], 2'b00};
            2'b10: bit_offset = {weight_index[1:0], 3'b000};
            default: bit_offset = 5'd0;
        endcase

        shifted_line = selected_line >> bit_offset;
        extracted_bits = shifted_line[7:0];

        case (lookup_mode)
            2'b00: selected_weight =
                {{6{extracted_bits[1]}}, extracted_bits[1:0]};
            2'b01: selected_weight =
                {{4{extracted_bits[3]}}, extracted_bits[3:0]};
            2'b10: selected_weight = extracted_bits;
            default: selected_weight = 8'd0;
        endcase
    end


    // Experiment 4: independent refill-buffer update control.
    wire refill_start = ena && (state == S_IDLE) &&
                        valid_cmd && (opcode == OP_LOAD) &&
                        start_cmd && !last_cmd && (mode != 2'b11);

    wire refill_shift = ena && (state == S_REFILL) &&
                        valid_cmd && (opcode == OP_LOAD) &&
                        (mode == refill_mode) &&
                        (refill_count < 2'd3) &&
                        !start_cmd && !last_cmd;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            refill_buffer <= 32'd0;
        else if (refill_start)
            refill_buffer <= {uio_in, 24'd0};
        else if (refill_shift)
            refill_buffer <= {uio_in, refill_buffer[31:8]};
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid_mem <= 4'b0;
            line_select <= 4'b0001;
            address_reg <= 9'd0;
            weight_index <= 5'd0;
            state <= S_IDLE;
            refill_count <= 2'd0;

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
                    line_select <= (4'b0001 << uio_in[1:0]);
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
                                end else if (selected_valid &&
                                    selected_tag == address_tag) begin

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
